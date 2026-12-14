use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Mutex};

use block2::RcBlock;
use objc2::AnyThread;
use objc2::rc::{Retained, autoreleasepool};
use objc2_core_foundation::{CGPoint, CGRect, CGSize};
use objc2_core_graphics::{
    CGBitmapContextCreate, CGColorSpace, CGContext, CGDisplayBounds, CGDisplayMirrorsDisplay,
    CGDisplayRotation, CGImage, CGImageAlphaInfo, CGImageByteOrderInfo,
    CGPreflightScreenCaptureAccess, CGRequestScreenCaptureAccess, kCGColorSpaceSRGB,
};
use objc2_foundation::{NSArray, NSError};
use objc2_screen_capture_kit::{
    SCContentFilter, SCScreenshotManager, SCShareableContent, SCStreamConfiguration,
};

use super::windows;
use crate::desktop::{Desktop, Frame, MAX_CAPTURE_BYTES, MAX_OUTPUT_BYTES, union};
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
            let (_, limit) = bitmap_layout(width, height)?;
            total_bytes = total_bytes
                .checked_add(limit)
                .filter(|total| *total <= MAX_CAPTURE_BYTES)
                .ok_or(Status::TooLarge)?;
            let configuration = SCStreamConfiguration::new();
            configuration.setWidth(width as usize);
            configuration.setHeight(height as usize);
            configuration.setShowsCursor(false);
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

fn bitmap_layout(width: u32, height: u32) -> Result<(u32, usize), Status> {
    let stride = width.checked_mul(4).ok_or(Status::Invalid)?;
    let length = (stride as usize)
        .checked_mul(height as usize)
        .ok_or(Status::Invalid)?;
    if length == 0 {
        return Err(Status::Invalid);
    }
    if length > MAX_OUTPUT_BYTES {
        return Err(Status::TooLarge);
    }
    Ok((stride, length))
}

fn copy_bgra(image: &CGImage, display_id: u32, limit: usize) -> Result<Frame, Status> {
    let width = u32::try_from(CGImage::width(Some(image))).map_err(|_| Status::Invalid)?;
    let height = u32::try_from(CGImage::height(Some(image))).map_err(|_| Status::Invalid)?;
    let (stride, length) = bitmap_layout(width, height)?;
    if length > limit {
        return Err(Status::Stale);
    }
    let mut bytes = Vec::new();
    bytes
        .try_reserve_exact(length)
        .map_err(|_| Status::Failed)?;
    bytes.resize(length, 0);
    // SAFETY: CoreGraphics exports this immutable CFString for the process lifetime.
    let color_space =
        CGColorSpace::with_name(Some(unsafe { kCGColorSpaceSRGB })).ok_or(Status::Failed)?;
    let layout = CGImageByteOrderInfo::Order32Little.0 | CGImageAlphaInfo::PremultipliedFirst.0;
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
            layout,
        )
    }
    .ok_or(Status::Failed)?;
    let rect = CGRect::new(
        CGPoint::ZERO,
        CGSize::new(f64::from(width), f64::from(height)),
    );
    CGContext::draw_image(Some(&context), rect, Some(image));
    drop(context);
    Frame::new(bytes, width, height, stride, display_id)
}

#[cfg(test)]
mod tests {
    use super::*;
    use objc2_core_graphics::CGBitmapContextCreateImage;

    #[test]
    fn partial_desktop_waits_for_every_callback_and_releases_frames_on_failure() {
        let frame = || Frame::new(vec![0; 4], 1, 1, 4, 55).unwrap();
        let mut results = CaptureResults {
            remaining: 3,
            ..Default::default()
        };
        assert!(results.finish(Ok(frame())).is_none());
        assert_eq!(results.frames.len(), 1);
        assert!(results.finish(Err(Status::Stale)).is_none());
        assert!(results.frames.is_empty());
        assert!(matches!(
            results.finish(Ok(frame())),
            Some(Err(Status::Stale))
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
        assert_eq!(bitmap_layout(1048, 368).unwrap(), (4192, 1_542_656));
        assert!(pixel_extent(f64::NAN, 2.0).is_err());
        assert!(bitmap_layout(8192, 8193).is_err());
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
}
