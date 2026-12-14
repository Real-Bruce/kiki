use std::ffi::c_void;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::ptr::{self, NonNull};
use std::sync::{
    Arc,
    atomic::{AtomicU64, Ordering},
};

use kiki_core::geometry::PixelRect;
use objc2::{
    msg_send,
    rc::Retained,
    runtime::{AnyClass, AnyObject, Bool},
};
use objc2_core_foundation::{CFMutableData, CFRetained, CFString, CFType};
use objc2_core_graphics::{
    CGBitmapContextCreate, CGBitmapContextCreateImage, CGColorSpace, CGContext, CGImage,
    CGImageAlphaInfo, CGImageByteOrderInfo, kCGColorSpaceSRGB,
};
use objc2_foundation::{NSArray, NSData, NSString};

use crate::document::Arrow;
use crate::engine::{Frame, Status};

pub(crate) struct Export {
    pub(crate) frame: Arc<Frame>,
    pub(crate) selection: PixelRect,
    pub(crate) arrows: Vec<Arrow>,
}

pub(crate) struct Png(pub(crate) Vec<u8>);

#[link(name = "ImageIO", kind = "framework")]
unsafe extern "C" {
    fn CGImageDestinationCreateWithData(
        data: *mut CFMutableData,
        uti: &CFString,
        count: usize,
        options: *const c_void,
    ) -> *mut CFType;
    fn CGImageDestinationAddImage(destination: &CFType, image: &CGImage, options: *const c_void);
    fn CGImageDestinationFinalize(destination: &CFType) -> bool;
}

impl Export {
    fn cropped_pixels(&self) -> Result<(Vec<u8>, usize, usize), Status> {
        let (width, height) = self.selection.size().ok_or(Status::Invalid)?;
        let width = width as usize;
        let height = height as usize;
        let stride = self.frame.row_bytes as usize;
        let left = usize::try_from(self.selection.left).map_err(|_| Status::Invalid)?;
        let top = usize::try_from(self.selection.top).map_err(|_| Status::Invalid)?;
        if left + width > self.frame.width as usize || top + height > self.frame.height as usize {
            return Err(Status::Invalid);
        }
        let mut pixels = Vec::new();
        let length = width
            .checked_mul(height)
            .and_then(|area| area.checked_mul(4))
            .ok_or(Status::Invalid)?;
        pixels
            .try_reserve_exact(length)
            .map_err(|_| Status::Failed)?;
        for row in self.frame.bytes.chunks_exact(stride).skip(top).take(height) {
            pixels.extend_from_slice(&row[left * 4..(left + width) * 4]);
        }
        Ok((pixels, width, height))
    }

    pub(crate) fn encode(&self) -> Result<Png, Status> {
        let (mut pixels, width, height) = self.cropped_pixels()?;
        // SAFETY: The CoreGraphics color-space name is process-stable. Pixels remains exclusively
        // borrowed and covers the context's full width × height × 4 until encoding finishes.
        let context = unsafe {
            let space = CGColorSpace::with_name(Some(kCGColorSpaceSRGB)).ok_or(Status::Failed)?;
            CGBitmapContextCreate(
                pixels.as_mut_ptr().cast(),
                width,
                height,
                8,
                width * 4,
                Some(&space),
                CGImageByteOrderInfo::Order32Little.0 | CGImageAlphaInfo::PremultipliedFirst.0,
            )
        }
        .ok_or(Status::Failed)?;
        CGContext::translate_ctm(
            Some(&context),
            -f64::from(self.selection.left),
            f64::from(self.selection.bottom),
        );
        CGContext::scale_ctm(Some(&context), 1.0, -1.0);
        for arrow in &self.arrows {
            draw_arrow(&context, arrow);
        }
        let image = CGBitmapContextCreateImage(Some(&context)).ok_or(Status::Failed)?;
        let data = CFMutableData::new(None, 0).ok_or(Status::Failed)?;
        let png = CFString::from_str("public.png");
        // SAFETY: ImageIO receives a new mutable data object with no concurrent access, an
        // immutable source image and valid UTI. The destination's Create reference is retained.
        let destination = unsafe {
            let raw = CGImageDestinationCreateWithData(
                CFRetained::as_ptr(&data).as_ptr(),
                &png,
                1,
                ptr::null(),
            );
            let raw = NonNull::new(raw).ok_or(Status::Failed)?;
            let destination = CFRetained::from_raw(raw);
            CGImageDestinationAddImage(&destination, &image, ptr::null());
            if !CGImageDestinationFinalize(&destination) {
                return Err(Status::Failed);
            }
            destination
        };
        drop(destination);
        // SAFETY: The image writer has finalized and released the data; no code can mutate it now.
        let bytes = unsafe { data.as_bytes_unchecked() };
        let mut owned = Vec::new();
        owned
            .try_reserve_exact(bytes.len())
            .map_err(|_| Status::Failed)?;
        owned.extend_from_slice(bytes);
        Ok(Png(owned))
    }
}

fn draw_arrow(context: &CGContext, arrow: &Arrow) {
    let ctx = Some(context);
    let [_, r, g, b] = arrow.rgb.to_be_bytes();
    let [r, g, b] = [r, g, b].map(|value| f64::from(value) / 255.0);
    CGContext::set_rgb_stroke_color(ctx, r, g, b, 1.0);
    CGContext::set_line_width(ctx, arrow.width);
    CGContext::move_to_point(ctx, arrow.start.x, arrow.start.y);
    CGContext::add_line_to_point(ctx, arrow.stem.x, arrow.stem.y);
    CGContext::stroke_path(ctx);
    CGContext::set_rgb_fill_color(ctx, r, g, b, 1.0);
    CGContext::move_to_point(ctx, arrow.tip.x, arrow.tip.y);
    CGContext::add_line_to_point(ctx, arrow.left.x, arrow.left.y);
    CGContext::add_line_to_point(ctx, arrow.right.x, arrow.right.y);
    CGContext::close_path(ctx);
    CGContext::fill_path(ctx);
}

#[link(name = "AppKit", kind = "framework")]
unsafe extern "C" {}

pub(crate) fn publish(png: &Png) -> Result<(), Status> {
    let item_class = AnyClass::get(c"NSPasteboardItem").ok_or(Status::Failed)?;
    let clipboard_class = AnyClass::get(c"NSPasteboard").ok_or(Status::Failed)?;
    let png_type = NSString::from_str("public.png");
    // SAFETY: This runs on the main thread. NSData copies the live byte slice. The named
    // AppKit classes accept these selectors and all Cocoa objects stay retained for the call.
    unsafe {
        let data = NSData::dataWithBytes_length(png.0.as_ptr().cast(), png.0.len());
        let item: Option<Retained<AnyObject>> = msg_send![item_class, new];
        let item = item.ok_or(Status::Failed)?;
        let prepared: Bool = msg_send![&item, setData: &*data, forType: &*png_type];
        if !prepared.as_bool() {
            return Err(Status::Failed);
        }
        let items = NSArray::from_retained_slice(&[item]);
        let clipboard: Option<Retained<AnyObject>> = msg_send![clipboard_class, generalPasteboard];
        let clipboard = clipboard.ok_or(Status::Failed)?;
        let _: isize = msg_send![&clipboard, clearContents];
        let written: Bool = msg_send![&clipboard, writeObjects: &*items];
        written.as_bool().then_some(()).ok_or(Status::Failed)
    }
}

struct StagingFile {
    path: PathBuf,
    replaced: bool,
}

impl Drop for StagingFile {
    fn drop(&mut self) {
        if !self.replaced {
            let _ = fs::remove_file(&self.path);
        }
    }
}

pub(crate) fn save(png: &Png, destination: &Path) -> io::Result<()> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let parent = destination
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .ok_or(io::ErrorKind::InvalidInput)?;
    if destination.file_name().is_none() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    for _ in 0..16 {
        let serial = NEXT.fetch_add(1, Ordering::Relaxed);
        let path = parent.join(format!(".kiki-{}-{serial}.tmp", std::process::id()));
        let mut file = match OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path)
        {
            Ok(file) => file,
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(error),
        };
        let mut staging = StagingFile {
            path,
            replaced: false,
        };
        file.write_all(&png.0)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&staging.path, destination)?;
        staging.replaced = true;
        return Ok(());
    }
    Err(io::ErrorKind::AlreadyExists.into())
}
