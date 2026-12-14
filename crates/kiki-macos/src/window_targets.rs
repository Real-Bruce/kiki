/// Quartz points with the origin at the top left of the main display, or at the top
/// left of the captured display after clipping and translation.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct PointRect {
    pub(crate) left: f64,
    pub(crate) top: f64,
    pub(crate) right: f64,
    pub(crate) bottom: f64,
}

impl PointRect {
    pub(crate) fn from_size(left: f64, top: f64, width: f64, height: f64) -> Option<Self> {
        let right = left + width;
        let bottom = top + height;
        (right > left && bottom > top && [left, top, right, bottom].into_iter().all(f64::is_finite))
            .then_some(Self {
                left,
                top,
                right,
                bottom,
            })
    }

    pub(crate) fn contains(self, x: f64, y: f64) -> bool {
        x >= self.left && x < self.right && y >= self.top && y < self.bottom
    }

    fn clipped_to(self, display: Self) -> Option<Self> {
        let left = self.left.max(display.left);
        let top = self.top.max(display.top);
        let right = self.right.min(display.right);
        let bottom = self.bottom.min(display.bottom);
        (right > left && bottom > top).then_some(Self {
            left: left - display.left,
            top: top - display.top,
            right: right - display.left,
            bottom: bottom - display.top,
        })
    }
}

pub(crate) struct WindowCandidate {
    pub(crate) bounds: PointRect,
    pub(crate) owner: u32,
    pub(crate) level: i32,
    pub(crate) alpha: f64,
}

pub(crate) struct WindowTargets {
    pub(crate) display: PointRect,
    front_to_back: Vec<(PointRect, bool)>,
}

impl WindowTargets {
    pub(crate) fn new(
        display: PointRect,
        windows: impl IntoIterator<Item = WindowCandidate>,
        own_pid: u32,
        normal_level: i32,
    ) -> Self {
        const MAX_WINDOWS: usize = 2048;
        let front_to_back = windows
            .into_iter()
            .filter(|window| {
                window.owner != own_pid
                    && window.alpha.is_finite()
                    && window.alpha > 0.0
                    && window.level >= normal_level
            })
            .filter_map(|window| {
                Some((
                    window.bounds.clipped_to(display)?,
                    window.level == normal_level,
                ))
            })
            .take(MAX_WINDOWS)
            .collect();
        Self {
            display,
            front_to_back,
        }
    }

    pub(crate) fn at(&self, x: f64, y: f64) -> Option<PointRect> {
        // A visible menu or floating panel can cover a normal window without being a target.
        let &(bounds, selectable) = self
            .front_to_back
            .iter()
            .find(|(rect, _)| rect.contains(x, y))?;
        selectable.then_some(bounds)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frontmost_visible_window_wins_and_is_clipped_to_negative_origin_display() {
        let display = PointRect::from_size(-1920.0, -200.0, 1920.0, 1080.0).unwrap();
        let spanning = PointRect::from_size(-300.0, -320.0, 600.0, 580.0).unwrap();
        let back = PointRect::from_size(-500.0, -180.0, 480.0, 620.0).unwrap();
        let floating = PointRect::from_size(-300.0, 20.0, 50.0, 100.0).unwrap();
        let candidate = |bounds, owner, level, alpha| WindowCandidate {
            bounds,
            owner,
            level,
            alpha,
        };
        let targets = WindowTargets::new(
            display,
            [
                candidate(back, 7, 0, 1.0),
                candidate(back, 8, 0, 0.0),
                candidate(floating, 9, 3, 1.0),
                candidate(spanning, 4, 0, 1.0),
                candidate(back, 2, 0, 1.0),
            ],
            7,
            0,
        );
        assert_eq!(
            targets.at(1750.0, 300.0),
            PointRect::from_size(1620.0, 0.0, 300.0, 460.0)
        );
        assert_eq!(
            targets.at(1500.0, 290.0),
            PointRect::from_size(1420.0, 20.0, 480.0, 620.0)
        );
        assert_eq!(targets.at(1620.0, 220.0), None);
        assert_eq!(targets.at(1920.0, 300.0), None);
        assert_eq!(targets.at(1.0, 1.0), None);
    }
}
