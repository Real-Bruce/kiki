use std::{borrow::Cow, ptr};

use objc2_core_foundation::{
    CFAttributedString, CFDictionary, CFRange, CFRetained, CFString, CFType, CGAffineTransform,
    CGPoint, CGRect, CGSize, kCFBooleanTrue,
};
use objc2_core_graphics::{CGContext, CGPath};

use crate::engine::Status;

#[link(name = "CoreText", kind = "framework")]
unsafe extern "C" {
    static kCTFontAttributeName: &'static CFString;
    static kCTForegroundColorFromContextAttributeName: &'static CFString;
    fn CTFontCreateUIFontForLanguage(
        kind: u32,
        size: f64,
        language: Option<&CFString>,
    ) -> *mut CFType;
    fn CTFramesetterCreateWithAttributedString(string: &CFAttributedString) -> *mut CFType;
    fn CTFramesetterSuggestFrameSizeWithConstraints(
        framesetter: &CFType,
        range: CFRange,
        attributes: *const CFDictionary,
        constraints: CGSize,
        fit: *mut CFRange,
    ) -> CGSize;
    fn CTFramesetterCreateFrame(
        framesetter: &CFType,
        range: CFRange,
        path: &CGPath,
        attributes: *const CFDictionary,
    ) -> *mut CFType;
    fn CTFrameDraw(frame: &CFType, context: &CGContext);
    fn CTLineCreateWithAttributedString(string: &CFAttributedString) -> *mut CFType;
    fn CTLineGetBoundsWithOptions(line: &CFType, options: u64) -> CGRect;
    fn CTLineDraw(line: &CFType, context: &CGContext);
}

const WHOLE_STRING: CFRange = CFRange {
    location: 0,
    length: 0,
};
const IDENTITY: CGAffineTransform = CGAffineTransform {
    a: 1.0,
    b: 0.0,
    c: 0.0,
    d: 1.0,
    tx: 0.0,
    ty: 0.0,
};

fn attributed_text(content: &str, size: f64) -> Result<CFRetained<CFAttributedString>, Status> {
    let string = CFString::from_str(content);
    // SAFETY: The font is created with a positive size and its retained reference and the
    // immutable attribute keys stay valid while Core Foundation creates the string.
    unsafe {
        let font = ptr::NonNull::new(CTFontCreateUIFontForLanguage(2, size, None))
            .ok_or(Status::Failed)?;
        let font = CFRetained::from_raw(font);
        let use_color: &CFType = kCFBooleanTrue.ok_or(Status::Failed)?.as_ref();
        let attrs = CFDictionary::from_slices(
            &[
                kCTFontAttributeName,
                kCTForegroundColorFromContextAttributeName,
            ],
            &[&*font, use_color],
        );
        CFAttributedString::new(None, Some(&string), Some(attrs.as_opaque())).ok_or(Status::Failed)
    }
}

/// Draw the ink centered on the origin of an exclusive y-up context.
pub(crate) fn draw_centered_number(
    context: &CGContext,
    number: u32,
    diameter: f64,
) -> Result<(), Status> {
    let label = number.to_string();
    let size = diameter * 0.56_f64.min(1.35 / label.len() as f64);
    let attributed = attributed_text(&label, size)?;
    // SAFETY: Core Text retains the owned line. The attributed string and exclusive context
    // are valid for the synchronous creation, measurement and drawing calls.
    unsafe {
        let raw = ptr::NonNull::new(CTLineCreateWithAttributedString(&attributed))
            .ok_or(Status::Failed)?;
        let line = CFRetained::from_raw(raw);
        const GLYPH_PATH_BOUNDS: u64 = 1 << 3; // kCTLineBoundsUseGlyphPathBounds
        let bounds = CTLineGetBoundsWithOptions(&line, GLYPH_PATH_BOUNDS);
        let ctx = Some(context);
        CGContext::set_text_matrix(ctx, IDENTITY);
        CGContext::set_text_position(
            ctx,
            -bounds.origin.x - bounds.size.width / 2.0,
            -bounds.origin.y - bounds.size.height / 2.0,
        );
        CTLineDraw(&line, context);
    }
    Ok(())
}

pub(crate) struct TextLayout {
    framesetter: CFRetained<CFType>,
    pub width: f64,
    pub height: f64,
}

impl TextLayout {
    pub(crate) fn new(content: &str, size: f64, wrap_width: f64) -> Result<Self, Status> {
        // Keep wide glyphs drawable when a narrow text box is enlarged after creation.
        let wrap_width = wrap_width.max(size * 2.0);
        // Give the final blank line an invisible glyph so Core Text includes its line height.
        let content = if content.is_empty() || content.ends_with('\n') {
            Cow::Owned(format!("{content}\u{200b}"))
        } else {
            Cow::Borrowed(content)
        };
        let attributed = attributed_text(&content, size)?;
        // SAFETY: The attributed string stays alive during creation and the result is owned.
        let framesetter = unsafe {
            let raw = ptr::NonNull::new(CTFramesetterCreateWithAttributedString(&attributed))
                .ok_or(Status::Failed)?;
            CFRetained::from_raw(raw)
        };
        // SAFETY: The framesetter is retained and local to this operation. The zero range means
        // the full string. Optional attributes and the fit-range output are unused.
        let measured = unsafe {
            CTFramesetterSuggestFrameSizeWithConstraints(
                &framesetter,
                WHOLE_STRING,
                ptr::null(),
                CGSize::new(wrap_width, f64::MAX),
                ptr::null_mut(),
            )
        };
        if !measured.width.is_finite() || !measured.height.is_finite() || measured.height < 0.0 {
            return Err(Status::Failed);
        }
        Ok(Self {
            framesetter,
            width: (measured.width.ceil() + 2.0).clamp(1.0, wrap_width),
            height: measured.height.ceil().max(size) + 2.0,
        })
    }

    pub(crate) fn draw(&self, context: &CGContext) -> Result<(), Status> {
        let rect = CGRect::new(CGPoint::new(0.0, 0.0), CGSize::new(self.width, self.height));
        // SAFETY: A null transform builds an untransformed path. All objects are retained for
        // the synchronous frame creation/draw on this thread. The Create result is owned.
        let frame = unsafe {
            let path = CGPath::with_rect(rect, ptr::null());
            let raw = CTFramesetterCreateFrame(&self.framesetter, WHOLE_STRING, &path, ptr::null());
            CFRetained::from_raw(ptr::NonNull::new(raw).ok_or(Status::Failed)?)
        };
        CGContext::set_text_matrix(Some(context), IDENTITY);
        // SAFETY: The frame and the caller's exclusively used graphics context are valid for draw.
        unsafe { CTFrameDraw(&frame, context) };
        Ok(())
    }
}
