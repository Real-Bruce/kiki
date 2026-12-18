/// Quartz points with the origin at the top left of the main display.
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

    pub(crate) fn intersection(self, display: Self) -> Option<Self> {
        let left = self.left.max(display.left);
        let top = self.top.max(display.top);
        let right = self.right.min(display.right);
        let bottom = self.bottom.min(display.bottom);
        (right > left && bottom > top).then_some(Self {
            left,
            top,
            right,
            bottom,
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
                    window.bounds.intersection(display)?,
                    window.level == normal_level,
                ))
            })
            .take(MAX_WINDOWS)
            .collect();
        Self { front_to_back }
    }

    pub(crate) fn at(&self, screen: PointRect, x: f64, y: f64) -> Option<PointRect> {
        // Quartz can report a screen-sized overlay at Dock level even over ordinary
        // windows. Skip such layers on the pointer's display, but keep local panels
        // as blockers and full-screen normal windows as selectable targets.
        let &(bounds, selectable) = self.front_to_back.iter().find(|(rect, selectable)| {
            rect.contains(x, y) && (*selectable || rect.intersection(screen) != Some(screen))
        })?;
        selectable.then_some(bounds)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn display_overlay_does_not_hide_windows_on_a_secondary_display() {
        let desktop = PointRect::from_size(-800.0, 0.0, 2000.0, 900.0).unwrap();
        let screen = PointRect::from_size(-800.0, 0.0, 800.0, 600.0).unwrap();
        let panel = PointRect::from_size(-500.0, 50.0, 100.0, 100.0).unwrap();
        let window = PointRect::from_size(-700.0, 20.0, 900.0, 400.0).unwrap();
        let candidate = |bounds, level| WindowCandidate {
            bounds,
            owner: 42,
            level,
            alpha: 1.0,
        };
        let targets = WindowTargets::new(
            desktop,
            [
                candidate(screen, 20),
                candidate(panel, 8),
                candidate(window, 0),
                candidate(screen, 0),
            ],
            7,
            0,
        );
        assert_eq!(targets.at(screen, -600.0, 100.0), Some(window));
        assert_eq!(targets.at(screen, -450.0, 100.0), None);
        assert_eq!(targets.at(screen, -600.0, 550.0), Some(screen));
    }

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
            targets.at(display, -170.0, 100.0),
            PointRect::from_size(-300.0, -200.0, 300.0, 460.0)
        );
        assert_eq!(
            targets.at(display, -420.0, 90.0),
            PointRect::from_size(-500.0, -180.0, 480.0, 620.0)
        );
        assert_eq!(targets.at(display, -300.0, 20.0), None);
        assert_eq!(targets.at(display, 0.0, 100.0), None);
        assert_eq!(targets.at(display, -1919.0, -199.0), None);
    }
}
