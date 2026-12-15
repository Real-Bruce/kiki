use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Mutex, OnceLock};

use block2::RcBlock;
use objc2::AnyThread;
use objc2::rc::{Retained, autoreleasepool};
use objc2_core_foundation::{CGPoint, CGRect, CGSize};
use objc2_core_graphics::{
    CGBitmapContextCreate, CGContext, CGDisplayBounds, CGDisplayMirrorsDisplay, CGDisplayRotation,
    CGImage, CGPreflightScreenCaptureAccess, CGRequestScreenCaptureAccess, kCGColorSpaceSRGB,
};
use objc2_foundation::{NSArray, NSError};
use objc2_screen_capture_kit::{
    SCCaptureDynamicRange, SCContentFilter, SCScreenshotManager, SCShareableContent,
    SCStreamConfiguration,
};

use super::bitmap::{PREMULTIPLIED_BGRA8, srgb};
use super::windows;
use crate::desktop::{Desktop, Frame, MAX_CAPTURE_BYTES, packed_bgra_layout, union};
use crate::engine::{Job, Status};
use crate::window_targets::PointRect;

pub(crate) fn can_capture() -> bool {
    CGPreflightScreenCaptureAccess()
}

pub(crate) fn request_permission() -> bool {
    CGRequestScreenCaptureAccess()
}

pub(crate) fn start(job: &Arc<Job>) -> Result<(), Status> {
    let job = job.clone();
    let callback = RcBlock::new(
        move |content: *mut SCShareableContent, error: *mut NSError| {
            let result = catch_unwind(AssertUnwindSafe(|| {
                if job.is_cancelled() || !error.is_null() {
                    return Err(capture_error());
                }
                // SAFETY: ScreenCaptureKit keeps the returned content alive during this callback.
                let content = unsafe { content.as_ref() }.ok_or(Status::Failed)?;
                autoreleasepool(|_| take_screenshots(content, &job))
            }));
            match result {
                Ok(Ok(())) => {}
                Ok(Err(status)) => job.complete(Err(status)),
                Err(_) => job.complete(Err(Status::Failed)),
            }
        },
    );
    // SAFETY: This macOS 14+ process passes an owned block copied by the asynchronous API.
    unsafe {
        SCShareableContent::getShareableContentExcludingDesktopWindows_onScreenWindowsOnly_completionHandler(
            false, true, &callback,
        );
    }
    Ok(())
}

struct CaptureDisplay {
    id: u32,
    bounds: PointRect,
    rotation: f64,
    limit: usize,
    filter: Retained<SCContentFilter>,
    configuration: Retained<SCStreamConfiguration>,
}

#[derive(Default)]
struct CaptureResults {
    remaining: usize,
    frames: Vec<Frame>,
    error: Option<Status>,
}

impl CaptureResults {
    fn finish(&mut self, result: Result<Frame, Status>) -> Option<Result<Vec<Frame>, Status>> {
        if self.error.is_none() {
            match result {
                Ok(frame) => self.frames.push(frame),
                Err(error) => {
                    self.frames.clear();
                    self.error = Some(error);
                }
            }
        }
        self.remaining -= 1;
        (self.remaining == 0).then(|| {
            self.error
                .map_or_else(|| Ok(std::mem::take(&mut self.frames)), Err)
        })
    }
}

fn take_screenshots(content: &SCShareableContent, job: &Arc<Job>) -> Result<(), Status> {
    let mut requests = Vec::new();
    let mut total_bytes = 0_usize;
    // SAFETY: The content and its arrays remain retained during filter creation. Each fresh
    // configuration is confined to this callback until submitted to ScreenCaptureKit.
    unsafe {
        let own_apps = content
            .applications()
            .to_vec()
            .into_iter()
            .filter(|app| u32::try_from(app.processID()) == Ok(std::process::id()))
            .collect::<Vec<_>>();
        let excluded = NSArray::from_retained_slice(&own_apps);
        let excepted = NSArray::new();

        for display in content.displays().to_vec() {
            let id = display.displayID();
            if CGDisplayMirrorsDisplay(id) != 0 {
                continue;
            }
            if requests.len() == 16 {
                return Err(Status::TooLarge);
            }
            let bounds = windows::point_rect(CGDisplayBounds(id)).ok_or(Status::Stale)?;
            let rotation = CGDisplayRotation(id);
            let filter = SCContentFilter::initWithDisplay_excludingApplications_exceptingWindows(
                SCContentFilter::alloc(),
                &display,
                &excluded,
                &excepted,
            );
            let rect = filter.contentRect();
            let scale = f64::from(filter.pointPixelScale());
            let width = pixel_extent(rect.size.width, scale)?;
            let height = pixel_extent(rect.size.height, scale)?;
            let (_, limit) = packed_bgra_layout(width, height)?;
            total_bytes = total_bytes
                .checked_add(limit)
                .filter(|total| *total <= MAX_CAPTURE_BYTES)
                .ok_or(Status::TooLarge)?;
            let configuration = SCStreamConfiguration::new();
            configuration.setWidth(width as usize);
            configuration.setHeight(height as usize);
            configuration.setShowsCursor(false);
            // macOS 14 predates captureDynamicRange and supplies the default SDR path.
            if objc2::available!(macos = 15.0) {
                configuration.setCaptureDynamicRange(SCCaptureDynamicRange::SDR);
            }
            configuration.setPixelFormat(u32::from_be_bytes(*b"BGRA"));
            configuration.setColorSpaceName(kCGColorSpaceSRGB);
            requests.push(CaptureDisplay {
                id,
                bounds,
                rotation,
                limit,
                filter,
                configuration,
            });
        }
    }
    let bounds = union(requests.iter().map(|request| request.bounds)).ok_or(Status::Failed)?;
    let results = Arc::new(Mutex::new(CaptureResults {
        remaining: requests.len(),
        ..Default::default()
    }));
    for request in requests {
        capture_display(request, bounds, job.clone(), results.clone());
    }
    Ok(())
}

fn capture_display(
    request: CaptureDisplay,
    desktop_bounds: PointRect,
    job: Arc<Job>,
    results: Arc<Mutex<CaptureResults>>,
) {
    let CaptureDisplay {
        id,
        bounds,
        rotation,
        limit,
        filter,
        configuration,
    } = request;
    let callback = RcBlock::new(move |image: *mut CGImage, error: *mut NSError| {
        let result = catch_unwind(AssertUnwindSafe(|| {
            if job.is_cancelled() {
                return Err(Status::Stale);
            }
            if !error.is_null() {
                return Err(capture_error());
            }
            // SAFETY: The result is borrowed and kept live by ScreenCaptureKit for this callback.
            let image = unsafe { image.as_ref() }.ok_or(Status::Failed)?;
            let mut frame = copy_bgra(image, id, limit)?;
            frame.bounds = bounds;
            frame.rotation = rotation;
            Ok(frame)
        }))
        .unwrap_or(Err(Status::Failed));
        let completed = results
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .finish(result);
        if let Some(completed) = completed {
            let desktop = catch_unwind(AssertUnwindSafe(|| {
                let mut frames = completed?;
                if job.is_cancelled()
                    || frames.iter().any(|frame| {
                        windows::point_rect(CGDisplayBounds(frame.display_id)) != Some(frame.bounds)
                            || CGDisplayRotation(frame.display_id) != frame.rotation
                    })
                {
                    return Err(Status::Stale);
                }
                frames.sort_unstable_by_key(|frame| frame.display_id);
                Desktop::new(frames, Some(windows::snapshot(desktop_bounds)))
            }))
            .unwrap_or(Err(Status::Failed));
            job.complete(desktop);
        }
    });
    // SAFETY: ScreenCaptureKit retains the filter and configuration and copies the block for
    // its one-shot completion. The block captures only thread-safe Rust state.
    unsafe {
        SCScreenshotManager::captureImageWithFilter_configuration_completionHandler(
            &filter,
            &configuration,
            Some(&callback),
        );
    }
}

fn capture_error() -> Status {
    if can_capture() {
        Status::Failed
    } else {
        Status::NoPermission
    }
}

fn pixel_extent(points: f64, scale: f64) -> Result<u32, Status> {
    let pixels = (points * scale).round();
    if !(1.0..=f64::from(u32::MAX)).contains(&pixels) {
        return Err(Status::Invalid);
    }
    Ok(pixels as u32)
}

fn content_headroom(image: &CGImage) -> f32 {
    type GetContentHeadroom = unsafe extern "C" fn(*const CGImage) -> f32;
    static GET_HEADROOM: OnceLock<Option<GetContentHeadroom>> = OnceLock::new();
    let get_headroom = GET_HEADROOM.get_or_init(|| {
        // SAFETY: Search the already loaded system frameworks for this exact CoreGraphics
        // function. Dynamic lookup keeps the macOS 15 symbol optional on macOS 14.
        let address =
            unsafe { libc::dlsym(libc::RTLD_DEFAULT, c"CGImageGetContentHeadroom".as_ptr()) };
        if address.is_null() {
            None
        } else {
            // SAFETY: CoreGraphics declares this symbol with the GetContentHeadroom signature.
            Some(unsafe { std::mem::transmute::<*mut libc::c_void, GetContentHeadroom>(address) })
        }
    });
    // SAFETY: The getter borrows a valid image for the duration of the call.
    get_headroom.map_or(0.0, |get| unsafe { get(image) })
}

fn copy_bgra(image: &CGImage, display_id: u32, limit: usize) -> Result<Frame, Status> {
    let source_space = CGImage::color_space(Some(image)).ok_or(Status::UnsupportedCaptureColor)?;
    if CGImage::bits_per_component(Some(image)) != 8
        || source_space.uses_itur_2100_tf()
        || source_space.uses_extended_range()
        || content_headroom(image) > 1.0
    {
        return Err(Status::UnsupportedCaptureColor);
    }
    let width = u32::try_from(CGImage::width(Some(image))).map_err(|_| Status::Invalid)?;
    let height = u32::try_from(CGImage::height(Some(image))).map_err(|_| Status::Invalid)?;
    let (stride, length) = packed_bgra_layout(width, height)?;
    if length > limit {
        return Err(Status::Stale);
    }
    let mut bytes = Vec::new();
    bytes
        .try_reserve_exact(length)
        .map_err(|_| Status::Failed)?;
    bytes.resize(length, 0);
    let color_space = srgb()?;
    // SAFETY: The checked allocation covers stride × height. The context is dropped before the
    // vector moves and no other code reads or mutates the bytes while CoreGraphics draws.
    let context = unsafe {
        CGBitmapContextCreate(
            bytes.as_mut_ptr().cast(),
            width as usize,
            height as usize,
            8,
            stride as usize,
            Some(&color_space),
            PREMULTIPLIED_BGRA8,
        )
    }
    .ok_or(Status::Failed)?;
    let rect = CGRect::new(
        CGPoint::ZERO,
        CGSize::new(f64::from(width), f64::from(height)),
    );
    // CoreGraphics reads the source row stride and profile (including Display P3) and
    // converts to the destination's premultiplied BGRA8 sRGB representation.
    CGContext::draw_image(Some(&context), rect, Some(image));
    drop(context);
    Frame::new(bytes, width, height, stride, display_id)
}

#[cfg(test)]
mod tests {
    use super::*;
    use objc2_core_graphics::{
        CGBitmapContextCreateImage, CGColorSpace, CGImageAlphaInfo, kCGColorSpaceDisplayP3,
        kCGColorSpaceITUR_2100_PQ,
    };

    #[test]
    fn partial_desktop_waits_for_every_callback_and_releases_frames_on_failure() {
        let frame = || Frame::new(vec![0; 4], 1, 1, 4, 55).unwrap();
        let mut results = CaptureResults {
            remaining: 3,
            ..Default::default()
        };
        assert!(results.finish(Ok(frame())).is_none());
        assert_eq!(results.frames.len(), 1);
        assert!(
            results
                .finish(Err(Status::UnsupportedCaptureColor))
                .is_none()
        );
        assert!(results.frames.is_empty());
        assert!(matches!(
            results.finish(Ok(frame())),
            Some(Err(Status::UnsupportedCaptureColor))
        ));

        let mut success = CaptureResults {
            remaining: 2,
            ..Default::default()
        };
        assert!(success.finish(Ok(frame())).is_none());
        assert_eq!(success.finish(Ok(frame())).unwrap().unwrap().len(), 2);
    }

    #[test]
    fn capture_dimensions_use_backing_scale_and_checked_budget() {
        assert_eq!(pixel_extent(524.0, 2.0).unwrap(), 1048);
        assert_eq!(pixel_extent(184.0, 2.0).unwrap(), 368);
        assert_eq!(packed_bgra_layout(1048, 368).unwrap(), (4192, 1_542_656));
        assert!(pixel_extent(f64::NAN, 2.0).is_err());
        assert!(packed_bgra_layout(8192, 8193).is_err());
    }

    #[test]
    fn copies_actual_image_as_top_first_srgb_bgra() {
        // SAFETY: The color-space constant is process-stable. A null data pointer asks
        // CoreGraphics to allocate and own storage for this two-pixel context.
        let context = unsafe {
            let space = CGColorSpace::with_name(Some(kCGColorSpaceSRGB)).unwrap();
            CGBitmapContextCreate(
                std::ptr::null_mut(),
                1,
                2,
                8,
                4,
                Some(&space),
                CGImageAlphaInfo::PremultipliedLast.0,
            )
        }
        .unwrap();
        CGContext::set_rgb_fill_color(Some(&context), 0.0, 0.0, 1.0, 1.0);
        CGContext::fill_rect(
            Some(&context),
            CGRect::new(CGPoint::ZERO, CGSize::new(1.0, 1.0)),
        );
        CGContext::set_rgb_fill_color(Some(&context), 1.0, 0.0, 0.0, 1.0);
        CGContext::fill_rect(
            Some(&context),
            CGRect::new(CGPoint::new(0.0, 1.0), CGSize::new(1.0, 1.0)),
        );
        let image = CGBitmapContextCreateImage(Some(&context)).unwrap();
        let frame = copy_bgra(&image, 42, 8).unwrap();
        assert_eq!(frame.bytes, [0, 0, 255, 255, 255, 0, 0, 255]);
    }

    #[test]
    fn converts_padded_display_p3_and_rejects_pq_before_drawing() {
        let mut pixels = [0xA5_u8; 32];
        pixels[..4].copy_from_slice(&[51, 102, 153, 255]);
        pixels[16..20].copy_from_slice(&[26, 51, 77, 128]);
        // SAFETY: Both color-space names are process-stable. The test allocation covers two
        // complete 16-byte rows and stays live and untouched until the context and image drop.
        let (image, _context, pq) = unsafe {
            let space = CGColorSpace::with_name(Some(kCGColorSpaceDisplayP3)).unwrap();
            let context = CGBitmapContextCreate(
                pixels.as_mut_ptr().cast(),
                1,
                2,
                8,
                16,
                Some(&space),
                PREMULTIPLIED_BGRA8,
            )
            .unwrap();
            let image = CGBitmapContextCreateImage(Some(&context)).unwrap();
            let pq = CGColorSpace::with_name(Some(kCGColorSpaceITUR_2100_PQ)).unwrap();
            (image, context, pq)
        };
        let frame = copy_bgra(&image, 42, 8).unwrap();
        assert_eq!(frame.row_bytes, 4);
        // ColorSync's conversion is compared with the reference P3-to-sRGB matrix
        // and transfer curves, with room for 8-bit rounding at partial alpha.
        for (actual, expected) in frame.bytes.iter().zip([38, 99, 162, 255, 20, 50, 81, 128]) {
            assert!(actual.abs_diff(expected) <= 2, "{:?}", frame.bytes);
        }
        let tagged_hdr = CGImage::new_copy_with_color_space(Some(&image), Some(&pq)).unwrap();
        assert!(matches!(
            copy_bgra(&tagged_hdr, 42, 8),
            Err(Status::UnsupportedCaptureColor)
        ));
    }
}
