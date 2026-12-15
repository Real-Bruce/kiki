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
}

const WHOLE_STRING: CFRange = CFRange {
    location: 0,
    length: 0,
};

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
        let string = CFString::from_str(&content);
        // SAFETY: Core Text uses the system UI font (kCTFontUIFontSystem) and a positive size.
        // The globals are immutable CFString/CFBoolean constants. Each successful Create call
        // returns an owned CF reference. The dictionary and string remain alive during creation.
        let framesetter = unsafe {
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
            let attributed = CFAttributedString::new(None, Some(&string), Some(attrs.as_opaque()))
                .ok_or(Status::Failed)?;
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
        CGContext::set_text_matrix(
            Some(context),
            CGAffineTransform {
                a: 1.0,
                b: 0.0,
                c: 0.0,
                d: 1.0,
                tx: 0.0,
                ty: 0.0,
            },
        );
        // SAFETY: The frame and the caller's exclusively used graphics context are valid for draw.
        unsafe { CTFrameDraw(&frame, context) };
        Ok(())
    }
}
