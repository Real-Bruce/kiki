use std::sync::Arc;

use kiki_core::{
    annotation::{Editor, Object, ObjectHit, Shape, Tool, arrow_head},
    geometry::PixelRect,
    selection::{PixelPoint, Selection, contains},
};

use crate::desktop::{Desktop, Plan, RenderLayout, UNITS_PER_POINT, desktop_point, desktop_rect};
use crate::engine::Status;

pub(crate) struct Document {
    desktop: Arc<Desktop>,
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
    pub(crate) fn new(desktop: Arc<Desktop>) -> Result<Self, Status> {
        let bounds = desktop_rect(desktop.bounds)?;
        Ok(Self {
            desktop,
            selection: Selection::new(bounds),
            editor: Editor::default(),
            click_target: None,
        })
    }

    pub(crate) fn configure(&self, display_id: u32, width: f64, height: f64) -> Result<(), Status> {
        if !width.is_finite() || !height.is_finite() || width <= 0.0 || height <= 0.0 {
            return Err(Status::Invalid);
        }
        let frozen = self.desktop.display(display_id)?.bounds;
        if (frozen.right - frozen.left - width).abs() > 0.5
            || (frozen.bottom - frozen.top - height).abs() > 0.5
        {
            return Err(Status::Stale);
        }
        Ok(())
    }

    pub(crate) fn drag(
        &mut self,
        phase: u32,
        x: f64,
        y: f64,
        move_selection: bool,
    ) -> Result<(), Status> {
        let point = desktop_point(x, y)?;
        match phase {
            1 => {
                self.click_target = None;
                let radius = (5.0 * UNITS_PER_POINT) as i32;
                if !move_selection
                    && self.editor.tool == Tool::Arrow
                    && self.selection.resize_at(point, radius).is_none()
                    && self
                        .selection
                        .rect
                        .is_some_and(|rect| contains(rect, point))
                {
                    let hit = self.arrow_hit(point);
                    self.editor
                        .begin_at(point, hit)
                        .map_err(|_| Status::Failed)?;
                } else {
                    self.editor.selected = None;
                    if !move_selection {
                        self.click_target = self.target_at(x, y).map(|target| (point, target));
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
                let click = self.click_target.take().filter(|(start, _)| {
                    let slop = (UNITS_PER_POINT / 4.0) as u32;
                    start.x.abs_diff(point.x) <= slop && start.y.abs_diff(point.y) <= slop
                });
                if let Some((start, target)) = click {
                    self.selection.finish(start, Some(target));
                } else {
                    self.selection.update(point);
                    self.selection.finish(point, self.selection.rect);
                }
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
        self.target_at(x, y)
    }

    fn target_at(&self, x: f64, y: f64) -> Option<PixelRect> {
        if !self
            .desktop
            .frames
            .iter()
            .any(|frame| frame.bounds.contains(x, y))
        {
            return None;
        }
        let rect = self.desktop.windows.as_ref()?.at(x, y)?;
        desktop_rect(rect).ok()
    }

    pub(crate) fn plan(&self) -> Option<Plan> {
        self.desktop.plan(self.selection.rect?)
    }

    fn arrow_hit(&self, point: PixelPoint) -> Option<ObjectHit> {
        let layout = self.plan()?.layout;
        let point = layout.pixel(point);
        let tolerance = 5.0 * layout.sx.max(layout.sy);
        let distance = |endpoint: PixelPoint| {
            (f64::from(point.x) - f64::from(endpoint.x))
                .hypot(f64::from(point.y) - f64::from(endpoint.y))
        };
        let project = |object: &Object| {
            let Shape::Arrow(a, b) = object.shape else {
                return None;
            };
            Some((layout.pixel(a), layout.pixel(b)))
        };
        let endpoint = |index, a, b| {
            let (start, end) = (distance(a), distance(b));
            (start.min(end) <= tolerance)
                .then_some(ObjectHit::Handle(index, usize::from(end < start)))
        };
        let objects = self.editor.objects();
        if let Some(index) = self.editor.selected
            && let Some((a, b)) = objects.get(index).and_then(project)
            && let Some(hit) = endpoint(index, a, b)
        {
            return Some(hit);
        }
        objects
            .iter()
            .enumerate()
            .rev()
            .find_map(|(index, object)| {
                let (a, b) = project(object)?;
                let projected = Object {
                    shape: Shape::Arrow(a, b),
                    style: object.style,
                };
                projected
                    .hit(point, tolerance)
                    .then(|| endpoint(index, a, b).unwrap_or(ObjectHit::Move(index)))
            })
    }

    pub(crate) fn cancel_gesture(&mut self) -> bool {
        self.click_target = None;
        self.editor.cancel() || self.selection.cancel_drag()
    }

    pub(crate) fn command(&mut self, action: u32, display_id: u32) -> Result<(), Status> {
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
                .fullscreen(desktop_rect(self.desktop.display(display_id)?.bounds)?),
            _ => return Err(Status::Invalid),
        }
        Ok(())
    }

    pub(crate) fn edit_flags(&self) -> u32 {
        u32::from(self.editor.tool == Tool::Arrow)
            | (u32::from(self.editor.can_undo()) << 1)
            | (u32::from(self.editor.active() || self.selection.active()) << 2)
    }

    pub(crate) fn arrows(&self, layout: RenderLayout) -> impl Iterator<Item = Arrow> + '_ {
        self.editor
            .objects()
            .iter()
            .enumerate()
            .filter_map(move |(index, object)| {
                let Shape::Arrow(a, b) = object.shape else {
                    return None;
                };
                let (a, b) = (layout.pixel(a), layout.pixel(b));
                if a == b || layout.width == 0 {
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
    use crate::{desktop::Frame, window_targets::PointRect};

    #[test]
    fn reverse_retina_selection_crosses_edges_and_clamps() {
        let mut frame = Frame::new(vec![0; 1600 * 600 * 4], 1600, 600, 6400, 42).unwrap();
        frame.bounds = PointRect::from_size(0.0, 0.0, 800.0, 300.0).unwrap();
        let mut doc = Document::new(Arc::new(Desktop::new(vec![frame], None).unwrap())).unwrap();
        assert_eq!(doc.configure(99, 800.0, 300.0), Err(Status::Invalid));
        assert_eq!(doc.configure(42, f64::NAN, 300.0), Err(Status::Invalid));
        doc.configure(42, 800.0, 300.0).unwrap();
        doc.drag(1, 600.0, 250.0, false).unwrap();
        doc.drag(3, 76.0, 66.0, false).unwrap();
        let selection = doc.selection().unwrap();
        let layout = doc.plan().unwrap().layout;
        assert_eq!((layout.width, layout.height), (1048, 368));
        doc.drag(1, 600.0, 140.0, false).unwrap();
        doc.drag(2, 1200.0, 140.0, false).unwrap();
        assert_eq!(
            doc.selection().unwrap().right,
            (800.0 * UNITS_PER_POINT) as i32
        );
        assert!(doc.cancel_gesture());
        assert_eq!(doc.selection(), Some(selection));
        assert_eq!(doc.drag(2, f64::INFINITY, 1.0, false), Err(Status::Invalid));
    }

    #[test]
    fn one_pixel_selection_survives_mouse_up_on_a_one_x_display() {
        let frame = Frame::new(vec![0; 400], 10, 10, 40, 42).unwrap();
        let mut doc = Document::new(Arc::new(Desktop::new(vec![frame], None).unwrap())).unwrap();
        doc.configure(42, 10.0, 10.0).unwrap();
        doc.drag(1, 9.0, 9.0, false).unwrap();
        doc.drag(3, 10.0, 10.0, false).unwrap();
        let layout = doc.plan().unwrap().layout;
        assert_eq!((layout.width, layout.height), (1, 1));
    }
}
