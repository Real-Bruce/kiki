//! ScreenCaptureKit adapter. The owner lives on the stitching worker. Native
//! callbacks copy only the selected pixels, then return the surface immediately.
use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    sync::{Arc, Weak, mpsc},
    time::Duration,
};

use block2::RcBlock;
use dispatch2::{DispatchQueue, DispatchQueueAttr, DispatchRetained};
use kiki_core::{geometry::PixelRect, image::Image};
use objc2::{
    AnyThread, DefinedClass, define_class, msg_send,
    rc::{Retained, autoreleasepool},
    runtime::ProtocolObject,
};
use objc2_core_foundation::{
    CFArray, CFDictionary, CFNumber, CFRetained, CFString, CFType, CGPoint, CGRect, CGSize,
};
use objc2_core_graphics::{
    CGDisplayBounds, CGDisplayMirrorsDisplay, CGDisplayRotation, kCGColorSpaceSRGB,
};
use objc2_core_media::{CMSampleBuffer, CMTime};
use objc2_core_video::{
    CVPixelBuffer, CVPixelBufferGetBaseAddress, CVPixelBufferGetBytesPerRow,
    CVPixelBufferGetDataSize, CVPixelBufferGetHeight, CVPixelBufferGetPixelFormatType,
    CVPixelBufferGetWidth, CVPixelBufferLockBaseAddress, CVPixelBufferLockFlags,
    CVPixelBufferUnlockBaseAddress, kCVPixelFormatType_32BGRA,
};
use objc2_foundation::{NSArray, NSError, NSObject, NSObjectProtocol};
use objc2_screen_capture_kit::{
    SCCaptureDynamicRange, SCContentFilter, SCFrameStatus, SCShareableContent, SCStream,
    SCStreamConfiguration, SCStreamDelegate, SCStreamFrameInfoStatus, SCStreamOutput,
    SCStreamOutputType,
};

use super::{capture::can_capture, windows};
use crate::{
    desktop::{logical_rect, packed_bgra_layout},
    engine::Status,
    long_capture::{Region, live::Inbox},
};

const TIMEOUT: Duration = Duration::from_secs(5);

struct Output {
    inbox: Weak<Inbox>,
    area: PixelRect,
}

define_class!(
    // SAFETY: NSObject allows subclassing. These ivars contain only immutable
    // geometry and a synchronized weak handle, safe on either callback queue.
    #[unsafe(super = NSObject)]
    #[name = "KikiScrollStreamOutput"]
    #[ivars = Output]
    struct Receiver;

    // SAFETY: NSObject supplies the protocol implementation.
    unsafe impl NSObjectProtocol for Receiver {}

    // SAFETY: The selector and signature match SCStreamOutput. No borrowed
    // sample or Objective-C reference escapes the synchronous callback.
    unsafe impl SCStreamOutput for Receiver {
        #[unsafe(method(stream:didOutputSampleBuffer:ofType:))]
        fn receive(&self, _stream: &SCStream, sample: &CMSampleBuffer, kind: SCStreamOutputType) {
            let Some(inbox) = self.ivars().inbox.upgrade() else {
                return;
            };
            let result = catch_unwind(AssertUnwindSafe(|| {
                if kind != SCStreamOutputType::Screen || inbox.inactive() {
                    return Ok(());
                }
                if let Some(image) = copy_sample(sample, self.ivars().area)? {
                    inbox.send(image);
                }
                Ok(())
            }))
            .unwrap_or(Err(Status::Failed));
            if let Err(status) = result {
                inbox.fail(status);
            }
        }
    }

    // SAFETY: The delegate only notifies the owning worker. Stream teardown
    // is performed there, never reentrantly in the system callback.
    unsafe impl SCStreamDelegate for Receiver {
        #[unsafe(method(stream:didStopWithError:))]
        fn stopped(&self, _stream: &SCStream, _error: &NSError) {
            let _ = catch_unwind(AssertUnwindSafe(|| {
                if let Some(inbox) = self.ivars().inbox.upgrade() {
                    inbox.fail(Status::Failed);
                }
            }));
        }
    }
);

fn copy_sample(sample: &CMSampleBuffer, area: PixelRect) -> Result<Option<Image>, Status> {
    type Attachments = CFArray<CFDictionary<CFString, CFType>>;
    // SAFETY: The sample is borrowed from the serial screen output queue.
    // CoreMedia returns one dictionary per sample. The status is a CFNumber.
    let status = unsafe {
        if !sample.is_valid() {
            return Err(Status::Stale);
        }
        let attachments = sample
            .sample_attachments_array(false)
            .ok_or(Status::Failed)?;
        let entries = CFRetained::cast_unchecked::<Attachments>(attachments);
        let key: &CFString = SCStreamFrameInfoStatus.as_ref();
        entries
            .get(0)
            .and_then(|dict| dict.get(key))
            .and_then(|value| value.downcast::<CFNumber>().ok())
            .and_then(|value| value.as_i32())
            .ok_or(Status::Failed)?
    };
    match SCFrameStatus(status as isize) {
        SCFrameStatus::Idle | SCFrameStatus::Started => return Ok(None),
        SCFrameStatus::Complete => {}
        _ => return Err(Status::Stale),
    }
    // SAFETY: The valid screen sample owns a CVPixelBuffer. The retained
    // reference outlives the read lock and all copies made from the surface.
    let buffer = unsafe {
        if !sample.data_is_ready() {
            return Err(Status::Failed);
        }
        sample.image_buffer().ok_or(Status::Failed)?
    };
    copy_buffer(&buffer, area).map(Some)
}

struct ReadLock<'a>(&'a CVPixelBuffer);

impl Drop for ReadLock<'_> {
    fn drop(&mut self) {
        // SAFETY: A ReadLock exists only after a successful matching lock.
        unsafe { CVPixelBufferUnlockBaseAddress(self.0, CVPixelBufferLockFlags::ReadOnly) };
    }
}

fn copy_buffer(buffer: &CVPixelBuffer, area: PixelRect) -> Result<Image, Status> {
    let (width, height) = area.size().ok_or(Status::Invalid)?;
    let (packed, _) = packed_bgra_layout(width, height)?;
    if CVPixelBufferGetPixelFormatType(buffer) != kCVPixelFormatType_32BGRA
        || CVPixelBufferGetWidth(buffer) != width as usize
        || CVPixelBufferGetHeight(buffer) != height as usize
    {
        return Err(Status::Stale);
    }
    // SAFETY: CoreVideo owns the buffer for the scope of this call. No writes
    // are performed and the guard releases the lock on every exit.
    if unsafe { CVPixelBufferLockBaseAddress(buffer, CVPixelBufferLockFlags::ReadOnly) } != 0 {
        return Err(Status::Failed);
    }
    let _guard = ReadLock(buffer);
    let stride = CVPixelBufferGetBytesPerRow(buffer);
    let address = CVPixelBufferGetBaseAddress(buffer).cast::<u8>();
    let bytes = stride
        .checked_mul(height as usize)
        .ok_or(Status::TooLarge)?;
    if address.is_null()
        || stride < packed as usize
        || bytes > CVPixelBufferGetDataSize(buffer)
        || bytes > isize::MAX as usize
    {
        return Err(Status::Invalid);
    }
    let mut image = Image::new(area).map_err(|_| Status::Failed)?;
    for (y, row) in image
        .pixels_mut()
        .chunks_exact_mut(packed as usize)
        .enumerate()
    {
        // SAFETY: The checked pitched allocation covers this packed row. Read
        // only initialized BGRA samples, never the padding at the end of a row.
        let source =
            unsafe { std::slice::from_raw_parts(address.add(y * stride), packed as usize) };
        row.copy_from_slice(source);
    }
    Ok(image)
}

// SAFETY: SCShareableContent is an immutable snapshot delivered on an
// unspecified queue. One retained reference is transferred to one worker,
// which alone reads it and releases it after creating the content filter.
struct Snapshot(Retained<SCShareableContent>);
unsafe impl Send for Snapshot {}

fn snapshot() -> Result<Snapshot, Status> {
    let (tx, rx) = mpsc::sync_channel(1);
    let callback = RcBlock::new(
        move |content: *mut SCShareableContent, error: *mut NSError| {
            let _ = catch_unwind(AssertUnwindSafe(|| {
                // SAFETY: The system keeps a non-null result live for this callback.
                let result = if error.is_null() {
                    unsafe { Retained::retain(content) }.map(Snapshot)
                } else {
                    None
                };
                let _ = tx.try_send(result);
            }));
        },
    );
    // SAFETY: The system copies the block. A late callback owns only a sender.
    unsafe {
        SCShareableContent::getShareableContentExcludingDesktopWindows_onScreenWindowsOnly_completionHandler(false, true, &callback)
    };
    rx.recv_timeout(TIMEOUT)
        .ok()
        .flatten()
        .ok_or(Status::Failed)
}

pub(crate) struct Stream {
    region: Region,
    target: windows::ScrollTarget,
    stream: Retained<SCStream>,
    output: Retained<Receiver>,
    _queue: DispatchRetained<DispatchQueue>,
    attached: bool,
}

impl Stream {
    pub fn start(region: Region, inbox: &Arc<Inbox>) -> Result<Self, Status> {
        if !can_capture() {
            return Err(Status::NoPermission);
        }
        let target = windows::scroll_target(region.screen, logical_rect(region.selection))
            .ok_or(Status::Stale)?;
        let snapshot = snapshot()?;
        if inbox.inactive() {
            return Err(Status::Stale);
        }
        autoreleasepool(|_| Self::open(region, target, inbox, &snapshot.0))
    }

    fn open(
        region: Region,
        target: windows::ScrollTarget,
        inbox: &Arc<Inbox>,
        content: &SCShareableContent,
    ) -> Result<Self, Status> {
        let (width, height) = region.capture.size().ok_or(Status::Invalid)?;
        packed_bgra_layout(width, height)?;
        let queue = DispatchQueue::new("com.realbruce.kiki.scroll", DispatchQueueAttr::SERIAL);
        let allocated = Receiver::alloc().set_ivars(Output {
            inbox: Arc::downgrade(inbox),
            area: region.capture,
        });
        // SAFETY: The freshly allocated subclass has initialized ivars and NSObject's designated initializer.
        let output: Retained<Receiver> = unsafe { msg_send![super(allocated), init] };
        // SAFETY: These immutable arrays are read on the owning worker. All
        // filter/configuration objects are retained until the stream is built.
        let stream = unsafe {
            let display = content
                .displays()
                .to_vec()
                .into_iter()
                .find(|display| display.displayID() == region.display_id)
                .ok_or(Status::Stale)?;
            let excluded = content
                .applications()
                .to_vec()
                .into_iter()
                .filter(|app| u32::try_from(app.processID()) == Ok(std::process::id()))
                .collect::<Vec<_>>();
            if excluded.is_empty() {
                return Err(Status::Failed);
            }
            let filter = SCContentFilter::initWithDisplay_excludingApplications_exceptingWindows(
                SCContentFilter::alloc(),
                &display,
                &NSArray::from_retained_slice(&excluded),
                &NSArray::new(),
            );
            let size = filter.contentRect().size;
            let scale = f64::from(filter.pointPixelScale());
            if !scale.is_finite()
                || scale <= 0.
                || (
                    (size.width * scale).round() as u32,
                    (size.height * scale).round() as u32,
                ) != region.native_size
            {
                return Err(Status::Stale);
            }
            let config = SCStreamConfiguration::new();
            config.setSourceRect(CGRect::new(
                CGPoint::new(
                    f64::from(region.capture.left) / scale,
                    f64::from(region.capture.top) / scale,
                ),
                CGSize::new(f64::from(width) / scale, f64::from(height) / scale),
            ));
            config.setWidth(width as usize);
            config.setHeight(height as usize);
            config.setQueueDepth(3);
            config.setMinimumFrameInterval(CMTime::new(1, 30));
            config.setShowsCursor(false);
            config.setCapturesAudio(false);
            config.setPixelFormat(kCVPixelFormatType_32BGRA);
            config.setColorSpaceName(kCGColorSpaceSRGB);
            if objc2::available!(macos = 15.0) {
                config.setCaptureDynamicRange(SCCaptureDynamicRange::SDR);
            }
            SCStream::initWithFilter_configuration_delegate(
                SCStream::alloc(),
                &filter,
                &config,
                Some(ProtocolObject::from_ref(&*output)),
            )
        };
        let mut owner = Self {
            region,
            target,
            stream,
            output,
            _queue: queue,
            attached: false,
        };
        if !owner.valid() || inbox.inactive() {
            return Err(Status::Stale);
        }
        // SAFETY: The output and its serial queue live until removal. Only
        // screen samples are registered. Completion runs off the worker.
        unsafe {
            owner
                .stream
                .addStreamOutput_type_sampleHandlerQueue_error(
                    ProtocolObject::from_ref(&*owner.output),
                    SCStreamOutputType::Screen,
                    Some(&owner._queue),
                )
                .map_err(|_| Status::Failed)?;
            owner.attached = true;
            let (tx, rx) = mpsc::sync_channel(1);
            let started = RcBlock::new(move |error: *mut NSError| {
                let _ = tx.try_send(error.is_null());
            });
            owner
                .stream
                .startCaptureWithCompletionHandler(Some(&started));
            if rx.recv_timeout(TIMEOUT) != Ok(true) {
                return Err(Status::Failed);
            }
        }
        Ok(owner)
    }

    pub fn valid(&self) -> bool {
        let region = self.region;
        CGDisplayMirrorsDisplay(region.display_id) == 0
            && windows::point_rect(CGDisplayBounds(region.display_id)) == Some(region.screen)
            && CGDisplayRotation(region.display_id) == region.rotation
            && windows::scroll_target(region.screen, logical_rect(region.selection)).as_ref()
                == Some(&self.target)
    }

    pub fn stop(mut self) -> Result<(), Status> {
        self.detach()
    }

    fn detach(&mut self) -> Result<(), Status> {
        if !self.attached {
            return Ok(());
        }
        self.attached = false;
        let (tx, rx) = mpsc::sync_channel(1);
        let stopped = RcBlock::new(move |error: *mut NSError| {
            let _ = tx.try_send(error.is_null());
        });
        // SAFETY: The worker owns the stream and observer. The completion
        // block captures only a sender and may safely arrive after a timeout.
        unsafe { self.stream.stopCaptureWithCompletionHandler(Some(&stopped)) };
        let success = rx.recv_timeout(TIMEOUT) == Ok(true);
        // SAFETY: The output is still retained and registered exactly once.
        unsafe {
            self.stream.removeStreamOutput_type_error(
                ProtocolObject::from_ref(&*self.output),
                SCStreamOutputType::Screen,
            )
        }
        .map_err(|_| Status::Failed)?;
        if success { Ok(()) } else { Err(Status::Failed) }
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        let _ = self.detach();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use objc2::ClassType;
    use objc2_core_video::CVPixelBufferCreate;
    use std::ptr::{self, NonNull};

    #[test]
    fn receiver_registers_and_native_buffer_copies_only_packed_rows() {
        let _ = Receiver::class();
        let mut raw = ptr::null_mut();
        // SAFETY: CoreVideo writes one owned, non-planar test buffer to raw.
        let status = unsafe {
            CVPixelBufferCreate(
                None,
                13,
                9,
                kCVPixelFormatType_32BGRA,
                None,
                NonNull::from(&mut raw),
            )
        };
        assert_eq!(status, 0);
        // SAFETY: The create call returned one owned reference.
        let buffer = unsafe { CFRetained::from_raw(NonNull::new(raw).unwrap()) };
        let flags = CVPixelBufferLockFlags::empty();
        // SAFETY: Only this test owns the newly allocated buffer. Lock for writing.
        assert_eq!(unsafe { CVPixelBufferLockBaseAddress(&buffer, flags) }, 0);
        let stride = CVPixelBufferGetBytesPerRow(&buffer);
        let base = CVPixelBufferGetBaseAddress(&buffer).cast::<u8>();
        assert!(stride >= 52 && !base.is_null());
        assert!(stride * 9 <= CVPixelBufferGetDataSize(&buffer));
        for y in 0..9 {
            // SAFETY: The checked allocation covers nine rows, each at least 52 bytes wide.
            unsafe { base.add(y * stride).write_bytes(y as u8 + 1, 52) };
        }
        // SAFETY: Release the write lock before exercising the read-only path.
        assert_eq!(unsafe { CVPixelBufferUnlockBaseAddress(&buffer, flags) }, 0);
        let area = PixelRect {
            left: 20,
            top: 11,
            right: 33,
            bottom: 20,
        };
        assert!(copy_buffer(&buffer, PixelRect { bottom: 21, ..area }).is_err());
        let image = copy_buffer(&buffer, area).unwrap();
        drop(buffer);
        assert_eq!(image.bounds(), area);
        assert_eq!(image.pixels().len(), 52 * 9);
        for (y, row) in image.pixels().chunks_exact(52).enumerate() {
            assert!(row.iter().all(|&byte| byte == y as u8 + 1));
        }
    }
}
