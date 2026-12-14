use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Arc;

use block2::RcBlock;
use objc2::AnyThread;
use objc2::rc::autoreleasepool;
use objc2_core_foundation::{CGPoint, CGRect, CGSize};
use objc2_core_graphics::{
    CGBitmapContextCreate, CGColorSpace, CGContext, CGDisplayBounds, CGEvent, CGImage,
    CGImageAlphaInfo, CGImageByteOrderInfo, CGPreflightScreenCaptureAccess,
    CGRequestScreenCaptureAccess, kCGColorSpaceSRGB,
};
use objc2_foundation::{NSArray, NSError};
use objc2_screen_capture_kit::{
    SCContentFilter, SCScreenshotManager, SCShareableContent, SCStreamConfiguration,
};

use super::windows;
use crate::engine::{Frame, Job, Status};

pub(crate) fn can_capture() -> bool {
    CGPreflightScreenCaptureAccess()
}

pub(crate) fn request_permission() -> bool {
    CGRequestScreenCaptureAccess()
}

pub(crate) fn start(job: &Arc<Job>) -> Result<(), Status> {
    let event = CGEvent::new(None).ok_or(Status::Failed)?;
    let pointer = CGEvent::location(Some(&event));
    let job = job.clone();
    let callback = RcBlock::new(
        move |content: *mut SCShareableContent, error: *mut NSError| {
            let result = catch_unwind(AssertUnwindSafe(|| {
                if job.is_cancelled() || !error.is_null() {
                    return Err(capture_error());
                }
                // SAFETY: ScreenCaptureKit keeps the returned content alive during this callback.
                let content = unsafe { content.as_ref() }.ok_or(Status::Failed)?;
                autoreleasepool(|_| take_screenshot(content, pointer, &job))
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

fn take_screenshot(
    content: &SCShareableContent,
    pointer: CGPoint,
    job: &Arc<Job>,
) -> Result<(), Status> {
    // SAFETY: These objects and their arrays remain retained for filter creation. The system
    // supplies Quartz display IDs, and both the pointer and display bounds use Quartz coordinates.
    let (filter, display_id, display_bounds) = unsafe {
        let displays = content.displays();
        let (display, id, bounds) = displays
            .to_vec()
            .into_iter()
            .find_map(|display| {
                let id = display.displayID();
                let bounds = windows::point_rect(CGDisplayBounds(id))?;
                bounds
                    .contains(pointer.x, pointer.y)
                    .then_some((display, id, bounds))
            })
            .ok_or(Status::Failed)?;
        let pid = std::process::id();
        let own_apps: Vec<_> = content
            .applications()
            .to_vec()
            .into_iter()
            .filter(|app| u32::try_from(app.processID()) == Ok(pid))
            .collect();
        let filter = SCContentFilter::initWithDisplay_excludingApplications_exceptingWindows(
            SCContentFilter::alloc(),
            &display,
            &NSArray::from_retained_slice(&own_apps),
            &NSArray::new(),
        );
        (filter, id, bounds)
    };
    // SAFETY: The filter is fresh and confined to this callback. All accessors are available on 14+.
    let (rect, scale) = unsafe { (filter.contentRect(), f64::from(filter.pointPixelScale())) };
    let width = pixel_extent(rect.size.width, scale)?;
    let height = pixel_extent(rect.size.height, scale)?;
    bitmap_layout(width, height)?;

    let job = job.clone();
    let callback = RcBlock::new(move |image: *mut CGImage, error: *mut NSError| {
        let result = catch_unwind(AssertUnwindSafe(|| {
            if job.is_cancelled() || !error.is_null() {
                return Err(capture_error());
            }
            // SAFETY: The callback receives a borrowed image valid until it returns.
            let image = unsafe { image.as_ref() }.ok_or(Status::Failed)?;
            if windows::point_rect(CGDisplayBounds(display_id)) != Some(display_bounds) {
                return Err(Status::Stale);
            }
            let targets = windows::snapshot(display_bounds);
            let mut frame = copy_bgra(image, display_id)?;
            frame.windows = Some(targets);
            Ok(frame)
        }))
        .unwrap_or(Err(Status::Failed));
        job.complete(result);
    });
    // SAFETY: The content filter and configuration are local until handed to this asynchronous
    // API, which retains what it needs. Width and height are checked before allocating.
    unsafe {
        let config = SCStreamConfiguration::new();
        config.setWidth(width as usize);
        config.setHeight(height as usize);
        config.setShowsCursor(false);
        config.setColorSpaceName(kCGColorSpaceSRGB);
        SCScreenshotManager::captureImageWithFilter_configuration_completionHandler(
            &filter,
            &config,
            Some(&callback),
        );
    }
    Ok(())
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
    if length == 0 || length > 256 * 1024 * 1024 {
        return Err(Status::Invalid);
    }
    Ok((stride, length))
}

fn copy_bgra(image: &CGImage, display_id: u32) -> Result<Frame, Status> {
    let width = u32::try_from(CGImage::width(Some(image))).map_err(|_| Status::Invalid)?;
    let height = u32::try_from(CGImage::height(Some(image))).map_err(|_| Status::Invalid)?;
    let (stride, length) = bitmap_layout(width, height)?;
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
        let frame = copy_bgra(&image, 42).unwrap();
        assert_eq!(frame.bytes, [0, 0, 255, 255, 255, 0, 0, 255]);
    }
}
