use std::ffi::c_void;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::ptr::{self, NonNull};
use std::sync::atomic::{AtomicU64, Ordering};

use objc2::{
    msg_send,
    rc::Retained,
    runtime::{AnyClass, AnyObject, Bool},
};
use objc2_core_foundation::{CFMutableData, CFRetained, CFString, CFType, CGPoint, CGRect, CGSize};
use objc2_core_graphics::{
    CGBitmapContextCreate, CGBitmapContextCreateImage, CGColorSpace, CGContext, CGImage,
    CGImageAlphaInfo, CGImageByteOrderInfo, CGLineCap, CGLineJoin, kCGColorSpaceSRGB,
};
use objc2_foundation::{NSArray, NSData, NSString};

use crate::annotations::{Annotation, Annotations, Kind, Vertex};
use crate::desktop::Plan;
use crate::engine::Status;

pub(crate) struct Export {
    pub(crate) plan: Plan,
    pub(crate) annotations: Annotations,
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
    pub(crate) fn encode(&self) -> Result<Png, Status> {
        let mut pixels = self.plan.pixels()?;
        let width = self.plan.layout.width as usize;
        let height = self.plan.layout.height as usize;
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
        let ctx = Some(&*context);
        CGContext::translate_ctm(ctx, 0.0, height as f64);
        CGContext::scale_ctm(ctx, 1.0, -1.0);
        // An annotation spanning a physical gap must leave the gap transparent.
        CGContext::begin_path(ctx);
        for tile in &self.plan.tiles {
            let rect = tile.destination;
            let (width, height) = rect.size().ok_or(Status::Invalid)?;
            CGContext::add_rect(
                ctx,
                CGRect::new(
                    CGPoint::new(f64::from(rect.left), f64::from(rect.top)),
                    CGSize::new(f64::from(width), f64::from(height)),
                ),
            );
        }
        CGContext::clip(ctx);
        for annotation in &self.annotations.items {
            if matches!(annotation.kind, Kind::Text) {
                self.annotations.texts[annotation.text_index].draw(&context)?;
                continue;
            }
            let vertices =
                &self.annotations.vertices[annotation.first..annotation.first + annotation.count];
            draw_annotation(&context, annotation, vertices);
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

fn draw_annotation(context: &CGContext, annotation: &Annotation, vertices: &[Vertex]) {
    let ctx = Some(context);
    let [_, r, g, b] = annotation.rgb.to_be_bytes();
    let [r, g, b] = [r, g, b].map(|value| f64::from(value) / 255.0);
    CGContext::set_rgb_stroke_color(ctx, r, g, b, 1.0);
    CGContext::set_rgb_fill_color(ctx, r, g, b, 1.0);
    CGContext::set_line_width(ctx, annotation.width);
    CGContext::begin_path(ctx);
    let start = |point: &Vertex| CGContext::move_to_point(ctx, point.x, point.y);
    let line = |point: &Vertex| CGContext::add_line_to_point(ctx, point.x, point.y);
    match (annotation.kind, vertices) {
        (Kind::Arrow, [tail, tip, stem, left, right]) => {
            CGContext::set_line_cap(ctx, CGLineCap::Butt);
            start(tail);
            line(stem);
            CGContext::stroke_path(ctx);
            start(tip);
            line(left);
            line(right);
            CGContext::close_path(ctx);
            CGContext::fill_path(ctx);
        }
        (Kind::Rectangle, [tl, _, tr, _, br, _, bl, _]) => {
            CGContext::set_line_join(ctx, CGLineJoin::Miter);
            start(tl);
            [tr, br, bl].into_iter().for_each(line);
            CGContext::close_path(ctx);
            CGContext::stroke_path(ctx);
        }
        (Kind::Pen, [point]) => {
            let radius = annotation.width / 2.0;
            CGContext::fill_ellipse_in_rect(
                ctx,
                CGRect::new(
                    CGPoint::new(point.x - radius, point.y - radius),
                    CGSize::new(annotation.width, annotation.width),
                ),
            );
        }
        (Kind::Pen, [first, rest @ ..]) => {
            CGContext::set_line_cap(ctx, CGLineCap::Round);
            CGContext::set_line_join(ctx, CGLineJoin::Round);
            start(first);
            rest.iter().for_each(line);
            CGContext::stroke_path(ctx);
        }
        _ => {}
    }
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
