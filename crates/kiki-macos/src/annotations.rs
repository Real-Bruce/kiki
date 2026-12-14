use kiki_core::{
    annotation::{Object, Shape, arrow_head},
    geometry::PixelRect,
    selection::{PixelPoint, Selection},
};

use crate::{desktop::RenderLayout, engine::Status};

#[repr(C)]
#[derive(Clone, Copy)]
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

#[repr(u32)]
#[derive(Clone, Copy)]
pub(crate) enum Kind {
    Arrow = 1,
    Rectangle = 2,
    Pen = 3,
}

#[repr(C)]
pub(crate) struct Annotation {
    pub first: usize,
    pub count: usize,
    pub width: f64,
    pub rgb: u32,
    pub kind: Kind,
    pub selected: u32,
}

#[derive(Default)]
pub(crate) struct Annotations {
    pub items: Vec<Annotation>,
    pub vertices: Vec<Vertex>,
}

impl Annotations {
    pub(crate) fn push(
        &mut self,
        object: &Object,
        layout: RenderLayout,
        selected: bool,
    ) -> Result<(), Status> {
        let first = self.vertices.len();
        let kind = match &object.shape {
            Shape::Arrow(a, b) => {
                let (a, b) = (layout.pixel(*a), layout.pixel(*b));
                if a == b {
                    return Ok(());
                }
                let [left, right] = arrow_head(a, b, object.style.width).map(Vertex::from);
                let tip = Vertex::from(b);
                let stem = Vertex {
                    x: (tip.x * 2.0 + left.x + right.x) / 4.0,
                    y: (tip.y * 2.0 + left.y + right.y) / 4.0,
                };
                self.reserve(5)?;
                self.vertices.extend([a.into(), tip, stem, left, right]);
                Kind::Arrow
            }
            Shape::Rectangle(bounds) => {
                let bounds = project_rect(*bounds, layout);
                if bounds.size().is_none() {
                    return Ok(());
                }
                self.reserve(8)?;
                self.vertices
                    .extend(Selection::handles(bounds).map(Vertex::from));
                Kind::Rectangle
            }
            Shape::Pen(points) => {
                if points.is_empty() {
                    return Ok(());
                }
                self.reserve(points.len())?;
                let mut previous = None;
                for point in points.iter().map(|p| layout.pixel(*p)) {
                    if previous != Some(point) {
                        self.vertices.push(point.into());
                        previous = Some(point);
                    }
                }
                Kind::Pen
            }
            _ => return Ok(()),
        };
        self.items.push(Annotation {
            first,
            count: self.vertices.len() - first,
            width: f64::from(object.style.width),
            rgb: rgb(object.style.color),
            kind,
            selected: u32::from(selected),
        });
        Ok(())
    }

    fn reserve(&mut self, count: usize) -> Result<(), Status> {
        self.items.try_reserve(1).map_err(|_| Status::TooLarge)?;
        self.vertices
            .try_reserve(count)
            .map_err(|_| Status::TooLarge)
    }
}

pub(crate) fn rgb([r, g, b]: [u8; 3]) -> u32 {
    u32::from_be_bytes([0, r, g, b])
}

pub(crate) fn project_rect(rect: PixelRect, layout: RenderLayout) -> PixelRect {
    let start = layout.pixel(PixelPoint {
        x: rect.left,
        y: rect.top,
    });
    let end = layout.pixel(PixelPoint {
        x: rect.right,
        y: rect.bottom,
    });
    PixelRect {
        left: start.x,
        top: start.y,
        right: end.x,
        bottom: end.y,
    }
}
