use objc2_core_foundation::{
    CFArray, CFBoolean, CFDictionary, CFNumber, CFRetained, CFString, CFType, CGRect,
};
use objc2_core_graphics::{
    CGRectMakeWithDictionaryRepresentation, CGWindowListCopyWindowInfo, CGWindowListOption,
    kCGNormalWindowLevel, kCGNullWindowID, kCGWindowAlpha, kCGWindowBounds, kCGWindowIsOnscreen,
    kCGWindowLayer, kCGWindowNumber, kCGWindowOwnerPID,
};

use crate::window_targets::{PointRect, WindowCandidate, WindowTargets};

type WindowInfo = CFDictionary<CFString, CFType>;

fn on_screen() -> Option<CFRetained<CFArray<WindowInfo>>> {
    let options =
        CGWindowListOption::OptionOnScreenOnly | CGWindowListOption::ExcludeDesktopElements;
    CGWindowListCopyWindowInfo(options, kCGNullWindowID).map(|array| {
        // SAFETY: Quartz returns a retained array of dictionaries with CFString keys and
        // CF object values. Individual field types are validated below.
        unsafe { CFRetained::cast_unchecked::<CFArray<WindowInfo>>(array) }
    })
}

#[derive(Debug, PartialEq)]
pub(crate) struct ScrollTarget {
    window: i32,
    owner: u32,
    bounds: PointRect,
}

// Follow the frontmost ordinary window beneath the output center. Ignore
// our own overlay and full-display system layers, as in ordinary selection.
pub(crate) fn scroll_target(screen: PointRect, selection: PointRect) -> Option<ScrollTarget> {
    let x = (selection.left + selection.right) / 2.;
    let y = (selection.top + selection.bottom) / 2.;
    for info in on_screen()?.iter().take(2048) {
        let Some(item) = candidate(&info) else {
            continue;
        };
        if item.owner == std::process::id()
            || item.alpha <= 0.
            || !item.bounds.contains(x, y)
            || item.level < kCGNormalWindowLevel
        {
            continue;
        }
        if item.level != kCGNormalWindowLevel {
            if item.bounds.intersection(screen) == Some(screen) {
                continue;
            }
            return None;
        }
        // SAFETY: This immutable Quartz key is valid for the process lifetime.
        let window = number(&info, unsafe { kCGWindowNumber })?.as_i32()?;
        return Some(ScrollTarget {
            window,
            owner: item.owner,
            bounds: item.bounds,
        });
    }
    None
}

pub(crate) fn snapshot(display: PointRect) -> WindowTargets {
    let list = on_screen();
    let windows = list
        .iter()
        .flat_map(|array| array.iter())
        .filter_map(|value| candidate(&value));
    WindowTargets::new(display, windows, std::process::id(), kCGNormalWindowLevel)
}

fn number(record: &WindowInfo, key: &CFString) -> Option<CFRetained<CFNumber>> {
    record.get(key)?.downcast().ok()
}

fn candidate(record: &WindowInfo) -> Option<WindowCandidate> {
    // SAFETY: These immutable dictionary keys are supplied by CoreGraphics and live for the process.
    let (owner, level, alpha, bounds, onscreen) = unsafe {
        (
            kCGWindowOwnerPID,
            kCGWindowLayer,
            kCGWindowAlpha,
            kCGWindowBounds,
            kCGWindowIsOnscreen,
        )
    };
    if let Some(visible) = record.get(onscreen)
        && !visible.downcast_ref::<CFBoolean>()?.value()
    {
        return None;
    }
    let owner = u32::try_from(number(record, owner)?.as_i32()?).ok()?;
    let level = number(record, level)?.as_i32()?;
    let alpha = number(record, alpha)?.as_f64()?;
    let bounds = record.get(bounds)?.downcast::<CFDictionary>().ok()?;
    let mut rect = CGRect::ZERO;
    // SAFETY: The dictionary was type-checked and the function validates the rectangle representation.
    if !unsafe { CGRectMakeWithDictionaryRepresentation(Some(&bounds), &mut rect) } {
        return None;
    }
    Some(WindowCandidate {
        bounds: point_rect(rect)?,
        owner,
        level,
        alpha,
    })
}

pub(crate) fn point_rect(rect: CGRect) -> Option<PointRect> {
    PointRect::from_size(
        rect.origin.x,
        rect.origin.y,
        rect.size.width,
        rect.size.height,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use objc2_core_foundation::{CGPoint, CGSize};
    use objc2_core_graphics::CGRectCreateDictionaryRepresentation;

    #[test]
    fn quartz_records_decode_and_offscreen_windows_do_not_become_targets() {
        let rect = CGRect::new(CGPoint::new(-40.0, -200.0), CGSize::new(320.0, 240.0));
        let bounds = CGRectCreateDictionaryRepresentation(rect);
        let owner = CFNumber::new_i32(89);
        let layer = CFNumber::new_i32(0);
        let alpha = CFNumber::new_f64(1.0);
        // SAFETY: These system key constants are immutable and valid for this test's lifetime.
        let keys = unsafe {
            [
                kCGWindowOwnerPID,
                kCGWindowLayer,
                kCGWindowAlpha,
                kCGWindowBounds,
                kCGWindowIsOnscreen,
            ]
        };
        let record = |visible| {
            WindowInfo::from_slices(
                &keys,
                &[&owner, &layer, &alpha, &bounds, CFBoolean::new(visible)],
            )
        };
        let window = candidate(&record(true)).unwrap();
        assert_eq!(
            window.bounds,
            PointRect::from_size(-40.0, -200.0, 320.0, 240.0).unwrap()
        );
        assert_eq!(window.owner, 89);
        assert!(candidate(&record(false)).is_none());
        let incomplete = WindowInfo::from_slices(&keys[..1], &[&owner]);
        assert!(candidate(&incomplete).is_none());
    }
}
