use std::{borrow::Cow, sync::Arc};

use kiki_core::{
    annotation::{
        Editor, Object, ObjectHit, Shape, Style, Tool, hits_text_rotation, rotate_point,
        text_center, text_frame_hit_bounds,
    },
    config::{CaptureParameter, MAX_STROKE_WIDTH, MIN_STROKE_WIDTH},
    geometry::PixelRect,
    selection::{PixelPoint, Selection, contains},
};

use crate::annotations::{Annotations, project_rect, text_bounds};
use crate::desktop::{
    Desktop, Plan, RenderLayout, UNITS_PER_POINT, desktop_point, desktop_rect, logical_rect,
};
use crate::engine::Status;
use crate::platform::text::TextLayout;

pub(crate) const MAX_TEXT_UTF16: usize = 16_384;
const TEXT_STYLE_INDEX: usize = 3;
const SELECTION_HANDLE_RADIUS: i32 = (5.0 * UNITS_PER_POINT) as i32;

#[repr(C)]
pub(crate) struct PickSample {
    pub rgb: u32,
    pub present: u8,
    pub selection_handle: u8,
}

#[repr(C)]
pub(crate) struct CapturePreferences {
    pub rgb: u32,
    pub text_size: u16,
    pub mosaic_size: u16,
    pub sequence_size: u16,
    pub rectangle_width: u8,
    pub arrow_width: u8,
    pub pen_width: u8,
    pub tools: u8,
}

struct TextPress {
    start: PixelPoint,
    index: Option<usize>,
    moved: bool,
}

pub(crate) struct TextDraft {
    index: Option<usize>,
    layout: RenderLayout,
    anchor: PixelPoint,
    wrap_width: f32,
    size: f32,
    style: Style,
    pub x: f64,
    pub y: f64,
    pub height: f64,
}

impl TextDraft {
    pub fn editor_width(&self) -> f64 {
        f64::from(self.wrap_width) / self.layout.sx
    }
    pub fn editor_font(&self) -> f64 {
        f64::from(self.size) / self.layout.sy
    }
    pub fn color(&self) -> [u8; 3] {
        self.style.color
    }
}

pub(crate) struct Document {
    desktop: Arc<Desktop>,
    selection: Selection,
    editor: Editor,
    click_target: Option<(PixelPoint, PixelRect)>,
    pen_limit: bool,
    text_press: Option<TextPress>,
    text_draft: Option<TextDraft>,
    tools: u8,
    pub(crate) fixed: bool,
}

impl Document {
    pub(crate) fn new(desktop: Arc<Desktop>) -> Result<Self, Status> {
        let bounds = desktop_rect(desktop.bounds)?;
        Ok(Self {
            desktop,
            selection: Selection::new(bounds),
            editor: Editor::default(),
            click_target: None,
            pen_limit: false,
            text_press: None,
            text_draft: None,
            tools: 0b1111,
            fixed: false,
        })
    }

    pub(crate) fn fix_output(&mut self) -> Result<(), Status> {
        self.selection
            .fullscreen(desktop_rect(self.desktop.bounds)?);
        self.fixed = true;
        Ok(())
    }

    pub(crate) fn apply_preferences(
        &mut self,
        preferences: CapturePreferences,
    ) -> Result<(), Status> {
        if self.editing_in_progress()
            || self.selection.rect.is_some()
            || !self.editor.objects().is_empty()
        {
            return Err(Status::Busy);
        }
        let widths = [
            preferences.rectangle_width,
            preferences.arrow_width,
            preferences.pen_width,
        ];
        let (min_text, max_text) = CaptureParameter::TextSize.bounds();
        let (min_mosaic, max_mosaic) = CaptureParameter::MosaicSize.bounds();
        let (min_sequence, max_sequence) = CaptureParameter::SequenceSize.bounds();
        if preferences.tools > 0b111_1111
            || preferences.rgb > 0xFF_FF_FF
            || !widths
                .iter()
                .all(|width| (MIN_STROKE_WIDTH..=MAX_STROKE_WIDTH).contains(width))
            || !(min_text..=max_text).contains(&preferences.text_size)
            || !(min_mosaic..=max_mosaic).contains(&preferences.mosaic_size)
            || !(min_sequence..=max_sequence).contains(&preferences.sequence_size)
        {
            return Err(Status::Invalid);
        }
        let [_, r, g, b] = preferences.rgb.to_be_bytes();
        for style in &mut self.editor.styles {
            style.color = [r, g, b];
        }
        for (style, width) in self.editor.styles.iter_mut().zip(widths) {
            style.width = f32::from(width);
        }
        self.editor.text_size = preferences.text_size;
        self.editor.mosaic_size = preferences.mosaic_size;
        self.editor.sequence_size = preferences.sequence_size;
        self.tools = preferences.tools;
        self.editor.tool = Tool::Select;
        Ok(())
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
        if self.text_draft.is_some() {
            return Err(Status::Busy);
        }
        let point = desktop_point(x, y)?;
        match phase {
            1 => {
                self.click_target = None;
                self.pen_limit = false;
                self.editor.finish_parameter_adjustment();
                let radius = SELECTION_HANDLE_RADIUS;
                let resize_selection =
                    !self.fixed && self.selection.resize_at(point, radius).is_some();
                let inside_selection = self
                    .selection
                    .rect
                    .is_some_and(|rect| contains(rect, point));
                // A mosaic grip or a visible number can be dragged at the selection edge.
                if resize_selection
                    && !move_selection
                    && (self.editor.tool == Tool::Mosaic
                        || (self.editor.tool == Tool::Sequence && inside_selection))
                    && let Some(hit) = self.annotation_hit(point)?
                    && (self.editor.tool == Tool::Sequence
                        || matches!(hit, ObjectHit::Handle(_, _)))
                {
                    self.editor
                        .begin_at(point, Some(hit))
                        .map_err(|_| Status::Failed)?;
                    return Ok(());
                }
                if !move_selection
                    && (self.stroke_tool()
                        || matches!(self.editor.tool, Tool::Text | Tool::Mosaic | Tool::Sequence))
                    && !resize_selection
                    && inside_selection
                {
                    if self.editor.tool == Tool::Text {
                        match self.text_hit(point)? {
                            Some(hit @ (ObjectHit::Rotate(_) | ObjectHit::Move(_))) => {
                                self.editor
                                    .begin_at(point, Some(hit))
                                    .map_err(|_| Status::Failed)?;
                            }
                            hit => {
                                let index = match hit {
                                    Some(ObjectHit::Text(i)) => Some(i),
                                    _ => None,
                                };
                                self.text_press = Some(TextPress {
                                    start: point,
                                    index,
                                    moved: false,
                                });
                            }
                        }
                    } else {
                        let hit = self.annotation_hit(point)?;
                        self.editor
                            .begin_at(point, hit)
                            .map_err(|_| Status::Failed)?;
                    }
                } else {
                    self.editor.selected = None;
                    if self.fixed {
                        return Ok(());
                    }
                    if !move_selection {
                        self.click_target = self.target_at(x, y).map(|target| (point, target));
                    }
                    self.selection.begin(point, radius);
                }
            }
            2 if self.text_press.is_some() => {
                if let Some(press) = &mut self.text_press {
                    press.moved |= !text_click(press.start, point);
                }
            }
            2 if self.editor.active() => self.editor.update(point),
            2 if self.fixed => {}
            2 => {
                if self.click_target.is_some_and(|(start, _)| start != point) {
                    self.click_target = None;
                }
                self.selection.update(point);
            }
            3 if self.text_press.is_some() => {
                if let Some(press) = self.text_press.take()
                    && !press.moved
                    && text_click(press.start, point)
                {
                    self.begin_text(press)?;
                }
            }
            3 if self.editor.active() => self.editor.finish(point),
            3 if self.fixed => {}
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
        self.pen_limit |= self.editor.take_warning().is_some();
        Ok(())
    }

    fn text_hit(&self, point: PixelPoint) -> Result<Option<ObjectHit>, Status> {
        let Some(plan) = self.plan() else {
            return Ok(None);
        };
        let scale = UNITS_PER_POINT as f32;
        let geometry = |object: &Object| {
            if let Shape::Text {
                bounds,
                ref content,
                size,
                wrap_width,
                angle,
            } = object.shape
            {
                let measured = TextLayout::new(content, f64::from(size), f64::from(wrap_width))?;
                return Ok(Some((
                    text_bounds(text_center(bounds), &measured, plan.layout),
                    angle,
                )));
            }
            Ok::<_, Status>(None)
        };
        let objects = self.editor.objects();
        if let Some(index) = self.editor.selected
            && let Some(object) = objects.get(index)
            && let Some((bounds, angle)) = geometry(object)?
            && hits_text_rotation(
                point,
                kiki_core::annotation::text_rotation_handle(bounds, angle, scale),
                scale,
            )
        {
            return Ok(Some(ObjectHit::Rotate(index)));
        }
        for (index, object) in objects.iter().enumerate().rev() {
            let Some((bounds, angle)) = geometry(object)? else {
                continue;
            };
            let (x, y) = rotate_point(bounds, -angle, f64::from(point.x), f64::from(point.y));
            let local = PixelPoint {
                x: x.round() as i32,
                y: y.round() as i32,
            };
            if contains(bounds, local) {
                return Ok(Some(ObjectHit::Text(index)));
            }
            if contains(text_frame_hit_bounds(bounds, scale), local) {
                return Ok(Some(ObjectHit::Move(index)));
            }
        }
        Ok(None)
    }

    fn begin_text(&mut self, press: TextPress) -> Result<(), Status> {
        let selection = self.selection.rect.ok_or(Status::Invalid)?;
        let layout = self.plan().ok_or(Status::TooLarge)?.layout;
        let draft = if let Some(index) = press.index {
            let object = self.editor.objects().get(index).ok_or(Status::Stale)?;
            let Shape::Text {
                bounds,
                ref content,
                size,
                wrap_width,
                ..
            } = object.shape
            else {
                return Err(Status::Stale);
            };
            let measured = TextLayout::new(content, f64::from(size), f64::from(wrap_width))?;
            let initial = logical_rect(text_bounds(text_center(bounds), &measured, layout));
            TextDraft {
                index: Some(index),
                layout,
                anchor: press.start,
                wrap_width,
                size,
                style: object.style,
                x: initial.left,
                y: initial.top,
                height: initial.bottom - initial.top,
            }
        } else {
            let size = f32::from(self.editor.text_size);
            let available =
                (f64::from(selection.right) - f64::from(press.start.x)) / UNITS_PER_POINT;
            TextDraft {
                index: None,
                layout,
                anchor: press.start,
                wrap_width: (available * layout.sx).clamp(f64::from(size) * 2.0, 1024.0) as f32,
                size,
                style: self.editor.style(),
                x: f64::from(press.start.x) / UNITS_PER_POINT,
                y: f64::from(press.start.y) / UNITS_PER_POINT,
                height: f64::from(size) * 2.0 / layout.sy,
            }
        };
        self.editor.selected = press.index;
        self.text_draft = Some(draft);
        Ok(())
    }

    pub(crate) fn text_draft(&self) -> Option<(&TextDraft, &str)> {
        let draft = self.text_draft.as_ref()?;
        let content = match draft
            .index
            .and_then(|index| self.editor.objects().get(index))
        {
            Some(Object {
                shape: Shape::Text { content, .. },
                ..
            }) => content.as_str(),
            _ => "",
        };
        Some((draft, content))
    }

    pub(crate) fn commit_text(&mut self, input: &str) -> Result<(), Status> {
        let draft = self.text_draft.as_ref().ok_or(Status::Stale)?;
        let object = self.text_object(draft, input)?;
        self.editor
            .commit_text(draft.index, object)
            .map_err(|_| Status::Failed)?;
        self.text_draft = None;
        Ok(())
    }

    fn text_object(&self, draft: &TextDraft, input: &str) -> Result<Object, Status> {
        let content = if input.contains('\r') {
            Cow::Owned(input.replace("\r\n", "\n").replace('\r', "\n"))
        } else {
            Cow::Borrowed(input)
        };
        let length =
            content.encode_utf16().count() + content.bytes().filter(|b| *b == b'\n').count();
        if length > MAX_TEXT_UTF16 {
            return Err(Status::TooLarge);
        }
        let measured =
            TextLayout::new(&content, f64::from(draft.size), f64::from(draft.wrap_width))?;
        let (center, angle) = if let Some(index) = draft.index {
            let object = self.editor.objects().get(index).ok_or(Status::Stale)?;
            let Shape::Text { bounds, angle, .. } = object.shape else {
                return Err(Status::Stale);
            };
            (text_center(bounds), angle)
        } else {
            (
                (
                    f64::from(draft.anchor.x)
                        + measured.width / draft.layout.sx * UNITS_PER_POINT / 2.0,
                    f64::from(draft.anchor.y)
                        + measured.height / draft.layout.sy * UNITS_PER_POINT / 2.0,
                ),
                0.0,
            )
        };
        let bounds = text_bounds(center, &measured, draft.layout);
        Ok(Object {
            shape: Shape::Text {
                bounds,
                content: content.into_owned(),
                size: draft.size,
                wrap_width: draft.wrap_width,
                angle,
            },
            style: draft.style,
        })
    }

    // Consuming the document drops the editor, both history stacks and any
    // active gesture or draft before the long capture validates its area.
    pub(crate) fn into_long_selection(self) -> (Arc<Desktop>, Option<PixelRect>) {
        (self.desktop, self.selection.rect)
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
        let frame = self
            .desktop
            .frames
            .iter()
            .find(|frame| frame.bounds.contains(x, y))?;
        let rect = self.desktop.windows.as_ref()?.at(frame.bounds, x, y)?;
        desktop_rect(rect).ok()
    }

    pub(crate) fn plan(&self) -> Option<Plan> {
        self.desktop.plan(self.selection.rect?)
    }

    pub(crate) fn pick_sample(&self, x: f64, y: f64) -> Result<PickSample, Status> {
        if self.editor.tool != Tool::Picker || self.editing_in_progress() {
            return Err(Status::Pending);
        }
        let point = desktop_point(x, y)?;
        let selection = self.selection.rect.ok_or(Status::Pending)?;
        if !logical_rect(selection).contains(x, y) {
            return Err(Status::Pending);
        }
        let color = self.desktop.color_at(x, y);
        Ok(PickSample {
            rgb: color.unwrap_or_default(),
            present: u8::from(color.is_some()),
            selection_handle: u8::from(
                !self.fixed
                    && self
                        .selection
                        .handle_at(point, SELECTION_HANDLE_RADIUS)
                        .is_some(),
            ),
        })
    }

    fn annotation_hit(&self, point: PixelPoint) -> Result<Option<ObjectHit>, Status> {
        let Some(layout) = self.plan().map(|plan| plan.layout) else {
            return Ok(None);
        };
        let point = layout.pixel(point);
        let tolerance = 5.0 * layout.sx.max(layout.sy);
        let distance = |endpoint: PixelPoint| {
            ((f64::from(point.x) - f64::from(endpoint.x)) / layout.sx)
                .hypot((f64::from(point.y) - f64::from(endpoint.y)) / layout.sy)
        };
        let nearest_handle = |index, handles: &[PixelPoint]| {
            handles
                .iter()
                .copied()
                .map(distance)
                .enumerate()
                .filter(|(_, distance)| *distance <= 5.0)
                .min_by(|a, b| a.1.total_cmp(&b.1))
                .map(|(handle, _)| ObjectHit::Handle(index, handle))
        };
        let handle_at = |index, shape: &Shape| match shape {
            Shape::Arrow(a, b) => nearest_handle(index, &[layout.pixel(*a), layout.pixel(*b)]),
            Shape::Rectangle(rect) | Shape::Mosaic { bounds: rect, .. } => {
                nearest_handle(index, &Selection::handles(project_rect(*rect, layout)))
            }
            _ => None,
        };
        let objects = self.editor.objects();
        if let Some(index) = self.editor.selected
            && let Some(object) = objects
                .get(index)
                .filter(|o| o.matches_tool(self.editor.tool))
            && let Some(hit) = handle_at(index, &object.shape)
        {
            return Ok(Some(hit));
        }
        for (index, object) in objects.iter().enumerate().rev() {
            if !object.matches_tool(self.editor.tool) {
                continue;
            }
            let shape = match &object.shape {
                Shape::Arrow(a, b) => Shape::Arrow(layout.pixel(*a), layout.pixel(*b)),
                Shape::Rectangle(rect) => Shape::Rectangle(project_rect(*rect, layout)),
                Shape::Mosaic { bounds, size } => Shape::Mosaic {
                    bounds: project_rect(*bounds, layout),
                    size: *size,
                },
                Shape::Sequence { center, diameter } => Shape::Sequence {
                    center: layout.pixel(*center),
                    diameter: *diameter,
                },
                Shape::Pen(points) => {
                    let mut pixels = Vec::new();
                    pixels
                        .try_reserve_exact(points.len())
                        .map_err(|_| Status::TooLarge)?;
                    pixels.extend(points.iter().map(|p| layout.pixel(*p)));
                    Shape::Pen(pixels)
                }
                _ => continue,
            };
            let projected = Object {
                shape,
                style: object.style,
            };
            if projected.hit(point, tolerance) {
                let handle = if self.editor.tool == Tool::Arrow {
                    handle_at(index, &object.shape)
                } else {
                    None
                };
                return Ok(Some(handle.unwrap_or(ObjectHit::Move(index))));
            }
        }
        Ok(None)
    }

    pub(crate) fn cancel_gesture(&mut self) -> bool {
        self.click_target = None;
        self.pen_limit = false;
        self.text_draft.take().is_some()
            || self.text_press.take().is_some()
            || self.editor.cancel()
            || self.selection.cancel_drag()
    }

    pub(crate) fn command(&mut self, action: u32, display_id: u32) -> Result<(), Status> {
        if self.editing_in_progress() {
            return Err(Status::Busy);
        }
        self.editor.finish_parameter_adjustment();
        match action {
            1 => self.toggle_tool(Tool::Arrow, 2)?,
            2 => self.editor.undo(),
            3 => self.editor.redo(),
            4 => self.editor.delete(),
            5 => self
                .selection
                .fullscreen(desktop_rect(self.desktop.display(display_id)?.bounds)?),
            6 => self.toggle_tool(Tool::Rectangle, 1)?,
            7 => self.toggle_tool(Tool::Pen, 4)?,
            8 => self.toggle_tool(Tool::Text, 8)?,
            9 => self.toggle_tool(Tool::Mosaic, 16)?,
            10 => self.toggle_tool(Tool::Sequence, 32)?,
            11 => self.toggle_tool(Tool::Picker, 64)?,
            _ => return Err(Status::Invalid),
        }
        Ok(())
    }

    fn drag_in_progress(&self) -> bool {
        self.editor.active() || self.selection.active() || self.text_press.is_some()
    }

    fn editing_in_progress(&self) -> bool {
        self.drag_in_progress() || self.text_draft.is_some()
    }

    fn toggle_tool(&mut self, tool: Tool, mask: u8) -> Result<(), Status> {
        if self.tools & mask == 0 {
            return Err(Status::Invalid);
        }
        self.editor.tool = if self.editor.tool == tool {
            Tool::Select
        } else {
            tool
        };
        self.editor.selected = None;
        Ok(())
    }

    fn stroke_tool(&self) -> bool {
        matches!(self.editor.tool, Tool::Arrow | Tool::Rectangle | Tool::Pen)
    }

    fn selected_text(&self) -> Option<(usize, &Object)> {
        let index = self.editor.selected?;
        let object = self.editor.objects().get(index)?;
        matches!(object.shape, Shape::Text { .. }).then_some((index, object))
    }

    pub(crate) fn annotation_style(&self) -> Style {
        if self.editor.tool == Tool::Text {
            if let Some(draft) = &self.text_draft {
                return draft.style;
            }
            if let Some((_, object)) = self.selected_text() {
                return object.style;
            }
        }
        self.editor.style()
    }

    pub(crate) fn current_text_size(&self) -> u16 {
        if let Some(draft) = &self.text_draft {
            return draft.size as u16;
        }
        if let Some((_, object)) = self.selected_text()
            && let Shape::Text { size, .. } = object.shape
        {
            return size as u16;
        }
        self.editor.text_size
    }

    pub(crate) fn set_text_size(&mut self, size: u16) -> Result<(), Status> {
        let (min, max) = CaptureParameter::TextSize.bounds();
        if self.editor.tool != Tool::Text || !(min..=max).contains(&size) {
            return Err(Status::Invalid);
        }
        if self.drag_in_progress() {
            return Err(Status::Busy);
        }
        let font_size = f32::from(size);
        if let Some(draft) = self.text_draft.as_mut() {
            draft.size = font_size;
        } else if let Some((index, object)) = self.selected_text()
            && let Shape::Text {
                bounds,
                ref content,
                size: previous,
                wrap_width,
                ..
            } = object.shape
            && previous != font_size
        {
            let layout = self.plan().ok_or(Status::TooLarge)?.layout;
            let measured = TextLayout::new(content, f64::from(font_size), f64::from(wrap_width))?;
            let anchor = self.editor.text_resize_anchor(index, bounds);
            let bounds = text_bounds(text_center(anchor), &measured, layout);
            self.editor.resize_text(index, bounds, font_size);
        }
        self.editor.text_size = size;
        Ok(())
    }

    pub(crate) fn stroke_width(&mut self, width: u8) -> Result<(), Status> {
        if width == 0 {
            self.editor.finish_parameter_adjustment();
        } else if !self.stroke_tool()
            || self.selection.active()
            || !(MIN_STROKE_WIDTH..=MAX_STROKE_WIDTH).contains(&width)
        {
            return Err(Status::Invalid);
        } else {
            self.editor.set_stroke_width(width);
        }
        Ok(())
    }

    pub(crate) fn current_mosaic_size(&self) -> u16 {
        self.editor.current_mosaic_size()
    }

    pub(crate) fn set_mosaic_size(&mut self, size: u16) -> Result<(), Status> {
        let (min, max) = CaptureParameter::MosaicSize.bounds();
        if self.editor.tool != Tool::Mosaic || !(min..=max).contains(&size) {
            return Err(Status::Invalid);
        }
        if self.drag_in_progress() {
            return Err(Status::Busy);
        }
        self.editor.set_mosaic_size(size);
        Ok(())
    }

    pub(crate) fn current_sequence_size(&self) -> u16 {
        self.editor.current_sequence_size()
    }

    pub(crate) fn set_sequence_size(&mut self, size: u16) -> Result<(), Status> {
        let (min, max) = CaptureParameter::SequenceSize.bounds();
        if self.editor.tool != Tool::Sequence || !(min..=max).contains(&size) {
            return Err(Status::Invalid);
        }
        if self.drag_in_progress() {
            return Err(Status::Busy);
        }
        self.editor.set_sequence_size(size);
        Ok(())
    }

    pub(crate) fn annotation_color(&mut self, color: [u8; 3]) -> Result<(), Status> {
        if self.drag_in_progress() {
            return Err(Status::Busy);
        }
        if self.editor.tool == Tool::Text {
            if let Some(draft) = self.text_draft.as_mut() {
                draft.style.color = color;
            } else if let Some((index, object)) = self.selected_text()
                && object.style.color != color
            {
                let mut object = object.clone();
                object.style.color = color;
                self.editor
                    .commit_text(Some(index), object)
                    .map_err(|_| Status::Failed)?;
            }
            self.editor.styles[TEXT_STYLE_INDEX].color = color;
        } else if self.stroke_tool() {
            self.editor.set_stroke_color(color);
        } else {
            return Err(Status::Invalid);
        }
        Ok(())
    }

    pub(crate) fn edit_flags(&self) -> u32 {
        u32::from(self.editor.tool == Tool::Arrow)
            | (u32::from(self.editor.can_undo()) << 1)
            | (u32::from(self.drag_in_progress()) << 2)
            | (u32::from(self.editor.tool == Tool::Rectangle) << 3)
            | (u32::from(self.editor.tool == Tool::Pen) << 4)
            | (u32::from(self.pen_limit) << 5)
            | (u32::from(self.editor.active()) << 6)
            | (u32::from(self.editor.tool == Tool::Text) << 7)
            | (u32::from(self.text_draft.is_some()) << 8)
            | (u32::from(self.editor.tool == Tool::Mosaic) << 9)
            | (u32::from(self.editor.tool == Tool::Sequence) << 10)
            | (u32::from(self.editor.tool == Tool::Picker) << 11)
    }

    pub(crate) fn annotations(&self, layout: RenderLayout) -> Result<Annotations, Status> {
        self.render_annotations(layout, None)
    }

    pub(crate) fn mosaics(&self, layout: RenderLayout) -> Result<Vec<(PixelRect, u16)>, Status> {
        let mut mosaics = Vec::new();
        for (bounds, size) in self.editor.mosaics() {
            let projected = project_rect(bounds, layout);
            if projected.size().is_some() {
                mosaics.try_reserve(1).map_err(|_| Status::TooLarge)?;
                mosaics.push((projected, size));
            }
        }
        Ok(mosaics)
    }

    pub(crate) fn export(&self, text: Option<&str>) -> Result<(Plan, Annotations), Status> {
        if self.drag_in_progress() || (text.is_none() && self.text_draft.is_some()) {
            return Err(Status::Busy);
        }
        let plan = self.plan().ok_or(Status::Invalid)?;
        let live = match text {
            Some(content) => {
                let draft = self.text_draft.as_ref().ok_or(Status::Stale)?;
                Some(self.text_object(draft, content)?)
            }
            None => None,
        };
        let live = live.as_ref().filter(
            |object| matches!(&object.shape, Shape::Text { content, .. } if !content.is_empty()),
        );
        let mut annotations = self.render_annotations(plan.layout, live)?;
        annotations.mosaics = self.mosaics(plan.layout)?;
        Ok((plan, annotations))
    }

    fn render_annotations(
        &self,
        layout: RenderLayout,
        live_text: Option<&Object>,
    ) -> Result<Annotations, Status> {
        let mut annotations = Annotations::default();
        if layout.width != 0 {
            let draft_index = self.text_draft.as_ref().and_then(|draft| draft.index);
            for (index, object) in self.editor.objects().iter().enumerate() {
                if draft_index == Some(index) {
                    if let Some(live_text) = live_text {
                        annotations.push(live_text, layout, false)?;
                    }
                    continue;
                }
                let selected =
                    self.editor.selected == Some(index) && object.matches_tool(self.editor.tool);
                annotations.push(object, layout, selected)?;
            }
            if draft_index.is_none()
                && let Some(live_text) = live_text
            {
                annotations.push(live_text, layout, false)?;
            }
        }
        Ok(annotations)
    }
}

fn text_click(start: PixelPoint, end: PixelPoint) -> bool {
    let tolerance = (4.0 * UNITS_PER_POINT) as u32;
    start.x.abs_diff(end.x) <= tolerance && start.y.abs_diff(end.y) <= tolerance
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
