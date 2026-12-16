use std::ffi::c_void;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::ptr::{self, NonNull};
use std::sync::atomic::{AtomicU64, Ordering};

use kiki_core::{
    config::{MAX_CORNER_RADIUS, OutputFormat},
    geometry::PixelRect,
    image::for_each_rounded_corner_pixel,
};
use objc2::{
    msg_send,
    rc::Retained,
    runtime::{AnyClass, AnyObject, Bool},
};
use objc2_core_foundation::{
    CFDictionary, CFMutableData, CFNumber, CFRetained, CFString, CFType, CGPoint, CGRect, CGSize,
};
use objc2_core_graphics::{
    CGBitmapContextCreate, CGBitmapContextCreateImage, CGBitmapContextGetBytesPerRow,
    CGBitmapContextGetData, CGContext, CGImage, CGLineCap, CGLineJoin,
};
use objc2_foundation::{NSArray, NSData, NSString};

use crate::annotations::{Annotation, Annotations, Kind, Vertex};
use crate::desktop::{Plan, packed_bgra_layout};
use crate::engine::Status;

use super::bitmap::{PREMULTIPLIED_BGRA8, srgb};

pub(crate) struct Export {
    pub(crate) plan: Plan,
    pub(crate) annotations: Annotations,
}

pub(crate) struct EncodedImage {
    format: OutputFormat,
    bytes: Vec<u8>,
}

#[link(name = "ImageIO", kind = "framework")]
unsafe extern "C" {
    static kCGImageDestinationLossyCompressionQuality: &'static CFString;
    fn CGImageDestinationCreateWithData(
        data: *mut CFMutableData,
        uti: &CFString,
        count: usize,
        options: *const c_void,
    ) -> *mut CFType;
    fn CGImageDestinationAddImage(
        destination: &CFType,
        image: &CGImage,
        options: Option<&CFDictionary>,
    );
    fn CGImageDestinationFinalize(destination: &CFType) -> bool;
}

impl Export {
    pub(crate) fn render(&self, corner_radius: u16) -> Result<CFRetained<CGImage>, Status> {
        let (context, stride, length) = self.background(self.plan.bounds())?;
        if !self.annotations.items.is_empty() {
            self.draw_annotations(&context)?;
        }
        if corner_radius > 0 {
            let data =
                NonNull::new(CGBitmapContextGetData(Some(&context))).ok_or(Status::Failed)?;
            // SAFETY: Drawing has returned, and this thread owns the context. The mutable borrow
            // ends before the resulting image is created from this backing.
            let pixels: &mut [u8] =
                unsafe { std::slice::from_raw_parts_mut(data.cast().as_ptr(), length) };
            for_each_rounded_corner_pixel(
                self.plan.layout.width as usize,
                self.plan.layout.height as usize,
                corner_radius.min(MAX_CORNER_RADIUS),
                |x, y, coverage| {
                    let offset = y * stride as usize + x * 4;
                    // Mask RGB and alpha together because the bitmap is premultiplied.
                    for channel in &mut pixels[offset..offset + 4] {
                        *channel = (f64::from(*channel) * coverage).round() as u8;
                    }
                },
            );
        }
        CGBitmapContextCreateImage(Some(&context)).ok_or(Status::Failed)
    }

    pub(crate) fn render_mosaics(&self) -> Result<(PixelRect, CFRetained<CGImage>), Status> {
        let bounds = self
            .annotations
            .mosaics
            .iter()
            .filter_map(|(bounds, _)| self.plan.bounds().intersection(*bounds))
            .reduce(|a, b| PixelRect {
                left: a.left.min(b.left),
                top: a.top.min(b.top),
                right: a.right.max(b.right),
                bottom: a.bottom.max(b.bottom),
            })
            .ok_or(Status::Pending)?;
        let (context, _, _) = self.background(bounds)?;
        let image = CGBitmapContextCreateImage(Some(&context)).ok_or(Status::Failed)?;
        Ok((bounds, image))
    }

    fn background(&self, region: PixelRect) -> Result<(CFRetained<CGContext>, u32, usize), Status> {
        let (width, height) = region.size().ok_or(Status::Invalid)?;
        let (stride, length) = packed_bgra_layout(width, height)?;
        let space = srgb()?;
        // SAFETY: The dimensions and stride were checked. A null data pointer lets CoreGraphics
        // allocate and own the premultiplied bitmap backing.
        let context = unsafe {
            CGBitmapContextCreate(
                ptr::null_mut(),
                width as usize,
                height as usize,
                8,
                stride as usize,
                Some(&space),
                PREMULTIPLIED_BGRA8,
            )
        }
        .ok_or(Status::Failed)?;
        if CGBitmapContextGetBytesPerRow(Some(&context)) != stride as usize {
            return Err(Status::Failed);
        }
        {
            let data = NonNull::new(CGBitmapContextGetData(Some(&context)).cast::<u8>())
                .ok_or(Status::Failed)?;
            // SAFETY: The context owns length bytes. This borrow ends before drawing begins,
            // and the context and its backing have not escaped this call.
            let pixels = unsafe {
                // Initialize the whole allocation so inter-display gaps remain transparent.
                data.as_ptr().write_bytes(0, length);
                std::slice::from_raw_parts_mut(data.as_ptr(), length)
            };
            self.plan.crop_into(region, pixels)?;
            self.plan
                .pixelate(region, pixels, &self.annotations.mosaics);
        }
        Ok((context, stride, length))
    }

    fn draw_annotations(&self, context: &CGContext) -> Result<(), Status> {
        let ctx = Some(context);
        CGContext::translate_ctm(ctx, 0.0, f64::from(self.plan.layout.height));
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
        for (index, annotation) in self.annotations.items.iter().enumerate() {
            if matches!(annotation.kind, Kind::Mosaic) {
                continue; // The background has already been pixelated.
            }
            if matches!(annotation.kind, Kind::Text) {
                self.annotations.texts[annotation.text_index].draw(context)?;
                continue;
            }
            if matches!(annotation.kind, Kind::Sequence) {
                self.annotations.draw_sequence(index, context)?;
                continue;
            }
            let vertices =
                &self.annotations.vertices[annotation.first..annotation.first + annotation.count];
            draw_annotation(context, annotation, vertices);
        }
        Ok(())
    }
}

pub(crate) fn encode(image: &CGImage, format: OutputFormat) -> Result<EncodedImage, Status> {
    let data = CFMutableData::new(None, 0).ok_or(Status::Failed)?;
    let uti = CFString::from_str(match format {
        OutputFormat::Png => "public.png",
        OutputFormat::Jpeg => "public.jpeg",
    });
    let options = if format == OutputFormat::Jpeg {
        let quality = CFNumber::new_f64(0.90);
        // SAFETY: The ImageIO key is an immutable CFString with process lifetime.
        let key = unsafe { kCGImageDestinationLossyCompressionQuality };
        Some(CFDictionary::from_slices(&[key], &[&*quality]))
    } else {
        None
    };
    // SAFETY: ImageIO receives a new mutable data object with no concurrent access, an
    // immutable source image and valid UTI. The destination's Create reference is retained.
    let destination = unsafe {
        let raw = CGImageDestinationCreateWithData(
            CFRetained::as_ptr(&data).as_ptr(),
            &uti,
            1,
            ptr::null(),
        );
        let raw = NonNull::new(raw).ok_or(Status::Failed)?;
        let destination = CFRetained::from_raw(raw);
        // ImageIO writes straight-alpha PNG or composites alpha over its default white for JPEG.
        CGImageDestinationAddImage(
            &destination,
            image,
            options.as_deref().map(CFDictionary::as_opaque),
        );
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
    Ok(EncodedImage {
        format,
        bytes: owned,
    })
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

pub(crate) fn publish(image: &EncodedImage) -> Result<(), Status> {
    if image.format != OutputFormat::Png {
        return Err(Status::Invalid);
    }
    let item_class = AnyClass::get(c"NSPasteboardItem").ok_or(Status::Failed)?;
    let clipboard_class = AnyClass::get(c"NSPasteboard").ok_or(Status::Failed)?;
    let png_type = NSString::from_str("public.png");
    // SAFETY: This runs on the main thread. NSData copies the live byte slice. The named
    // AppKit classes accept these selectors and all Cocoa objects stay retained for the call.
    unsafe {
        let data = NSData::dataWithBytes_length(image.bytes.as_ptr().cast(), image.bytes.len());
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

pub(crate) fn save(image: &EncodedImage, destination: &Path) -> io::Result<()> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let parent = destination
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .ok_or(io::ErrorKind::InvalidInput)?;
    if !destination
        .extension()
        .and_then(|value| value.to_str())
        .is_some_and(|value| value.eq_ignore_ascii_case(image.format.extension()))
    {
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
        file.write_all(&image.bytes)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&staging.path, destination)?;
        staging.replaced = true;
        return Ok(());
    }
    Err(io::ErrorKind::AlreadyExists.into())
}
