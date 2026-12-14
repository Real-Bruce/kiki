use std::sync::Arc;

use kiki_core::{
    annotation::{Editor, Shape, Tool, arrow_head},
    geometry::PixelRect,
    selection::{PixelPoint, Selection, contains},
};

use crate::engine::{Frame, Status};

#[derive(Clone, Copy)]
pub(crate) struct DisplayMap {
    x_scale: f64,
    y_scale: f64,
    bounds: PixelRect,
}

impl DisplayMap {
    fn new(bounds: PixelRect, width: f64, height: f64) -> Result<Self, Status> {
        let (pixels_wide, pixels_high) = bounds.size().ok_or(Status::Invalid)?;
        let x_scale = f64::from(pixels_wide) / width;
        let y_scale = f64::from(pixels_high) / height;
        if ![x_scale, y_scale]
            .into_iter()
            .all(|scale| (0.01..=64.0).contains(&scale))
        {
            return Err(Status::Invalid);
        }
        Ok(Self {
            x_scale,
            y_scale,
            bounds,
        })
    }

    pub(crate) fn point(self, x: f64, y: f64) -> Result<PixelPoint, Status> {
        if !x.is_finite() || !y.is_finite() {
            return Err(Status::Invalid);
        }
        Ok(PixelPoint {
            x: (x * self.x_scale)
                .round()
                .clamp(0.0, f64::from(self.bounds.right)) as i32,
            y: (y * self.y_scale)
                .round()
                .clamp(0.0, f64::from(self.bounds.bottom)) as i32,
        })
    }

    fn hit_radius(self) -> i32 {
        (5.0 * self.x_scale.max(self.y_scale)).round().max(1.0) as i32
    }
}

pub(crate) struct Document {
    pub(crate) frame: Arc<Frame>,
    map: Option<DisplayMap>,
    selection: Selection,
    editor: Editor,
    click_target: Option<(PixelPoint, PixelRect)>,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(crate) struct Vertex {
    pub x: f64,
    pub y: f64,
}

impl From<PixelPoint> for Vertex {
    fn from(point: PixelPoint) -> Self {
        Self {
            x: f64::from(point.x),
            y: f64::from(point.y),
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(crate) struct Arrow {
    pub start: Vertex,
    pub tip: Vertex,
    pub stem: Vertex,
    pub left: Vertex,
    pub right: Vertex,
    pub width: f64,
    pub rgb: u32,
    pub selected: u32,
}

impl Document {
    pub(crate) fn new(frame: Arc<Frame>) -> Result<Self, Status> {
        let bounds = PixelRect {
            left: 0,
            top: 0,
            right: i32::try_from(frame.width).map_err(|_| Status::Invalid)?,
            bottom: i32::try_from(frame.height).map_err(|_| Status::Invalid)?,
        };
        Ok(Self {
            frame,
            map: None,
            selection: Selection::new(bounds),
            editor: Editor::default(),
            click_target: None,
        })
    }

    pub(crate) fn configure(
        &mut self,
        display_id: u32,
        width: f64,
        height: f64,
    ) -> Result<(), Status> {
        if self.frame.display_id != display_id {
            return Err(Status::Invalid);
        }
        if let Some(windows) = &self.frame.windows {
            let frozen = windows.display;
            if (frozen.right - frozen.left - width).abs() > 0.5
                || (frozen.bottom - frozen.top - height).abs() > 0.5
            {
                return Err(Status::Stale);
            }
        }
        let bounds = PixelRect {
            left: 0,
            top: 0,
            right: self.frame.width as i32,
            bottom: self.frame.height as i32,
        };
        self.map = Some(DisplayMap::new(bounds, width, height)?);
        Ok(())
    }

    pub(crate) fn drag(
        &mut self,
        phase: u32,
        x: f64,
        y: f64,
        move_selection: bool,
    ) -> Result<(), Status> {
        let map = self.map.ok_or(Status::Invalid)?;
        let point = map.point(x, y)?;
        match phase {
            1 => {
                self.click_target = None;
                let radius = map.hit_radius();
                if !move_selection
                    && self.editor.tool == Tool::Arrow
                    && self.selection.resize_at(point, radius).is_none()
                    && self
                        .selection
                        .rect
                        .is_some_and(|rect| contains(rect, point))
                {
                    let hit = self.editor.hit_at(point, radius, map.x_scale as f32, true);
                    self.editor
                        .begin_at(point, hit)
                        .map_err(|_| Status::Failed)?;
                } else {
                    self.editor.selected = None;
                    if !move_selection {
                        self.click_target = self.target_at(map, x, y).map(|target| (point, target));
                    }
                    self.selection.begin(point, radius);
                }
            }
            2 if self.editor.active() => self.editor.update(point),
            2 => {
                if self.click_target.is_some_and(|(start, _)| start != point) {
                    self.click_target = None;
                }
                self.selection.update(point);
            }
            3 if self.editor.active() => self.editor.finish(point),
            3 => {
                let snap = self
                    .click_target
                    .take()
                    .filter(|(start, _)| *start == point)
                    .map(|(_, target)| target);
                self.selection.update(point);
                // Preserve a valid 1 px drag even below the shared window-click threshold.
                self.selection.finish(point, self.selection.rect.or(snap));
            }
            _ => return Err(Status::Invalid),
        }
        Ok(())
    }

    pub(crate) fn selection(&self) -> Option<PixelRect> {
        self.selection.rect
    }

    pub(crate) fn hover(&self, x: f64, y: f64) -> Option<PixelRect> {
        if self.selection.rect.is_some() || self.selection.active() {
            return None;
        }
        self.target_at(self.map?, x, y)
    }

    fn target_at(&self, map: DisplayMap, x: f64, y: f64) -> Option<PixelRect> {
        let rect = self.frame.windows.as_ref()?.at(x, y)?;
        let start = map.point(rect.left, rect.top).ok()?;
        let end = map.point(rect.right, rect.bottom).ok()?;
        let bounds = PixelRect {
            left: start.x,
            top: start.y,
            right: end.x,
            bottom: end.y,
        };
        bounds.size().map(|_| bounds)
    }

    pub(crate) fn cancel_gesture(&mut self) -> bool {
        self.click_target = None;
        self.editor.cancel() || self.selection.cancel_drag()
    }

    pub(crate) fn command(&mut self, action: u32) -> Result<(), Status> {
        if self.selection.active() || self.editor.active() {
            return Err(Status::Busy);
        }
        match action {
            1 => {
                self.editor.tool = if self.editor.tool == Tool::Arrow {
                    Tool::Select
                } else {
                    Tool::Arrow
                };
                self.editor.selected = None;
            }
            2 => self.editor.undo(),
            3 => self.editor.redo(),
            4 => self.editor.delete(),
            5 => self
                .selection
                .fullscreen(self.map.ok_or(Status::Invalid)?.bounds),
            _ => return Err(Status::Invalid),
        }
        Ok(())
    }

    pub(crate) fn edit_flags(&self) -> u32 {
        u32::from(self.editor.tool == Tool::Arrow)
            | (u32::from(self.editor.can_undo()) << 1)
            | (u32::from(self.editor.active() || self.selection.active()) << 2)
    }

    pub(crate) fn arrows(&self) -> impl Iterator<Item = Arrow> + '_ {
        self.editor
            .objects()
            .iter()
            .enumerate()
            .filter_map(|(index, object)| {
                let Shape::Arrow(a, b) = object.shape else {
                    return None;
                };
                if a == b {
                    return None;
                }
                let [left, right] = arrow_head(a, b, object.style.width).map(Vertex::from);
                let tip = Vertex::from(b);
                let stem = Vertex {
                    x: (tip.x * 2.0 + left.x + right.x) / 4.0,
                    y: (tip.y * 2.0 + left.y + right.y) / 4.0,
                };
                let [r, g, b] = object.style.color;
                Some(Arrow {
                    start: a.into(),
                    tip,
                    stem,
                    left,
                    right,
                    width: f64::from(object.style.width),
                    rgb: u32::from_be_bytes([0, r, g, b]),
                    selected: u32::from(
                        self.editor.selected == Some(index) && self.editor.tool == Tool::Arrow,
                    ),
                })
            })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reverse_retina_selection_crosses_edges_and_clamps() {
        let frame = Frame::new(vec![0; 1600 * 600 * 4], 1600, 600, 6400, 42).unwrap();
        let mut doc = Document::new(Arc::new(frame)).unwrap();
        assert_eq!(doc.configure(99, 800.0, 300.0), Err(Status::Invalid));
        assert_eq!(doc.configure(42, f64::NAN, 300.0), Err(Status::Invalid));
        doc.configure(42, 800.0, 300.0).unwrap();
        doc.drag(1, 600.0, 250.0, false).unwrap();
        doc.drag(3, 76.0, 66.0, false).unwrap();
        let selection = doc.selection().unwrap();
        assert_eq!(selection.size(), Some((1048, 368)));
        doc.drag(1, 600.0, 140.0, false).unwrap();
        doc.drag(2, 1200.0, 140.0, false).unwrap();
        assert_eq!(doc.selection().unwrap().right, 1600);
        assert!(doc.cancel_gesture());
        assert_eq!(doc.selection(), Some(selection));
        assert_eq!(doc.drag(2, f64::INFINITY, 1.0, false), Err(Status::Invalid));
    }

    #[test]
    fn one_pixel_selection_survives_mouse_up_on_a_one_x_display() {
        let frame = Frame::new(vec![0; 400], 10, 10, 40, 42).unwrap();
        let mut doc = Document::new(Arc::new(frame)).unwrap();
        doc.configure(42, 10.0, 10.0).unwrap();
        doc.drag(1, 9.0, 9.0, false).unwrap();
        doc.drag(3, 10.0, 10.0, false).unwrap();
        assert_eq!(doc.selection().unwrap().size(), Some((1, 1)));
    }
}
