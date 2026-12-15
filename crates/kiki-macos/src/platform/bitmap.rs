use objc2_core_foundation::CFRetained;
use objc2_core_graphics::{
    CGColorSpace, CGImageAlphaInfo, CGImageByteOrderInfo, kCGColorSpaceSRGB,
};

use crate::engine::Status;

pub(super) const PREMULTIPLIED_BGRA8: u32 =
    CGImageByteOrderInfo::Order32Little.0 | CGImageAlphaInfo::PremultipliedFirst.0;

pub(super) fn srgb() -> Result<CFRetained<CGColorSpace>, Status> {
    // SAFETY: The immutable CoreGraphics color space name is valid for the process lifetime.
    CGColorSpace::with_name(Some(unsafe { kCGColorSpaceSRGB })).ok_or(Status::Failed)
}
