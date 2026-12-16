use kiki_core::{
    annotation::{
        Object, Shape, arrow_head, rotate_point, text_center, text_frame, text_rotation_handle,
    },
    geometry::PixelRect,
    selection::{PixelPoint, Selection},
};

use objc2_core_foundation::{CGPoint, CGRect, CGSize};
use objc2_core_graphics::CGContext;

use crate::{
    desktop::{RenderLayout, UNITS_PER_POINT},
    engine::Status,
    platform::text::{TextLayout, draw_centered_number},
};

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
    Text = 4,
    Mosaic = 5,
    Sequence = 6,
}

#[repr(C)]
pub(crate) struct Annotation {
    pub first: usize,
    pub count: usize,
    pub width: f64,
    pub rgb: u32,
    pub kind: Kind,
    pub selected: u32,
    pub number: u32,
    pub text_index: usize,
}

#[derive(Default)]
pub(crate) struct Annotations {
    pub items: Vec<Annotation>,
    pub vertices: Vec<Vertex>,
    pub texts: Vec<TextDrawing>,
    pub mosaics: Vec<(PixelRect, u16)>,
    pub sequence_count: u32,
}

pub(crate) struct TextDrawing {
    content: String,
    size: f64,
    wrap_width: f64,
    center: Vertex,
    angle: f64,
    sx: f64,
    sy: f64,
    color: [u8; 3],
}

impl TextDrawing {
    pub(crate) fn draw(&self, context: &CGContext) -> Result<(), Status> {
        let text = TextLayout::new(&self.content, self.size, self.wrap_width)?;
        let context_ref = Some(context);
        CGContext::save_g_state(context_ref);
        CGContext::translate_ctm(context_ref, self.center.x, self.center.y);
        // Rotate in desktop points before converting the glyph dimensions back to pixels.
        CGContext::scale_ctm(context_ref, self.sx, self.sy);
        CGContext::rotate_ctm(context_ref, self.angle);
        CGContext::scale_ctm(context_ref, self.sx.recip(), self.sy.recip());
        CGContext::translate_ctm(context_ref, -text.width / 2.0, text.height / 2.0);
        CGContext::scale_ctm(context_ref, 1.0, -1.0);
        let [r, g, b] = self.color.map(|v| f64::from(v) / 255.0);
        CGContext::set_rgb_fill_color(context_ref, r, g, b, 1.0);
        let result = text.draw(context);
        CGContext::restore_g_state(context_ref);
        result
    }
}

pub(crate) fn text_bounds(
    center: (f64, f64),
    text: &TextLayout,
    layout: RenderLayout,
) -> PixelRect {
    let (x, y) = center;
    let (rx, ry) = (
        text.width / layout.sx * UNITS_PER_POINT / 2.0,
        text.height / layout.sy * UNITS_PER_POINT / 2.0,
    );
    PixelRect {
        left: (x - rx).round() as i32,
        top: (y - ry).round() as i32,
        right: (x + rx).round() as i32,
        bottom: (y + ry).round() as i32,
    }
}

fn text_vertex(x: f64, y: f64, layout: RenderLayout) -> Vertex {
    Vertex {
        x: (x / UNITS_PER_POINT - layout.x) * layout.sx,
        y: (y / UNITS_PER_POINT - layout.y) * layout.sy,
    }
}

impl Annotations {
    pub(crate) fn push(
        &mut self,
        object: &Object,
        layout: RenderLayout,
        selected: bool,
    ) -> Result<(), Status> {
        let first = self.vertices.len();
        let text_index = self.texts.len();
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
            Shape::Rectangle(bounds) | Shape::Mosaic { bounds, .. } => {
                let bounds = project_rect(*bounds, layout);
                if bounds.size().is_none() {
                    return Ok(());
                }
                self.reserve(8)?;
                self.vertices
                    .extend(Selection::handles(bounds).map(Vertex::from));
                if matches!(object.shape, Shape::Mosaic { .. }) {
                    Kind::Mosaic
                } else {
                    Kind::Rectangle
                }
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
            Shape::Sequence { center, .. } => {
                self.reserve(1)?;
                self.vertices.push(layout.pixel(*center).into());
                self.sequence_count += 1;
                Kind::Sequence
            }
            Shape::Text {
                bounds,
                content,
                size,
                wrap_width,
                angle,
            } => {
                if selected {
                    let measured =
                        TextLayout::new(content, f64::from(*size), f64::from(*wrap_width))?;
                    let bounds = text_bounds(text_center(*bounds), &measured, layout);
                    let frame = text_frame(bounds, UNITS_PER_POINT as f32);
                    self.reserve(6)?;
                    let rotate = |x, y| {
                        let (x, y) = rotate_point(bounds, *angle, x, y);
                        text_vertex(x, y, layout)
                    };
                    let handles = Selection::handles(frame);
                    self.vertices.extend(
                        [0, 2, 4, 6, 1]
                            .map(|i| rotate(f64::from(handles[i].x), f64::from(handles[i].y))),
                    );
                    let handle = text_rotation_handle(bounds, *angle, UNITS_PER_POINT as f32);
                    self.vertices.push(text_vertex(
                        f64::from(handle.x),
                        f64::from(handle.y),
                        layout,
                    ));
                } else {
                    self.reserve(0)?;
                }
                let (x, y) = text_center(*bounds);
                self.texts.try_reserve(1).map_err(|_| Status::TooLarge)?;
                self.texts.push(TextDrawing {
                    content: content.clone(),
                    size: f64::from(*size),
                    wrap_width: f64::from(*wrap_width),
                    center: text_vertex(x, y, layout),
                    angle: *angle,
                    sx: layout.sx,
                    sy: layout.sy,
                    color: object.style.color,
                });
                Kind::Text
            }
        };
        self.items.push(Annotation {
            first,
            count: self.vertices.len() - first,
            width: match object.shape {
                Shape::Mosaic { size, .. } => f64::from(size),
                Shape::Sequence { diameter, .. } => f64::from(diameter),
                _ => f64::from(object.style.width),
            },
            rgb: if matches!(kind, Kind::Sequence) {
                0xFF_3B_40
            } else {
                rgb(object.style.color)
            },
            kind,
            selected: u32::from(selected),
            number: if matches!(kind, Kind::Sequence) {
                self.sequence_count
            } else {
                0
            },
            text_index,
        });
        Ok(())
    }

    pub(crate) fn draw_sequence(&self, index: usize, context: &CGContext) -> Result<(), Status> {
        let item = self
            .items
            .get(index)
            .filter(|item| matches!(item.kind, Kind::Sequence))
            .ok_or(Status::Invalid)?;
        let center = self.vertices.get(item.first).ok_or(Status::Invalid)?;
        let diameter = item.width;
        let stroke = (diameter * 0.05).max(1.0);
        let radius = (diameter - stroke) / 2.0;
        let ctx = Some(context);
        let [_, r, g, b] = item.rgb.to_be_bytes();
        let [r, g, b] = [r, g, b].map(|value| f64::from(value) / 255.0);
        CGContext::save_g_state(ctx);
        CGContext::translate_ctm(ctx, center.x, center.y);
        CGContext::set_rgb_stroke_color(ctx, r, g, b, 1.0);
        CGContext::set_rgb_fill_color(ctx, r, g, b, 1.0);
        CGContext::set_line_width(ctx, stroke);
        CGContext::stroke_ellipse_in_rect(
            ctx,
            CGRect::new(
                CGPoint::new(-radius, -radius),
                CGSize::new(radius * 2.0, radius * 2.0),
            ),
        );
        CGContext::scale_ctm(ctx, 1.0, -1.0);
        let result = draw_centered_number(context, item.number, diameter);
        CGContext::restore_g_state(ctx);
        result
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
