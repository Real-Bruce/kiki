//! Native frozen-desktop selection window. Annotation/output controls are staged for P4/P5.
pub(super) mod color_picker;
pub(super) mod long_capture;
pub(super) mod render;
mod rounded_frame;
pub(super) mod text_input;
pub(super) mod toolbar;
use crate::core::{
    annotation::{Editor, ObjectHit, Shape, Tool, text_center},
    config::CaptureParameter,
    display::DisplayInfo,
    geometry::PixelRect,
    selection::{PixelPoint, Selection, contains},
};
use crate::platform::windows::{
    capture::CaptureResult,
    editor::color_picker::{
        Format as PickerFormat, Notice as PickerNotice, Readout as PickerReadout,
    },
    editor::long_capture::{Capture as LongCapture, Document as LongDocument},
    editor::render::{Canvas, PaintInput, system_dark},
    editor::text_input::{TextHit, TextInput, TextStart},
    editor::toolbar::{
        self as capture_toolbar, Layout, MORE, tool_button, tool_visible, toolbar_tool,
    },
    ui::parameter_control::{self, Wheel},
};
use std::{cell::Cell, rc::Rc};
use windows::{
    Win32::{
        Foundation::*,
        Graphics::Gdi::*,
        System::LibraryLoader::GetModuleHandleW,
        UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
    },
    core::{Error, Result, w},
};

const OUTPUT_TIMER: usize = 5;
const PARAMETER_TIMER: usize = 6;
const PICKER_NOTICE_TIMER: usize = 7;
const PARAMETER_EDIT: u16 = 900;

pub struct Preview(Rc<Cell<Option<HWND>>>);
impl Preview {
    pub fn is_open(&self) -> bool {
        self.0.get().is_some()
    }
    pub fn hwnd(&self) -> Option<HWND> {
        self.0.get()
    }
    pub fn open_mode(capture: CaptureResult, screen: bool) -> Result<Self> {
        Self::open_impl(capture, true, screen)
    }
    #[cfg(test)]
    fn open_inner(capture: CaptureResult, visible: bool) -> Result<Self> {
        Self::open_impl(capture, visible, false)
    }
    fn open_impl(capture: CaptureResult, visible: bool, screen: bool) -> Result<Self> {
        let bounds = capture.image.bounds();
        let (width, height) = bounds
            .size()
            .ok_or_else(|| Error::new(E_FAIL, "无效截图范围"))?;
        let width = i32::try_from(width).map_err(|_| Error::new(E_FAIL, "截图画布过宽"))?;
        let height = i32::try_from(height).map_err(|_| Error::new(E_FAIL, "截图画布过高"))?;
        // SAFETY: UI thread creates and owns this popup. The window takes the Box only after initialization succeeds.
        unsafe {
            #[cfg(feature = "diagnostics")]
            let accessible = std::env::args_os().any(|a| a == "--accessible-capture");
            #[cfg(not(feature = "diagnostics"))]
            let accessible = false;
            let hwnd = CreateWindowExW(
                if accessible {
                    WS_EX_TOPMOST
                } else {
                    WS_EX_TOPMOST | WS_EX_TOOLWINDOW
                },
                w!("kiki.Preview"),
                w!("kiki 截图"),
                WS_POPUP | WS_CLIPCHILDREN,
                bounds.left,
                bounds.top,
                width,
                height,
                None,
                None,
                Some(GetModuleHandleW(None)?.into()),
                None,
            )?;
            let lifetime = Rc::new(Cell::new(Some(hwnd)));
            let owner = Self(lifetime.clone());
            // Non-text surfaces handle command keys; text composition belongs exclusively to the native EDIT.
            let _ = windows::Win32::UI::Input::Ime::ImmAssociateContextEx(
                hwnd,
                windows::Win32::UI::Input::Ime::HIMC::default(),
                0,
            );
            let canvas = Canvas::new(hwnd, capture.image)?;
            let mut selection = Selection::new(bounds);
            if screen {
                let pointer = position();
                selection.rect = capture
                    .screens
                    .iter()
                    .find(|s| pointer.is_some_and(|p| contains(s.bounds, p)))
                    .or(capture.screens.first())
                    .and_then(|s| bounds.intersection(s.bounds));
            }
            let cfg = crate::platform::windows::settings::preferences::current();
            let mut editor = Editor::default();
            for style in &mut editor.styles {
                style.color = cfg.color;
            }
            for (style, width) in editor.styles.iter_mut().zip(cfg.stroke_widths) {
                style.width = f32::from(width);
            }
            editor.text_size = cfg.text_size;
            editor.mosaic_size = cfg.mosaic_size;
            editor.sequence_size = cfg.sequence_size;
            let state = State {
                lifetime,
                canvas,
                selection,
                editor,
                capture_tools: cfg.capture_tools,
                corner_radius: cfg.corner_radius,
                long_capture: None,
                long_document: None,
                start_long: false,
                long_reselect: None,
                long_reference_output: None,
                parameter_down: false,
                parameter_slider: false,
                parameter_edit: None,
                wheel: Wheel::default(),
                parameter_error: None,
                parameter_modified: false,
                text_input: None,
                draft_anchor: None,
                output: None,
                busy: false,
                pending_output: None,
                picker_format: PickerFormat::default(),
                picker_down: None,
                picker_notice: None,
                screens: capture.screens,
                windows: capture
                    .windows
                    .into_iter()
                    .filter_map(|r| bounds.intersection(r))
                    .collect(),
                pointer: position().unwrap_or(PixelPoint {
                    x: bounds.left,
                    y: bounds.top,
                }),
                hover: None,
                pressed_window: None,
                down_button: None,
                pending_more: false,
                focus: usize::MAX,
                keyboard_focus: false,
            };
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, Box::into_raw(Box::new(state)) as isize);
            if visible {
                let _ = ShowWindow(hwnd, SW_SHOW);
            }
            SetWindowPos(
                hwnd,
                Some(HWND_TOPMOST),
                bounds.left,
                bounds.top,
                width,
                height,
                if visible {
                    SWP_SHOWWINDOW
                } else {
                    SWP_NOACTIVATE
                },
            )?;
            if visible {
                let _ = SetForegroundWindow(hwnd);
                let _ = SetFocus(Some(hwnd));
            }
            Ok(owner)
        }
    }
}
impl Drop for Preview {
    fn drop(&mut self) {
        // SAFETY: NCDESTROY clears the UI-thread lifetime cell before the HWND may be reused.
        unsafe {
            if let Some(hwnd) = self.0.get() {
                let _ = DestroyWindow(hwnd);
            }
        }
    }
}
struct State {
    lifetime: Rc<Cell<Option<HWND>>>,
    canvas: Canvas,
    selection: Selection,
    editor: Editor,
    capture_tools: [bool; Tool::TOOLBAR.len()],
    corner_radius: u16,
    long_capture: Option<LongCapture>,
    long_document: Option<LongDocument>,
    start_long: bool,
    long_reselect: Option<&'static str>,
    long_reference_output: Option<PixelRect>,
    parameter_down: bool,
    parameter_slider: bool,
    parameter_edit: Option<ParameterEdit>,
    wheel: Wheel,
    parameter_error: Option<&'static str>,
    parameter_modified: bool,
    text_input: Option<TextInput>,
    draft_anchor: Option<(PixelPoint, PixelPoint)>,
    output: Option<crate::platform::windows::output::Job>,
    busy: bool,
    pending_output: Option<usize>,
    picker_format: PickerFormat,
    picker_down: Option<PixelPoint>,
    picker_notice: Option<PickerNotice>,
    screens: Vec<DisplayInfo>,
    windows: Vec<PixelRect>,
    pointer: PixelPoint,
    hover: Option<PixelRect>,
    pressed_window: Option<PixelRect>,
    down_button: Option<usize>,
    pending_more: bool,
    focus: usize,
    keyboard_focus: bool,
}
struct ParameterEdit {
    hwnd: HWND,
    font: HFONT,
}
impl Drop for ParameterEdit {
    fn drop(&mut self) {
        // SAFETY: the edit is destroyed before deleting its UI-thread font.
        unsafe {
            let _ = DestroyWindow(self.hwnd);
            let _ = DeleteObject(self.font.into());
        }
    }
}
enum CanvasHit {
    ResizeSelection(usize),
    MoveSelection,
    Object(ObjectHit),
    PickColor,
    Blank,
}

impl State {
    fn activate(&mut self, index: usize) -> bool {
        if index == MORE {
            self.pending_more = self.layout().is_some_and(|l| l.overflow().next().is_some());
            return false;
        }
        if !tool_visible(self.capture_tools, index)
            || !capture_toolbar::enabled(&self.editor, index)
        {
            return false;
        }
        if index == capture_toolbar::LONG_CAPTURE {
            self.start_long = self.long_document.is_none();
            return false;
        }
        if let Some(mut tool) = toolbar_tool(index) {
            self.editor.finish_parameter_adjustment();
            self.wheel = Wheel::default();
            self.editor.cancel();
            if tool == self.editor.tool {
                tool = Tool::Select;
            }
            if tool != Tool::Select {
                let matching = self
                    .editor
                    .selected
                    .and_then(|i| self.editor.objects().get(i))
                    .is_some_and(|o| o.matches_tool(tool));
                if !matching {
                    self.editor.selected = None;
                }
            }
            self.editor.tool = tool;
            self.picker_format = PickerFormat::default();
            self.picker_notice = None;
            if tool == Tool::Text
                && let Some(object) = self
                    .editor
                    .selected
                    .and_then(|i| self.editor.objects().get(i))
            {
                let mut style = object.style;
                style.width /= self.scale();
                self.editor.styles[3] = style;
            }
            return false;
        }
        match index {
            11..=18 => {
                if let Err(message) = self.apply_color(index - 11) {
                    self.editor.warn(message);
                }
            }
            7..=9 => {
                self.pending_output = Some(index);
            }
            capture_toolbar::UNDO => self.editor.undo(),
            10 => return true,
            _ => {}
        }
        false
    }
    fn apply_color(&mut self, parameter: usize) -> std::result::Result<(), &'static str> {
        let mut style = self.editor.style();
        style.color = crate::platform::windows::editor::render::ANNOTATION_COLORS[parameter];
        if self.editor.tool == Tool::Text {
            restyle_text(self, style)
        } else {
            self.editor.set_stroke_color(style.color);
            Ok(())
        }
    }
    fn parameter_at(&self, p: PixelPoint) -> Option<usize> {
        self.canvas.parameter_at(&self.layout()?, p)
    }
    fn layout(&self) -> Option<Layout> {
        if let Some(document) = &self.long_document {
            let screen = self.screens.first()?;
            let bounds = PixelRect {
                right: document.panel.bounds.left,
                ..screen.bounds
            };
            let mut tools = self.capture_tools;
            if let Some(index) = Tool::LongCapture.index() {
                tools[index] = false;
            }
            return Some(Layout::new(
                document.view.canvas,
                bounds,
                screen.scale_percent as f32 / 100.,
                self.editor.tool,
                tools,
            ));
        }
        if self.long_reselect.is_some() {
            return None;
        }
        let rect = self.selection.rect.filter(|_| !self.selection.active())?;
        Some(
            self.canvas
                .layout(rect, &self.screens, self.editor.tool, self.capture_tools),
        )
    }
    fn can_focus(&self, layout: &Layout, id: usize) -> bool {
        if (11..=20).contains(&id) {
            layout.parameters.is_some() && capture_toolbar::enabled(&self.editor, id)
        } else {
            capture_toolbar::enabled(&self.editor, id) && layout.buttons().any(|b| b.id == id)
        }
    }
    fn advance_focus(&mut self, backwards: bool) {
        let Some(layout) = self.layout() else {
            return;
        };
        let stops: Vec<_> = layout
            .buttons()
            .map(|b| b.id)
            .chain(11..=20)
            .filter(|&id| self.can_focus(&layout, id))
            .collect();
        if stops.is_empty() {
            return;
        }
        let current = stops.iter().position(|&id| id == self.focus);
        let next = match (current, backwards) {
            (Some(i), false) => (i + 1) % stops.len(),
            (Some(i), true) => (i + stops.len() - 1) % stops.len(),
            (None, false) => 0,
            (None, true) => stops.len() - 1,
        };
        self.focus = stops[next];
    }
    fn parameter(&self) -> Option<(CaptureParameter, u16)> {
        let parameter = self.editor.tool.parameter()?;
        let value = match parameter {
            CaptureParameter::CornerRadius => return None,
            CaptureParameter::Stroke(_) => self.editor.style().width as u16,
            CaptureParameter::MosaicSize => self.editor.current_mosaic_size(),
            CaptureParameter::SequenceSize => self.editor.current_sequence_size(),
            CaptureParameter::TextSize => {
                if let Some(input) = &self.text_input {
                    (input.requested_size() / self.document_scale()).round() as u16
                } else if let Some(index) = self.editor.selected
                    && let Shape::Text { size, .. } = self.editor.objects()[index].shape
                {
                    size as u16
                } else {
                    self.editor.text_size
                }
            }
        };
        Some((parameter, value))
    }
    fn slider_value(&self) -> Option<u16> {
        let layout = self.layout()?;
        let slider = layout.parameter_slider()?;
        let inset = 6. * layout.parameter_scale;
        Some(parameter_control::slider_value(
            self.editor.tool.parameter()?,
            self.pointer.x as f32,
            slider.left as f32 + inset,
            slider.right as f32 - inset,
        ))
    }
    fn parameter_message(&self) -> Option<&'static str> {
        self.parameter_error.or_else(|| {
            (self.parameter_modified
                && matches!(
                    crate::platform::windows::settings::preferences::status(),
                    crate::platform::windows::settings::preferences::SaveStatus::Failed(_)
                ))
            .then_some("默认参数保存失败，标注已保留。可在设置中重试。")
        })
    }
    fn window_at(&self, p: PixelPoint) -> Option<PixelRect> {
        self.windows.iter().copied().find(|r| contains(*r, p))
    }
    fn button_at(&self, p: PixelPoint) -> Option<usize> {
        self.layout()?.button_at(p)
    }
    fn document_scale(&self) -> f32 {
        self.long_document.as_ref().map_or(1., |d| d.view.scale)
    }
    fn document_point(&self, point: PixelPoint) -> PixelPoint {
        self.long_document
            .as_ref()
            .map_or(point, |d| d.view.to_document(point))
    }
    fn image_at(&self, point: PixelPoint) -> bool {
        self.long_document
            .as_ref()
            .is_none_or(|d| contains(d.view.canvas, point))
            && self
                .selection
                .rect
                .is_some_and(|r| contains(r, self.document_point(point)))
    }

    fn scale(&self) -> f32 {
        self.screens
            .iter()
            .find(|s| contains(s.bounds, self.pointer))
            .map_or(1., |s| s.scale_percent as f32 / 100.)
    }
    fn hit_scale(&self) -> f32 {
        if self.long_document.is_some() {
            return self.layout().map_or(1., |l| l.scale);
        }
        self.selection.rect.map_or_else(
            || self.scale(),
            |rect| {
                self.canvas
                    .layout(rect, &self.screens, self.editor.tool, self.capture_tools)
                    .scale
            },
        )
    }
    fn canvas_at(&self, p: PixelPoint, space: bool, scale: f32) -> CanvasHit {
        if self.long_document.is_some() {
            if self.picker_at(p) {
                return CanvasHit::PickColor;
            }
            let scale = scale / self.document_scale();
            return self
                .image_at(p)
                .then(|| {
                    self.editor
                        .hit_at(self.document_point(p), hit_radius(scale), scale, true)
                })
                .flatten()
                .map_or(CanvasHit::Blank, CanvasHit::Object);
        }
        let radius = hit_radius(scale);
        let inside = self.selection.rect.is_some_and(|r| contains(r, p));
        let resize = if self.editor.tool == Tool::Picker && inside && !space {
            // Leave the handles available while letting the picker sample inner edge pixels.
            self.selection.handle_at(p, radius)
        } else {
            self.selection.resize_at(p, radius)
        };
        if let Some(handle) = resize {
            return CanvasHit::ResizeSelection(handle);
        }
        if inside && space {
            return CanvasHit::MoveSelection;
        }
        if self.picker_at(p) {
            return CanvasHit::PickColor;
        }
        if let Some(hit) = self.editor.hit_at(p, radius, scale, inside) {
            return CanvasHit::Object(hit);
        }
        if inside && self.editor.tool == Tool::Select {
            CanvasHit::MoveSelection
        } else {
            CanvasHit::Blank
        }
    }

    fn picker_at(&self, point: PixelPoint) -> bool {
        self.editor.tool == Tool::Picker
            && !self.busy
            && !self.selection.active()
            && self.image_at(point)
            && self
                .layout()
                .is_none_or(|layout| !contains(layout.toolbar, point))
    }

    fn picker_readout(&self) -> Option<PickerReadout> {
        self.picker_at(self.pointer).then(|| PickerReadout {
            format: self.picker_format,
            rgb: self.canvas.rgb_at(self.document_point(self.pointer)),
            notice: self.picker_notice,
        })
    }
}

fn set_parameter_value(pointer: *mut State, value: u16) {
    // SAFETY: the live window owns State. Move the draft out before calling Rich Edit
    // so synchronous host notifications cannot reenter with an aliased reference.
    unsafe {
        let Some(parameter) = (*pointer).editor.tool.parameter() else {
            return;
        };
        let (min, max) = parameter.bounds();
        if !(min..=max).contains(&value) {
            return;
        }
        match parameter {
            CaptureParameter::CornerRadius => return,
            CaptureParameter::Stroke(_) => (*pointer).editor.set_stroke_width(value as u8),
            CaptureParameter::MosaicSize => (*pointer).editor.set_mosaic_size(value),
            CaptureParameter::SequenceSize => (*pointer).editor.set_sequence_size(value),
            CaptureParameter::TextSize => {
                let size = f32::from(value);
                let result = if let Some(mut input) = (*pointer).text_input.take() {
                    let result = input.set_size(size * (*pointer).document_scale());
                    (*pointer).text_input = Some(input);
                    result
                } else {
                    resize_selected_text(&mut *pointer, size)
                };
                if result.is_err() {
                    (*pointer).parameter_error = Some("无法调整字号，当前文字已保留。");
                    return;
                }
                (*pointer).editor.text_size = value;
            }
        }
        (*pointer).parameter_error = None;
        match crate::platform::windows::settings::preferences::set_parameter(parameter, value) {
            Ok(()) => (*pointer).parameter_modified = true,
            Err(_) => (*pointer).parameter_error = Some("无法保存默认参数，当前标注已保留。"),
        }
    }
}

fn resize_selected_text(state: &mut State, size: f32) -> Result<()> {
    if let Some(index) = state.editor.selected
        && let Shape::Text {
            bounds,
            content,
            size: previous,
            wrap_width,
            angle,
        } = &state.editor.objects()[index].shape
        && *previous != size
    {
        let anchor = state.editor.text_resize_anchor(index, *bounds);
        let next = state.canvas.text_bounds(
            PixelPoint {
                x: anchor.left,
                y: anchor.top,
            },
            content,
            size,
            *wrap_width,
            (*angle != 0.).then(|| text_center(anchor)),
        )?;
        state.editor.resize_text(index, next, size);
    }
    Ok(())
}

fn step_parameter(hwnd: HWND, pointer: *mut State, steps: i32) {
    // SAFETY: all handles belong to the current dispatch, and no state reference crosses reflow.
    unsafe {
        if let Some((parameter, current)) = (*pointer).parameter() {
            let next = parameter_control::step(parameter, current, steps);
            if next != current {
                set_parameter_value(pointer, next);
                if !(*pointer).editor.active()
                    && SetTimer(Some(hwnd), PARAMETER_TIMER, 300, None) == 0
                {
                    (*pointer).editor.finish_parameter_adjustment();
                }
            }
        }
    }
}

fn open_parameter_edit(hwnd: HWND, pointer: *mut State) -> Result<()> {
    // SAFETY: the preview and its numeric child are owned by this UI thread.
    // No Rust state references are held across focus changes or child messages.
    unsafe {
        let state = &*pointer;
        if state.parameter_edit.is_some() {
            return Ok(());
        }
        if state.text_input.as_ref().is_some_and(TextInput::composing) {
            (*pointer).parameter_error = Some("确认输入法候选后可输入字号，滚轮和滑杆仍可调节。");
            return Ok(());
        }
        let Some(layout) = state.layout() else {
            return Ok(());
        };
        let Some(bounds) = layout.parameter_edit() else {
            return Ok(());
        };
        let desktop = state.canvas.window_bounds();
        let Some((_, value)) = state.parameter() else {
            return Ok(());
        };
        let font = CreateFontW(
            -(14. * layout.parameter_scale).round().max(1.) as i32,
            0,
            0,
            0,
            FW_NORMAL.0 as i32,
            0,
            0,
            0,
            DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS,
            CLIP_DEFAULT_PRECIS,
            CLEARTYPE_QUALITY,
            0,
            w!("Microsoft YaHei UI"),
        );
        if font.is_invalid() {
            return Err(Error::from_win32());
        }
        let child = match parameter_control::create_edit(hwnd, PARAMETER_EDIT, font) {
            Ok(child) => child,
            Err(error) => {
                let _ = DeleteObject(font.into());
                return Err(error);
            }
        };
        let edit = ParameterEdit { hwnd: child, font };
        parameter_control::set_edit(child, value);
        let mut metrics = TEXTMETRICW::default();
        let dc = GetDC(Some(child));
        let text_height = if dc.is_invalid() {
            (18. * layout.parameter_scale).round() as i32
        } else {
            let previous = SelectObject(dc, font.into());
            let _ = GetTextMetricsW(dc, &mut metrics);
            SelectObject(dc, previous);
            ReleaseDC(Some(child), dc);
            metrics.tmHeight.max(1)
        };
        let y = (bounds.top + bounds.bottom - text_height) / 2;
        let inset = (6. * layout.parameter_scale).round() as i32;
        SetWindowPos(
            child,
            None,
            bounds.left - desktop.left + inset,
            y - desktop.top,
            (bounds.right - bounds.left - 2 * inset).max(1),
            text_height,
            SWP_SHOWWINDOW | SWP_NOZORDER | SWP_NOACTIVATE,
        )?;
        (*pointer).parameter_edit = Some(edit);
        let _ = SetFocus(Some(child));
        Ok(())
    }
}

fn close_parameter_edit(hwnd: HWND, pointer: *mut State, commit: bool, restore_focus: bool) {
    // SAFETY: removing the owned child from state first makes EN_KILLFOCUS re-entry harmless.
    unsafe {
        let Some(edit) = (*pointer).parameter_edit.take() else {
            return;
        };
        if commit && let Some(parameter) = (*pointer).editor.tool.parameter() {
            match parameter_control::read_edit(edit.hwnd, parameter) {
                Ok(value) => {
                    set_parameter_value(pointer, value);
                    (*pointer).editor.finish_parameter_adjustment();
                }
                Err(message) => (*pointer).parameter_error = Some(message),
            }
        }
        if restore_focus {
            let _ = SetFocus(Some(hwnd));
        }
        drop(edit);
        let _ = InvalidateRect(Some(hwnd), None, false);
    }
}

fn refresh_tool_visibility(hwnd: HWND, pointer: *mut State) {
    let config = crate::platform::windows::settings::preferences::current();
    let capture_tools = config.capture_tools;
    // SAFETY: pointer belongs to the live preview. Release the state borrow
    // before calling Win32 operations that can synchronously dispatch messages.
    unsafe {
        let state = &mut *pointer;
        state.editor.mosaic_size = config.mosaic_size;
        state.editor.sequence_size = config.sequence_size;
        if state.capture_tools == capture_tools {
            return;
        }
        state.capture_tools = capture_tools;
        let active_hidden = !tool_visible(capture_tools, tool_button(state.editor.tool));
        let mut release = state.down_button.take().is_some();
        if active_hidden {
            release |= state.editor.cancel() || state.parameter_slider;
            release |= state.picker_down.take().is_some();
            state.editor.finish_parameter_adjustment();
            state.editor.tool = Tool::Select;
            state.picker_notice = None;
            state.parameter_slider = false;
            state.parameter_down = false;
            state.wheel = Wheel::default();
        }
        if state.focus != usize::MAX
            && let Some(layout) = state.layout()
            && !state.can_focus(&layout, state.focus)
        {
            state.focus = layout
                .buttons()
                .find(|button| state.can_focus(&layout, button.id))
                .map_or(usize::MAX, |button| button.id);
        }
        if active_hidden {
            let _ = KillTimer(Some(hwnd), PARAMETER_TIMER);
            let restore_focus = (*pointer)
                .parameter_edit
                .as_ref()
                .is_some_and(|edit| GetFocus() == edit.hwnd);
            close_parameter_edit(hwnd, pointer, false, restore_focus);
        }
        if release && GetCapture() == hwnd {
            let _ = ReleaseCapture();
        }
    }
}

fn show_more_if_pending(hwnd: HWND, pointer: *mut State) {
    // SAFETY: only copied menu data and the window lifetime cross the modal loop.
    unsafe {
        if !std::mem::take(&mut (*pointer).pending_more) {
            return;
        }
        let state = &*pointer;
        let Some(layout) = state.layout() else { return };
        let Some(button) = layout.buttons().find(|button| button.id == MORE) else {
            return;
        };
        let lifetime = state.lifetime.clone();
        let entries: Vec<_> = layout
            .overflow()
            .map(|id| {
                (
                    (id + 1) as u32,
                    capture_toolbar::name(id),
                    capture_toolbar::enabled(&state.editor, id),
                )
            })
            .collect();
        let result = crate::platform::windows::ui::menu::popup(
            hwnd,
            button.bounds.left,
            layout.toolbar.bottom - 1,
            crate::platform::windows::ui::menu::Style::Settings,
            &entries,
        );
        if lifetime.get() == Some(hwnd)
            && let Some(id) = result.checked_sub(1).map(|id| id as usize)
            && (*pointer)
                .layout()
                .is_some_and(|layout| layout.overflow().any(|item| item == id))
        {
            if id != capture_toolbar::LONG_CAPTURE
                && let Err(error) = finish_text(hwnd, pointer)
            {
                crate::platform::windows::app::show_error(&error.to_string());
                return;
            }
            (*pointer).activate(id);
            if start_long_if_requested(hwnd, pointer) {
                return;
            }
            let _ = InvalidateRect(Some(hwnd), None, false);
        }
    }
}

fn hit_radius(scale: f32) -> i32 {
    (6. * scale).round().max(4.) as i32
}

fn resize_cursor(handle: usize) -> windows::core::PCWSTR {
    match handle {
        0 | 4 => IDC_SIZENWSE,
        2 | 6 => IDC_SIZENESW,
        1 | 5 => IDC_SIZENS,
        _ => IDC_SIZEWE,
    }
}
fn position() -> Option<PixelPoint> {
    let mut p = POINT::default(); // SAFETY: call-scoped output pointer; PMv2 returns physical global desktop coordinates.
    unsafe {
        GetCursorPos(&mut p).ok()?;
    }
    Some(PixelPoint { x: p.x, y: p.y })
}
fn mouse_position(lp: LPARAM, desktop: PixelRect) -> PixelPoint {
    // Client coordinates are relative to the frozen desktop origin. Use the coordinates
    // attached to the mouse event, since the cursor may already have moved by dispatch time.
    let x = lp.0 as i16;
    let y = (lp.0 >> 16) as i16;
    if desktop
        .size()
        .is_some_and(|(w, h)| w > i16::MAX as u32 || h > i16::MAX as u32)
    {
        if let Some(p) = position() {
            return p;
        }
    }
    PixelPoint {
        x: desktop.left.saturating_add(i32::from(x)),
        y: desktop.top.saturating_add(i32::from(y)),
    }
}
pub fn register(instance: HINSTANCE) -> Result<()> {
    // SAFETY: static class name/callback, system-owned cursor; all visible windows use the main UI thread.
    unsafe {
        let class = WNDCLASSW {
            style: CS_DBLCLKS,
            lpfnWndProc: Some(proc),
            hInstance: instance,
            hIcon: crate::platform::windows::ui::icon::application(instance, false)?,
            lpszClassName: w!("kiki.Preview"),
            hCursor: LoadCursorW(None, IDC_CROSS)?,
            ..Default::default()
        };
        if RegisterClassW(&class) == 0 && GetLastError() != ERROR_CLASS_ALREADY_EXISTS {
            return Err(Error::from_win32());
        }
    }
    Ok(())
}
unsafe extern "system" fn proc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match std::panic::catch_unwind(|| dispatch(hwnd, msg, wp, lp)) {
        Ok(value) => value,
        Err(_) => {
            crate::platform::windows::app::show_error("选区操作失败，请取消后重新截图。");
            LRESULT(0)
        }
    }
}
fn dispatch(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    // SAFETY: userdata is this window's unique State Box. Each borrowed state is released before destroy/release-capture or error UI can reenter.
    unsafe {
        let pointer = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut State;
        if msg == WM_NCDESTROY && !pointer.is_null() {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
            let state = Box::from_raw(pointer);
            state.lifetime.set(None);
            drop(state);
            crate::platform::windows::graphics::device::idle();
            return DefWindowProcW(hwnd, msg, wp, lp);
        }
        if pointer.is_null() {
            return DefWindowProcW(hwnd, msg, wp, lp);
        }
        if matches!(msg, WM_MEASUREITEM | WM_DRAWITEM)
            && let Some(result) = crate::platform::windows::ui::menu::handle(msg, lp)
        {
            return result;
        }
        if (*pointer).busy
            && matches!(
                msg,
                WM_MOUSEMOVE
                    | WM_LBUTTONDOWN
                    | WM_LBUTTONUP
                    | WM_LBUTTONDBLCLK
                    | WM_KEYDOWN
                    | WM_KEYUP
            )
        {
            return LRESULT(0);
        }
        if (*pointer).long_capture.is_some()
            && let Some(result) = dispatch_long_capture(hwnd, pointer, msg, wp, lp)
        {
            return result;
        }
        if (*pointer).long_document.is_some()
            && let Some(result) = dispatch_long_navigation(hwnd, pointer, msg, wp, lp)
        {
            return result;
        }
        if let Some(result) = dispatch_text(hwnd, pointer, msg, wp, lp) {
            return result;
        }
        match msg {
            WM_TIMER if wp.0 == PARAMETER_TIMER => {
                let _ = KillTimer(Some(hwnd), PARAMETER_TIMER);
                (*pointer).editor.finish_parameter_adjustment();
                LRESULT(0)
            }
            WM_TIMER if wp.0 == PICKER_NOTICE_TIMER => {
                let _ = KillTimer(Some(hwnd), PICKER_NOTICE_TIMER);
                if (*pointer).picker_notice != Some(PickerNotice::Copying) {
                    (*pointer).picker_notice = None;
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }
                LRESULT(0)
            }
            WM_TIMER if wp.0 == OUTPUT_TIMER => {
                let result =
                    (*pointer)
                        .output
                        .as_ref()
                        .and_then(|job| match job.receiver.try_recv() {
                            Ok(result) => Some(result),
                            Err(std::sync::mpsc::TryRecvError::Empty) => None,
                            Err(_) => {
                                Some(Err(Error::new(E_FAIL, "输出线程意外退出，编辑内容已保留")))
                            }
                        });
                if let Some(result) = result {
                    let job = (*pointer).output.take();
                    drop(job);
                    let _ = KillTimer(Some(hwnd), OUTPUT_TIMER);
                    if !(*pointer).busy {
                        if (*pointer).picker_notice == Some(PickerNotice::Copying) {
                            let notice = if result.is_ok() {
                                PickerNotice::Copied
                            } else {
                                PickerNotice::Failed
                            };
                            show_picker_notice(hwnd, pointer, notice);
                        }
                        return LRESULT(0);
                    }
                    (*pointer).busy = false;
                    match result {
                        Ok(completed) => {
                            let opened = match completed {
                                crate::platform::windows::output::Completed::Done => Ok(()),
                                crate::platform::windows::output::Completed::Pinned(
                                    image,
                                    preview,
                                ) => crate::platform::windows::pinned::open_output(
                                    image,
                                    preview,
                                    (*pointer)
                                        .long_document
                                        .as_ref()
                                        .map(|d| d.view.canvas)
                                        .or((*pointer).selection.rect)
                                        .map(|r| PixelPoint {
                                            x: r.left,
                                            y: r.top,
                                        })
                                        .unwrap_or((*pointer).pointer),
                                ),
                            };
                            if let Err(e) = opened {
                                crate::platform::windows::app::show_error(&format!(
                                    "贴图创建失败，编辑已保留：{e}"
                                ));
                                let _ = InvalidateRect(Some(hwnd), None, false);
                            } else {
                                let _ = DestroyWindow(hwnd);
                            }
                        }
                        Err(e) => {
                            crate::platform::windows::app::show_error(&format!(
                                "输出失败，编辑内容已保留：{e}"
                            ));
                            let _ = InvalidateRect(Some(hwnd), None, false);
                        }
                    }
                }
                LRESULT(0)
            }

            WM_ERASEBKGND => LRESULT(1),
            parameter_control::EDIT_KEY => {
                close_parameter_edit(hwnd, pointer, wp.0 != 27, true);
                if wp.0 == 9 {
                    SendMessageW(hwnd, WM_KEYDOWN, Some(wp), None);
                }
                LRESULT(0)
            }
            WM_COMMAND
                if (wp.0 & 65535) == usize::from(PARAMETER_EDIT)
                    && (wp.0 >> 16) as u32 == EN_KILLFOCUS =>
            {
                close_parameter_edit(hwnd, pointer, true, false);
                LRESULT(0)
            }
            WM_CTLCOLOREDIT => {
                let dark = (*pointer).canvas.dark;
                let dc = HDC(wp.0 as *mut _);
                let rgb = |value: u32| {
                    COLORREF(((value >> 16) & 255) | (value & 0xff00) | ((value & 255) << 16))
                };
                let bg = rgb(crate::platform::windows::ui::palette::background(dark));
                SetTextColor(
                    dc,
                    rgb(crate::platform::windows::ui::palette::foreground(dark)),
                );
                SetBkColor(dc, bg);
                SetDCBrushColor(dc, bg);
                LRESULT(GetStockObject(DC_BRUSH).0 as isize)
            }
            crate::platform::windows::settings::config_store::SAVED => {
                let _ = InvalidateRect(Some(hwnd), None, false);
                LRESULT(0)
            }
            WM_PAINT => {
                let mut ps = PAINTSTRUCT::default();
                let _ = BeginPaint(hwnd, &mut ps);
                let result = {
                    let state = &mut *pointer;
                    let parameter = state.parameter();
                    let picker = state.picker_readout();
                    let message = if picker.is_none() && state.editor.tool == Tool::Picker {
                        state.picker_notice.map(PickerNotice::label)
                    } else {
                        state.parameter_message()
                    };
                    let layout = state.layout();
                    let input = PaintInput {
                        selection: &state.selection,
                        editor: &state.editor,
                        corner_radius: state.corner_radius,
                        text_input: state.text_input.as_ref(),
                        busy: state.busy,
                        hover: state.long_reference_output.or(state.hover),
                        screens: &state.screens,
                        capture_tools: state.capture_tools,
                        pointer: state.pointer,
                        focus: if state.keyboard_focus {
                            state.focus
                        } else {
                            usize::MAX
                        },
                        pressed: state.down_button,
                        editing_parameter: state.parameter_edit.is_some(),
                        parameter,
                        message: state.long_reselect.or(message),
                        picker,
                    };
                    if let Some(capture) = state.long_capture.as_ref() {
                        state.canvas.paint_capture(capture)
                    } else if let Some((document, layout)) =
                        state.long_document.as_ref().zip(layout.as_ref())
                    {
                        state.canvas.paint_document(input, document, layout)
                    } else {
                        state.canvas.paint(input)
                    }
                };
                let _ = EndPaint(hwnd, &ps);
                if let Err(error) = result {
                    crate::platform::windows::app::show_error(&format!("选区绘制失败：{error}"));
                }
                LRESULT(0)
            }

            WM_MOUSEMOVE => {
                let slider = {
                    let state = &mut *pointer;
                    state.pointer = mouse_position(lp, state.canvas.window_bounds());
                    state.selection.update(state.pointer);
                    state.editor.update(state.document_point(state.pointer));
                    state.hover = if state.long_reselect.is_none() {
                        state.window_at(state.pointer)
                    } else {
                        None
                    };
                    state
                        .parameter_slider
                        .then(|| state.slider_value())
                        .flatten()
                };
                if let Some(value) = slider {
                    set_parameter_value(pointer, value);
                }
                let _ = InvalidateRect(Some(hwnd), None, false);
                LRESULT(0)
            }
            WM_MOUSEWHEEL => {
                let state = &mut *pointer;
                if state.editor.tool.parameter().is_none()
                    || state.busy
                    || state.selection.rect.is_none()
                    || state.selection.active()
                    || state.parameter_slider
                    || state.parameter_edit.is_some()
                    || state.down_button.is_some()
                    || (state.editor.tool == Tool::Text && state.editor.active())
                {
                    return LRESULT(0);
                }
                let steps = state.wheel.steps(wp);
                if steps != 0 {
                    step_parameter(hwnd, pointer, steps);
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }
                LRESULT(0)
            }
            WM_LBUTTONDOWN | WM_LBUTTONDBLCLK => {
                if (*pointer).selection.active() || (*pointer).editor.active() {
                    return LRESULT(0);
                }
                let point = mouse_position(lp, (*pointer).canvas.window_bounds());
                let _ = KillTimer(Some(hwnd), PARAMETER_TIMER);
                (*pointer).editor.finish_parameter_adjustment();
                close_parameter_edit(hwnd, pointer, true, true);
                if let Some(control @ (8 | 9)) = (*pointer).parameter_at(point) {
                    (*pointer).pointer = point;
                    (*pointer).keyboard_focus = false;
                    (*pointer).focus = 11 + control;
                    if control == 8 {
                        (*pointer).parameter_slider = true;
                        (*pointer).parameter_down = true;
                        if let Some(value) = (*pointer).slider_value() {
                            set_parameter_value(pointer, value);
                        }
                        SetCapture(hwnd);
                    } else if let Err(error) = open_parameter_edit(hwnd, pointer) {
                        crate::platform::windows::app::show_error(&error.to_string());
                    }
                    let _ = InvalidateRect(Some(hwnd), None, false);
                    return LRESULT(0);
                }
                let space = (*pointer).text_input.is_none() && GetKeyState(VK_SPACE.0 as i32) < 0;
                if !matches!(
                    (*pointer).button_at(point),
                    Some(8 | MORE | capture_toolbar::LONG_CAPTURE)
                ) && let Err(error) = finish_text(hwnd, pointer)
                {
                    crate::platform::windows::app::show_error(&error.to_string());
                    return LRESULT(0);
                }
                let mut request_text = None;
                let mut error = None;
                {
                    let state = &mut *pointer;
                    state.pointer = point;
                    state.pressed_window = if state.long_reselect.is_none() {
                        state.window_at(state.pointer)
                    } else {
                        None
                    };
                    state.parameter_down = false;
                    state.keyboard_focus = false;
                    if let Some(parameter @ 0..=7) = state.parameter_at(state.pointer) {
                        state.parameter_down = true;
                        state.focus = 11 + parameter;
                        if let Err(message) = state.apply_color(parameter) {
                            error = Some(message);
                        }
                    } else if let Some(button) = state.button_at(state.pointer) {
                        state.down_button = Some(button);
                        if capture_toolbar::enabled(&state.editor, button) {
                            state.focus = button;
                        }
                    } else if state
                        .layout()
                        .and_then(|l| l.parameters)
                        .is_some_and(|r| contains(r, state.pointer))
                    {
                        state.parameter_down = true;
                    } else {
                        state.focus = usize::MAX;
                        let scale = state.hit_scale();
                        let p = state.pointer;
                        match state.canvas_at(p, space, scale) {
                            hit @ (CanvasHit::ResizeSelection(_) | CanvasHit::MoveSelection) => {
                                if matches!(hit, CanvasHit::MoveSelection)
                                    && state.editor.tool == Tool::Select
                                    && !space
                                {
                                    state.editor.selected = None;
                                }
                                state.selection.begin(p, hit_radius(scale));
                            }
                            CanvasHit::Object(ObjectHit::Text(index)) => {
                                request_text = Some(Some(index));
                            }
                            CanvasHit::Object(hit) => {
                                let double_clicked_text = msg == WM_LBUTTONDBLCLK
                                    && state.editor.tool == Tool::Select
                                    && tool_visible(state.capture_tools, tool_button(Tool::Text))
                                    && matches!(hit, ObjectHit::Move(_));
                                let document_point = state.document_point(p);
                                if let Some(index) = double_clicked_text
                                    .then(|| state.editor.text_at(document_point))
                                    .flatten()
                                {
                                    request_text = Some(Some(index));
                                } else if let Err(message) =
                                    state.editor.begin_at(document_point, Some(hit))
                                {
                                    error = Some(message);
                                }
                            }
                            CanvasHit::PickColor => {
                                state.picker_down = Some(p);
                            }
                            CanvasHit::Blank => {
                                if state.editor.tool == Tool::Select
                                    || state.selection.rect.is_none()
                                {
                                    state.editor.selected = None;
                                    if state.long_document.is_none() {
                                        state.selection.begin(p, hit_radius(scale));
                                    }
                                } else if state.image_at(p) {
                                    if state.editor.tool == Tool::Text {
                                        request_text = Some(None);
                                    } else if let Err(message) =
                                        state.editor.begin_at(state.document_point(p), None)
                                    {
                                        error = Some(message);
                                    }
                                }
                            }
                        }
                    }
                }
                if let Some(index) = request_text {
                    if let Err(e) = start_text(hwnd, pointer, index) {
                        crate::platform::windows::app::show_error(&e.to_string());
                    }
                    let _ = InvalidateRect(Some(hwnd), None, false);
                    return LRESULT(0);
                }
                if let Some(message) = error {
                    crate::platform::windows::app::show_error(message);
                } else {
                    SetCapture(hwnd);
                }
                let _ = InvalidateRect(Some(hwnd), None, false);
                LRESULT(0)
            }
            WM_LBUTTONUP => {
                (*pointer).pointer = mouse_position(lp, (*pointer).canvas.window_bounds());
                if (*pointer).parameter_slider
                    && let Some(value) = (*pointer).slider_value()
                {
                    set_parameter_value(pointer, value);
                }
                let warning;
                let mut picked = None;
                let close = {
                    let state = &mut *pointer;
                    warning = state.editor.take_warning();
                    if let Some(button) = state.down_button.take() {
                        if state.button_at(state.pointer) == Some(button) {
                            state.activate(button)
                        } else {
                            false
                        }
                    } else {
                        if state.parameter_slider {
                            state.editor.finish_parameter_adjustment();
                            state.parameter_slider = false;
                        } else if state.editor.active() {
                            state.editor.finish(state.document_point(state.pointer));
                        } else if let Some(start) = state.picker_down.take() {
                            let point = state.pointer;
                            let radius = hit_radius(state.hit_scale()) as u32;
                            if start.x.abs_diff(point.x) <= radius
                                && start.y.abs_diff(point.y) <= radius
                                && state.picker_at(point)
                            {
                                picked = state
                                    .canvas
                                    .rgb_at(state.document_point(point))
                                    .map(|rgb| state.picker_format.encode(rgb));
                            }
                        } else if !state.parameter_down && state.long_document.is_none() {
                            state.selection.finish(state.pointer, state.pressed_window);
                            state.start_long =
                                state.long_reselect.is_some() && state.selection.rect.is_some();
                        }
                        state.parameter_down = false;
                        false
                    }
                };
                let _ = ReleaseCapture();
                if start_long_if_requested(hwnd, pointer) {
                    return LRESULT(0);
                }
                if let Some(text) = picked {
                    begin_color_copy(hwnd, pointer, text);
                }
                if let Some(message) = warning {
                    crate::platform::windows::app::show_error(message);
                }
                if (*pointer).pending_output.is_some() {
                    if let Err(e) = begin_output(hwnd, pointer) {
                        crate::platform::windows::app::show_error(&e.to_string());
                    }
                    return LRESULT(0);
                }
                if close {
                    let _ = DestroyWindow(hwnd);
                } else {
                    let _ = InvalidateRect(Some(hwnd), None, false);
                    show_more_if_pending(hwnd, pointer);
                }
                LRESULT(0)
            }
            WM_CAPTURECHANGED => {
                {
                    let state = &mut *pointer;
                    state.selection.cancel_drag();
                    state.editor.cancel();
                    if state.parameter_slider {
                        state.editor.finish_parameter_adjustment();
                        state.parameter_slider = false;
                    }
                    state.parameter_down = false;
                    state.down_button = None;
                    state.picker_down = None;
                }
                let _ = InvalidateRect(Some(hwnd), None, false);
                LRESULT(0)
            }
            WM_KEYDOWN
                if wp.0 == usize::from(VK_SHIFT.0) && (*pointer).editor.tool == Tool::Picker =>
            {
                if lp.0 & (1 << 30) == 0 {
                    (*pointer).picker_format.toggle();
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }
                LRESULT(0)
            }
            WM_KEYDOWN | WM_KEYUP if msg == WM_KEYDOWN || wp.0 == VK_SPACE.0 as usize => {
                if wp.0 != VK_ESCAPE.0 as usize
                    && ((*pointer).selection.active() || (*pointer).editor.active())
                {
                    return LRESULT(0);
                }
                let mut release = false;
                let close = {
                    let state = &mut *pointer;
                    match wp.0 as u32 {
                        27 => {
                            release = true;
                            if state.parameter_slider {
                                state.editor.finish_parameter_adjustment();
                                state.parameter_slider = false;
                                false
                            } else if state.down_button.take().is_some()
                                || state.picker_down.take().is_some()
                            {
                                false
                            } else {
                                !state.editor.cancel() && !state.selection.cancel_drag()
                            }
                        }
                        70 if state.long_document.is_none() && state.long_reselect.is_none() => {
                            release = true;
                            state.down_button = None;
                            state.editor.cancel();
                            state.pointer = position().unwrap_or(state.pointer);
                            if let Some(screen) = state
                                .screens
                                .iter()
                                .find(|s| contains(s.bounds, state.pointer))
                            {
                                state.selection.fullscreen(screen.bounds);
                            }
                            false
                        }
                        9 => {
                            state.keyboard_focus = true;
                            state.advance_focus(GetKeyState(VK_SHIFT.0 as i32) < 0);
                            false
                        }
                        13 | 32
                            if (wp.0 == 13 || msg == WM_KEYUP)
                                && state.keyboard_focus
                                && state.focus != usize::MAX =>
                        {
                            if !state
                                .layout()
                                .is_some_and(|l| state.can_focus(&l, state.focus))
                            {
                                false
                            } else if state.focus == 20 {
                                if let Err(error) = open_parameter_edit(hwnd, pointer) {
                                    crate::platform::windows::app::show_error(&error.to_string());
                                }
                                false
                            } else {
                                state.activate(state.focus)
                            }
                        }
                        37..=40
                            if state.keyboard_focus
                                && state.focus == 19
                                && state.editor.tool.parameter().is_some() =>
                        {
                            let step = if matches!(wp.0, 38 | 39) { 1 } else { -1 };
                            step_parameter(hwnd, pointer, step);
                            false
                        }
                        13 => {
                            state.pending_output = Some(capture_toolbar::COPY);
                            false
                        }
                        80 if GetKeyState(VK_CONTROL.0 as i32) < 0 => {
                            state.pending_output = Some(7);
                            false
                        }
                        83 if GetKeyState(VK_CONTROL.0 as i32) < 0 => {
                            state.pending_output = Some(8);
                            false
                        }
                        46 => {
                            state.editor.delete();
                            false
                        }
                        90 if GetKeyState(VK_CONTROL.0 as i32) < 0 => {
                            state.editor.undo();
                            false
                        }
                        89 if GetKeyState(VK_CONTROL.0 as i32) < 0 => {
                            state.editor.redo();
                            false
                        }
                        _ => false,
                    }
                };
                if release {
                    let _ = ReleaseCapture();
                }
                if start_long_if_requested(hwnd, pointer) {
                    return LRESULT(0);
                }
                if let Some(message) = (*pointer).editor.take_warning() {
                    crate::platform::windows::app::show_error(message);
                }
                if (*pointer).pending_output.is_some() {
                    if let Err(e) = begin_output(hwnd, pointer) {
                        crate::platform::windows::app::show_error(&e.to_string());
                    }
                    return LRESULT(0);
                }
                if close {
                    let _ = DestroyWindow(hwnd);
                } else {
                    let _ = InvalidateRect(Some(hwnd), None, false);
                    show_more_if_pending(hwnd, pointer);
                }
                LRESULT(0)
            }
            WM_SETCURSOR => {
                let state = &*pointer;
                if state.selection.active() || state.editor.active() {
                    return LRESULT(1);
                }
                let p = position().unwrap_or(state.pointer);
                let cursor = if state.parameter_at(p) == Some(9) {
                    IDC_IBEAM
                } else if state.button_at(p).is_some() || state.parameter_at(p).is_some() {
                    IDC_ARROW
                } else {
                    let space = state.text_input.is_none() && GetKeyState(VK_SPACE.0 as i32) < 0;
                    match state.canvas_at(p, space, state.hit_scale()) {
                        CanvasHit::ResizeSelection(handle) => resize_cursor(handle),
                        CanvasHit::MoveSelection
                        | CanvasHit::Object(ObjectHit::Move(_) | ObjectHit::Rotate(_)) => {
                            IDC_SIZEALL
                        }
                        CanvasHit::Object(ObjectHit::Handle(index, handle))
                            if matches!(
                                state.editor.objects()[index].shape,
                                Shape::Rectangle(_) | Shape::Mosaic { .. }
                            ) =>
                        {
                            resize_cursor(handle)
                        }
                        CanvasHit::Object(ObjectHit::Text(_)) => IDC_IBEAM,
                        _ => IDC_CROSS,
                    }
                };
                if let Ok(cursor) = LoadCursorW(None, cursor) {
                    SetCursor(Some(cursor));
                }
                LRESULT(1)
            }
            crate::platform::windows::settings::preferences::PARAMETER_CHANGED => {
                let config = crate::platform::windows::settings::preferences::current();
                (*pointer).editor.mosaic_size = config.mosaic_size;
                (*pointer).editor.sequence_size = config.sequence_size;
                let _ = InvalidateRect(Some(hwnd), None, false);
                LRESULT(0)
            }
            WM_SETTINGCHANGE
            | WM_THEMECHANGED
            | crate::platform::windows::settings::preferences::CHANGED => {
                let dark = system_dark();
                (*pointer).canvas.dark = dark;
                if msg == crate::platform::windows::settings::preferences::CHANGED {
                    refresh_tool_visibility(hwnd, pointer);
                }
                let _ = InvalidateRect(Some(hwnd), None, false);
                LRESULT(0)
            }
            _ => DefWindowProcW(hwnd, msg, wp, lp),
        }
    }
}

fn start_long_if_requested(hwnd: HWND, pointer: *mut State) -> bool {
    // SAFETY: this dispatcher owns the live state. End borrows before dropping the
    // native text host or changing the HWND region, which can dispatch messages.
    unsafe {
        if !std::mem::take(&mut (*pointer).start_long) {
            return false;
        }
        let state = &mut *pointer;
        let area = state.selection.rect;
        let reference_output = state.long_reference_output;
        let select_reference = state.long_reselect.is_none() && GetKeyState(VK_SHIFT.0 as i32) < 0;
        let text = state.text_input.take();
        state.editor.clear_document();
        state.pending_output = None;
        state.picker_notice = None;
        state.focus = usize::MAX;
        let target = area.and_then(|area| {
            state
                .screens
                .iter()
                .find(|s| s.bounds.intersection(area) == Some(area))
                .cloned()
                .map(|s| (area, s))
        });
        drop(text);
        let _ = ReleaseCapture();
        let _ = KillTimer(Some(hwnd), PARAMETER_TIMER);
        let Some((area, screen)) = target else {
            reselect_long(hwnd, pointer, "请重新框选单个显示器内的正文区域。");
            return true;
        };
        if select_reference {
            (*pointer).long_reference_output = Some(area);
            reselect_long(hwnd, pointer, "拖框覆盖原选区及同一正文的上下区域");
            return true;
        }
        let output = reference_output.unwrap_or(area);
        if let Some(original) = reference_output
            && (area.intersection(original) != Some(original)
                || (area.top == original.top && area.bottom == original.bottom))
        {
            reselect_long(hwnd, pointer, "参考区须覆盖原选区并向上或向下延伸");
            return true;
        }
        let area = PixelRect {
            left: output.left,
            right: output.right,
            ..area
        };
        match LongCapture::start(hwnd, area, output, screen, (*pointer).canvas.dark) {
            Ok(capture) if SetTimer(Some(hwnd), long_capture::TIMER, 40, None) != 0 => {
                (*pointer).long_capture = Some(capture);
                (*pointer).long_reselect = None;
                (*pointer).long_reference_output = None;
                let _ = InvalidateRect(Some(hwnd), None, false);
            }
            result => {
                drop(result);
                reselect_long(hwnd, pointer, "无法开始长截图。请拖动框选可滚动的正文。");
            }
        }
        true
    }
}

fn reselect_long(hwnd: HWND, pointer: *mut State, message: &'static str) {
    // SAFETY: the live preview belongs to this UI thread. Release the state borrow
    // before restoring the native window region, which can dispatch messages.
    unsafe {
        let state = &mut *pointer;
        let active = state.long_capture.take();
        state.selection = Selection::new(state.canvas.window_bounds());
        state.long_reselect = Some(message);
        state.hover = None;
        state.pressed_window = None;
        drop(active);
        let _ = KillTimer(Some(hwnd), long_capture::TIMER);
        LongCapture::reset_window(hwnd);
        let _ = InvalidateRect(Some(hwnd), None, false);
    }
}

fn dispatch_long_capture(
    hwnd: HWND,
    pointer: *mut State,
    msg: u32,
    wp: WPARAM,
    lp: LPARAM,
) -> Option<LRESULT> {
    // SAFETY: capture belongs to this UI-thread preview. Native calls that can
    // reenter occur after releasing the mutable capture reference.
    unsafe {
        let capture = (*pointer).long_capture.as_mut()?;
        match msg {
            long_capture::SCROLLED => {
                if !capture.scrolled(wp.0) {
                    return Some(LRESULT(0));
                }
            }
            WM_TIMER if wp.0 == long_capture::TIMER => match capture.tick() {
                Some(long_capture::Reply::Update(update)) => capture.update(update),
                Some(long_capture::Reply::Stopped(_)) if capture.update.is_none() => {
                    reselect_long(
                        hwnd,
                        pointer,
                        "无法获取长截图首帧。请重新框选可滚动的正文。",
                    );
                    return Some(LRESULT(0));
                }
                Some(long_capture::Reply::Stopped(error)) => capture.stop(&error.message()),
                Some(long_capture::Reply::Finished(image, thumbnail)) => {
                    if let Some(document) = LongDocument::new(&capture.screen, &image, thumbnail) {
                        let screen = capture.screen.clone();
                        let state = &mut *pointer;
                        state.long_capture = None;
                        state.screens = vec![screen];
                        state.windows.clear();
                        state.selection = Selection::new(image.bounds());
                        state.selection.rect = Some(image.bounds());
                        state.canvas.set_document(image);
                        state.long_document = Some(document);
                        let _ = KillTimer(Some(hwnd), long_capture::TIMER);
                        LongCapture::reset_window(hwnd);
                    } else {
                        let _ = DestroyWindow(hwnd);
                        crate::platform::windows::app::show_error(
                            "当前屏幕空间不足，无法打开长图编辑。",
                        );
                        return Some(LRESULT(0));
                    }
                }
                None => return Some(LRESULT(0)),
            },
            WM_LBUTTONDOWN | WM_LBUTTONDBLCLK | WM_MOUSEMOVE => return Some(LRESULT(0)),
            WM_LBUTTONUP => {
                let point = mouse_position(lp, (*pointer).canvas.window_bounds());
                if contains(capture.panel.cancel, point) {
                    let _ = DestroyWindow(hwnd);
                    return Some(LRESULT(0));
                }
                if contains(capture.panel.finish, point) && capture.update.is_some() {
                    capture.request_finish();
                }
            }
            WM_KEYDOWN if wp.0 == 27 => {
                let _ = DestroyWindow(hwnd);
                return Some(LRESULT(0));
            }
            WM_KEYDOWN if wp.0 == 13 && capture.update.is_some() => capture.request_finish(),
            WM_MOUSEWHEEL => {
                if contains(capture.panel.track, wheel_point(lp)) {
                    let delta = (wp.0 >> 16) as u16 as i16;
                    let current = capture.browse.unwrap_or(1.);
                    capture.browse = Some((current - f32::from(delta) / 1200.).clamp(0., 1.));
                }
            }
            WM_KEYDOWN | WM_KEYUP => return Some(LRESULT(0)),
            WM_SETCURSOR => {
                if let Ok(cursor) = LoadCursorW(None, IDC_ARROW) {
                    SetCursor(Some(cursor));
                }
                return Some(LRESULT(1));
            }
            _ => return None,
        }
        let _ = InvalidateRect(Some(hwnd), None, false);
        Some(LRESULT(0))
    }
}

fn wheel_point(lp: LPARAM) -> PixelPoint {
    PixelPoint {
        x: i32::from(lp.0 as u16 as i16),
        y: i32::from((lp.0 >> 16) as u16 as i16),
    }
}

fn dispatch_long_navigation(
    hwnd: HWND,
    pointer: *mut State,
    msg: u32,
    wp: WPARAM,
    lp: LPARAM,
) -> Option<LRESULT> {
    // SAFETY: the preview owns all gesture state. Release the mutable borrow before
    // Rich Edit, SetCapture or ReleaseCapture can reenter the window procedure.
    unsafe {
        let document = (*pointer).long_document.as_ref()?;
        let p = if msg == WM_MOUSEWHEEL {
            wheel_point(lp)
        } else {
            mouse_position(lp, (*pointer).canvas.window_bounds())
        };
        let over_panel = contains(document.panel.bounds, p);
        let dragging = document.dragging;
        let begin = matches!(msg, WM_LBUTTONDOWN | WM_LBUTTONDBLCLK) && over_panel;
        match msg {
            WM_CAPTURECHANGED if dragging => {
                (*pointer).long_document.as_mut()?.dragging = false;
                return Some(LRESULT(0));
            }
            WM_MOUSEWHEEL if over_panel && !(*pointer).busy => {}
            WM_MOUSEMOVE | WM_LBUTTONUP if dragging => {}
            WM_LBUTTONDOWN | WM_LBUTTONDBLCLK if begin && !(*pointer).busy => {}
            _ => return None,
        }
        if (*pointer).editor.active() || (*pointer).parameter_slider {
            return Some(LRESULT(0));
        }
        if let Err(error) = finish_text(hwnd, pointer) {
            crate::platform::windows::app::show_error(&error.to_string());
            return Some(LRESULT(0));
        }
        let document = (*pointer).long_document.as_mut()?;
        match msg {
            WM_MOUSEWHEEL => document.scroll((wp.0 >> 16) as u16 as i16),
            WM_LBUTTONUP => {
                document.locate(p);
                document.dragging = false;
                let _ = ReleaseCapture();
            }
            _ => {
                document.locate(p);
                if begin {
                    document.dragging = true;
                    SetCapture(hwnd);
                }
            }
        }
        let _ = InvalidateRect(Some(hwnd), None, false);
        Some(LRESULT(0))
    }
}
fn dispatch_text(
    hwnd: HWND,
    pointer: *mut State,
    msg: u32,
    wp: WPARAM,
    lp: LPARAM,
) -> Option<LRESULT> {
    // SAFETY: the live preview dispatch owns State. Take the service out across native calls
    // that can synchronously dispatch capture, focus and IME messages.
    unsafe {
        let input = (*pointer).text_input.as_ref()?;
        if (*pointer).parameter_slider
            && (matches!(msg, WM_MOUSEMOVE | WM_LBUTTONUP)
                || msg == WM_KEYDOWN && wp.0 == 27 && !input.composing())
        {
            return None;
        }
        if msg == WM_KEYDOWN && !input.composing() {
            let ctrl = GetKeyState(VK_CONTROL.0 as i32) < 0;
            if wp.0 == 27 {
                let input = (*pointer).text_input.take();
                drop(input);
                let _ = InvalidateRect(Some(hwnd), None, false);
                return Some(LRESULT(0));
            }
            let output = if ctrl {
                match wp.0 {
                    83 => Some(8),
                    80 => Some(7),
                    _ => None,
                }
            } else {
                None
            };
            if (ctrl && wp.0 == 13) || output.is_some() {
                let result = if let Some(button) = output {
                    (*pointer).pending_output = Some(button);
                    begin_output(hwnd, pointer)
                } else {
                    finish_text(hwnd, pointer)
                };
                if let Err(error) = result {
                    crate::platform::windows::app::show_error(&error.to_string());
                }
                let _ = InvalidateRect(Some(hwnd), None, false);
                return Some(LRESULT(0));
            }
        }
        if matches!(
            msg,
            WM_SETCURSOR | WM_MOUSEMOVE | WM_LBUTTONDOWN | WM_LBUTTONUP | WM_LBUTTONDBLCLK
        ) {
            let state = &*pointer;
            let p = if msg == WM_SETCURSOR {
                position().unwrap_or(state.pointer)
            } else {
                mouse_position(lp, state.canvas.window_bounds())
            };
            if !input.mouse_captured()
                && (state.button_at(p).is_some() || state.parameter_at(p).is_some())
            {
                return None;
            }
            let hit = input.hit_at(p, state.hit_scale())?;
            if msg == WM_SETCURSOR {
                let cursor = match hit {
                    TextHit::Content => IDC_IBEAM,
                    TextHit::Move | TextHit::Rotate => IDC_SIZEALL,
                };
                if let Ok(cursor) = LoadCursorW(None, cursor) {
                    SetCursor(Some(cursor));
                }
                return Some(LRESULT(1));
            }
            (*pointer).pointer = p;
            let result =
                if hit == TextHit::Rotate && matches!(msg, WM_LBUTTONDOWN | WM_LBUTTONDBLCLK) {
                    start_text_rotation(hwnd, pointer, p)
                } else {
                    let mut input = (*pointer).text_input.take()?;
                    let result = input.mouse(msg, wp, p, hit);
                    (*pointer).text_input = Some(input);
                    result
                };
            if let Err(error) = result {
                crate::platform::windows::app::show_error(&error.to_string());
            }
            let _ = InvalidateRect(Some(hwnd), None, false);
            return Some(LRESULT(0));
        }
        let mut input = (*pointer).text_input.take()?;
        let result = match msg {
            WM_CAPTURECHANGED if input.mouse_captured() => {
                input.capture_lost();
                Ok(Some(LRESULT(0)))
            }
            WM_KEYDOWN
            | WM_KEYUP
            | WM_CHAR
            | WM_CUT
            | WM_COPY
            | WM_PASTE
            | WM_CLEAR
            | WM_UNDO
            | WM_IME_STARTCOMPOSITION
            | WM_IME_COMPOSITION
            | WM_IME_ENDCOMPOSITION
            | WM_IME_CHAR
            | WM_IME_NOTIFY
            | WM_IME_REQUEST
            | WM_IME_SETCONTEXT
            | WM_SETFOCUS
            | WM_KILLFOCUS => input.message(msg, wp, lp).map(Some),
            WM_TIMER if TextInput::owns_timer(wp.0) => input.message(msg, wp, lp).map(Some),
            _ => Ok(None),
        };
        (*pointer).text_input = Some(input);
        match result {
            Ok(Some(result)) => {
                let _ = InvalidateRect(Some(hwnd), None, false);
                Some(result)
            }
            Ok(None) => None,
            Err(error) => {
                crate::platform::windows::app::show_error(&format!(
                    "文字输入失败，草稿已保留：{error}"
                ));
                Some(LRESULT(0))
            }
        }
    }
}

fn start_text_rotation(hwnd: HWND, pointer: *mut State, p: PixelPoint) -> Result<()> {
    finish_text(hwnd, pointer)?;
    // SAFETY: this UI-thread callback owns the live State. End the borrow before SetCapture.
    unsafe {
        let started = {
            let state = &mut *pointer;
            state.keyboard_focus = false;
            if let Some(index) = state.editor.selected {
                state
                    .editor
                    .begin_at(state.document_point(p), Some(ObjectHit::Rotate(index)))
                    .map_err(|message| Error::new(E_FAIL, message))?
            } else {
                false
            }
        };
        if started {
            SetCapture(hwnd);
        }
    }
    Ok(())
}

fn start_text(hwnd: HWND, pointer: *mut State, index: Option<usize>) -> Result<()> {
    // SAFETY: caller owns the live State. Open the service after releasing the borrow.
    let (index, origin, content, size, style, wrap_width, angle, desktop, area) = unsafe {
        let state = &mut *pointer;
        if state.text_input.is_some() {
            return Ok(());
        }
        state.editor.cancel();
        let area = state
            .selection
            .rect
            .ok_or_else(|| Error::new(E_FAIL, "请先选择截图范围"))?;
        let desktop = state.canvas.window_bounds();
        let (origin, content, size, style, wrap_width, angle) = if let Some(index) = index {
            let object = &state.editor.objects()[index];
            let Shape::Text {
                bounds,
                content,
                size,
                wrap_width,
                angle,
            } = &object.shape
            else {
                return Ok(());
            };
            (
                PixelPoint {
                    x: bounds.left,
                    y: bounds.top,
                },
                content.clone(),
                *size,
                object.style,
                *wrap_width,
                *angle,
            )
        } else {
            let size = f32::from(state.editor.text_size);
            let point = state.document_point(state.pointer);
            let origin = PixelPoint {
                x: point
                    .x
                    .clamp(area.left, area.right.saturating_sub(8).max(area.left)),
                y: point.y.clamp(
                    area.top,
                    area.bottom
                        .saturating_sub((size * 1.3).ceil() as i32)
                        .max(area.top),
                ),
            };
            (
                origin,
                String::new(),
                size,
                state.editor.styles[3],
                area.right.saturating_sub(origin.x) as f32,
                0.,
            )
        };
        if let Some(document) = &state.long_document {
            let view = document.view;
            state.draft_anchor = Some((view.to_screen(origin), origin));
            (
                index,
                view.to_screen(origin),
                content,
                size * view.scale,
                style,
                wrap_width * view.scale,
                angle,
                desktop,
                view.canvas,
            )
        } else {
            (
                index, origin, content, size, style, wrap_width, angle, desktop, area,
            )
        }
    };
    let input = TextInput::open(
        hwnd,
        TextStart {
            index,
            origin,
            desktop,
            area,
            content: &content,
            size,
            wrap_width,
            style,
            angle,
        },
    )?;
    // SAFETY: the service and preview are retained by this UI-thread window.
    unsafe {
        (*pointer).editor.selected = index;
        (*pointer).text_input = Some(input);
    }
    Ok(())
}
fn finish_text(hwnd: HWND, pointer: *mut State) -> Result<()> {
    // SAFETY: UI thread takes ownership before native calls, so EDIT messages cannot alias a State borrow.
    let input = unsafe { (*pointer).text_input.take() };
    let Some(mut input) = input else {
        return Ok(());
    };
    let result = (|| {
        let object = prepare_text_annotation(pointer, &mut input)?;
        // SAFETY: synchronous DirectWrite calls do not dispatch window messages; parent State is live.
        unsafe {
            (*pointer)
                .editor
                .commit_text(input.index, object)
                .map_err(|message| Error::new(E_FAIL, message))
        }
    })();
    match result {
        Ok(()) => {
            drop(input); // SAFETY: borrow ended before focus can cause callbacks.
            unsafe {
                let _ = SetFocus(Some(hwnd));
            }
            Ok(())
        }
        Err(error) => {
            // SAFETY: restore the still-owned input; failure must retain the user's draft.
            unsafe {
                (*pointer).text_input = Some(input);
            }
            Err(error)
        }
    }
}

fn prepare_text_annotation(
    pointer: *mut State,
    input: &mut TextInput,
) -> Result<crate::core::annotation::Object> {
    input.complete_composition()?;
    input.set_size(input.requested_size())?;
    let content = input.content()?;
    // SAFETY: callers own the live UI-thread state and temporarily took its TextInput.
    let state = unsafe { &*pointer };
    let scale = state.document_scale();
    let origin = state
        .draft_anchor
        .filter(|_| state.long_document.is_some())
        .map_or(input.origin, |(screen, original)| PixelPoint {
            x: original.x + ((input.origin.x - screen.x) as f32 / scale).round() as i32,
            y: original.y + ((input.origin.y - screen.y) as f32 / scale).round() as i32,
        });
    let center = if input.angle != 0. {
        input
            .index
            .and_then(|i| state.editor.objects().get(i))
            .map(|object| {
                let old = object.bounds();
                let (cx, cy) = text_center(old);
                (
                    cx + f64::from(origin.x) - f64::from(old.left),
                    cy + f64::from(origin.y) - f64::from(old.top),
                )
            })
    } else {
        None
    };
    state.canvas.text_object(
        origin,
        content,
        input.size / scale,
        input.wrap_width / scale,
        input.style,
        (input.angle, center),
    )
}

fn save_snapshot(pointer: *mut State) -> Result<Editor> {
    // SAFETY: the output dispatcher owns the live state. Move the input out before
    // native calls, and restore it so a failed save can resume editing the draft.
    unsafe {
        let mut snapshot = (*pointer).editor.snapshot();
        if let Some(mut input) = (*pointer).text_input.take() {
            let result = prepare_text_annotation(pointer, &mut input).and_then(|object| {
                snapshot
                    .commit_text(input.index, object)
                    .map_err(|message| Error::new(E_FAIL, message))
            });
            (*pointer).text_input = Some(input);
            result?;
        }
        Ok(snapshot)
    }
}
fn restyle_text(
    state: &mut State,
    style: crate::core::annotation::Style,
) -> std::result::Result<(), &'static str> {
    state.editor.styles[3] = style;
    if let Some(index) = state.editor.selected {
        if let Some(object) = state.editor.objects().get(index) {
            if let Shape::Text {
                bounds,
                content,
                size,
                wrap_width,
                angle,
            } = &object.shape
            {
                let object = state
                    .canvas
                    .text_object(
                        PixelPoint {
                            x: bounds.left,
                            y: bounds.top,
                        },
                        content.clone(),
                        *size,
                        *wrap_width,
                        style,
                        (*angle, (*angle != 0.).then(|| text_center(*bounds))),
                    )
                    .map_err(|_| "无法更新文字布局，原文字已保留")?;
                state.editor.commit_text(Some(index), object)?;
            }
        }
    }
    Ok(())
}

fn show_picker_notice(hwnd: HWND, pointer: *mut State, notice: PickerNotice) {
    // SAFETY: the UI dispatcher owns the live state and timer on this window.
    unsafe {
        (*pointer).picker_notice = Some(notice);
        let _ = KillTimer(Some(hwnd), PICKER_NOTICE_TIMER);
        if notice != PickerNotice::Copying {
            let _ = SetTimer(Some(hwnd), PICKER_NOTICE_TIMER, 1800, None);
        }
        let _ = InvalidateRect(Some(hwnd), None, false);
    }
}

fn begin_color_copy(hwnd: HWND, pointer: *mut State, text: String) {
    // SAFETY: the dispatcher owns the state and its job slot. The worker receives
    // owned text and the HWND value, with cancellation tied to the job lifetime.
    unsafe {
        if (*pointer).output.is_some() {
            if (*pointer).picker_notice != Some(PickerNotice::Copying) {
                show_picker_notice(hwnd, pointer, PickerNotice::Failed);
            }
            return;
        }
        if SetTimer(Some(hwnd), OUTPUT_TIMER, 20, None) == 0 {
            show_picker_notice(hwnd, pointer, PickerNotice::Failed);
            return;
        }
        match crate::platform::windows::output::start_color_copy(text, hwnd.0 as usize) {
            Ok(job) => {
                (*pointer).output = Some(job);
                show_picker_notice(hwnd, pointer, PickerNotice::Copying);
            }
            Err(_) => {
                let _ = KillTimer(Some(hwnd), OUTPUT_TIMER);
                show_picker_notice(hwnd, pointer, PickerNotice::Failed);
            }
        }
    }
}

fn begin_output(hwnd: HWND, pointer: *mut State) -> Result<()> {
    // SAFETY: UI dispatch owns this live state; no borrow is held across dialog, capture release or native callbacks.
    let (kind, lifetime) = unsafe {
        let state = &mut *pointer;
        if state.busy {
            return Ok(());
        }
        let Some(kind) = state.pending_output.take() else {
            return Ok(());
        };
        if state.output.is_some() {
            return Err(Error::new(E_FAIL, "正在复制颜色，请稍后重试"));
        }
        (kind, state.lifetime.clone())
    };
    if kind != 8 {
        finish_text(hwnd, pointer)?;
    }
    // SAFETY: the state borrow ends before ReleaseCapture can reenter the message pump.
    unsafe {
        {
            let state = &mut *pointer;
            if state.selection.rect.is_none() {
                return Err(Error::new(E_FAIL, "请先选择截图范围"));
            }
            state.editor.finish(state.document_point(state.pointer));
            if state.long_document.is_none() {
                state.selection.finish(state.pointer, state.pressed_window);
            }
            state.busy = true;
        }
        let _ = ReleaseCapture();
    }
    let destination = if kind == 8 {
        let result = crate::platform::windows::output::save_dialog(hwnd);
        if lifetime.get() != Some(hwnd) {
            return Ok(());
        }
        match result {
            Ok(Some(target)) => crate::platform::windows::output::Destination::File(target),
            Ok(None) => {
                // SAFETY: lifetime above confirms the same live window.
                unsafe {
                    (*pointer).busy = false;
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }
                return Ok(());
            }
            Err(e) => {
                // SAFETY: same live window; return to editing on dialog failure.
                unsafe {
                    (*pointer).busy = false;
                }
                return Err(e);
            }
        }
    } else if kind == 7 {
        crate::platform::windows::output::Destination::Pin
    } else {
        crate::platform::windows::output::Destination::Clipboard
    };
    // SAFETY: timer posts only to this live UI window; snapshot owns geometry, Arc shares immutable pixels without copying the desktop.
    unsafe {
        let snapshot = if kind == 8 {
            match save_snapshot(pointer) {
                Ok(snapshot) => snapshot,
                Err(error) => {
                    (*pointer).busy = false;
                    let _ = InvalidateRect(Some(hwnd), None, false);
                    return Err(error);
                }
            }
        } else {
            (*pointer).editor.snapshot()
        };
        if SetTimer(Some(hwnd), OUTPUT_TIMER, 20, None) == 0 {
            (*pointer).busy = false;
            return Err(Error::new(E_FAIL, "无法启动输出检查，请重试"));
        }
        let state = &mut *pointer;
        let rect = state
            .selection
            .rect
            .ok_or_else(|| Error::new(E_FAIL, "选区已失效"))?;
        match crate::platform::windows::output::start(
            state.canvas.source(),
            rect,
            snapshot,
            state.corner_radius,
            hwnd.0 as usize,
            destination,
        ) {
            Ok(job) => state.output = Some(job),
            Err(e) => {
                state.busy = false;
                let _ = KillTimer(Some(hwnd), OUTPUT_TIMER);
                return Err(e);
            }
        }
        let _ = InvalidateRect(Some(hwnd), None, false);
    }
    Ok(())
}

#[cfg(feature = "diagnostics")]
pub(in crate::platform::windows) fn performance_display(hwnd: HWND) -> Result<String> {
    // SAFETY: the owning App provided this live UI-thread Preview; no window calls or callbacks while reading.
    unsafe {
        let p = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *const State;
        if p.is_null() {
            return Err(Error::new(E_FAIL, "画布已关闭"));
        }
        Ok(format!(
            "Desktop: {:?}\nDisplays: {:#?}\n",
            (*p).canvas.bounds(),
            (*p).screens
        ))
    }
}

/// Drives the ordinary cancel / asynchronous composition-to-pin path in explicit performance probes.
#[cfg(feature = "diagnostics")]
pub(in crate::platform::windows) fn performance_finish(hwnd: HWND, pin: bool) -> Result<()> {
    // SAFETY: the diagnostic UI thread receives this live Preview HWND from its owning App.
    unsafe {
        let pointer = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut State;
        if pointer.is_null() {
            return Err(Error::new(E_FAIL, "性能采样画布已关闭"));
        }
        if pin {
            (*pointer).selection.rect = Some((*pointer).canvas.bounds());
            let (_, editor) = crate::platform::windows::output::composition::fixture()?;
            (*pointer).editor = editor;
            (*pointer).pending_output = Some(7);
            begin_output(hwnd, pointer)
        } else {
            SendMessageW(hwnd, WM_KEYDOWN, Some(WPARAM(VK_ESCAPE.0 as usize)), None);
            Ok(())
        }
    }
}

#[cfg(test)]
mod acceptance_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::platform::windows::{app::tests::take_ui_errors, output, output::composition};
    use std::{
        sync::{Arc, atomic::AtomicBool},
        time::{Duration, Instant},
    };
    use windows::Win32::System::DataExchange::*;
    fn pump_until_done(preview: &Preview) {
        let deadline = Instant::now() + Duration::from_secs(6);
        while preview.is_open() && Instant::now() < deadline {
            // SAFETY: test thread owns this hidden window and its message queue.
            unsafe {
                let hwnd = preview.0.get().unwrap();
                let p = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut State;
                if !(*p).busy {
                    return;
                }
                let mut msg = MSG::default();
                while PeekMessageW(&mut msg, None, 0, 0, PM_REMOVE).as_bool() {
                    let _ = TranslateMessage(&msg);
                    DispatchMessageW(&msg);
                }
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        if preview.is_open() {
            // SAFETY: same checked hidden window is owned by the test.
            unsafe {
                let p = GetWindowLongPtrW(preview.0.get().unwrap(), GWLP_USERDATA) as *mut State;
                assert!(!(*p).busy, "output did not finish");
            }
        }
    }
    fn setup() -> (Preview, *mut State) {
        let (image, editor) = composition::fixture().unwrap();
        let bounds = image.bounds();
        let preview = Preview::open_inner(
            CaptureResult {
                image,
                #[cfg(feature = "diagnostics")]
                elapsed: Duration::ZERO,
                screens: Vec::new(),
                windows: Vec::new(),
            },
            false,
        )
        .unwrap();
        // SAFETY: test owns the hidden HWND and initializes its editor synchronously without a modal loop.
        unsafe {
            let p = GetWindowLongPtrW(preview.0.get().unwrap(), GWLP_USERDATA) as *mut State;
            (*p).selection.rect = Some(bounds);
            (*p).editor = editor;
            (preview, p)
        }
    }
    #[test]
    fn parameter_controls_route_native_input_and_render_exact_pixels() {
        use crate::platform::windows::{
            settings::config_store::Disk,
            settings::preferences::{self, SaveStatus},
        };
        use std::os::windows::fs::OpenOptionsExt;

        fn wait_status() -> SaveStatus {
            let deadline = Instant::now() + Duration::from_secs(3);
            loop {
                preferences::poll();
                let status = preferences::status();
                if !matches!(status, SaveStatus::Saving) {
                    return status;
                }
                assert!(Instant::now() < deadline, "stroke settings save timed out");
                std::thread::sleep(Duration::from_millis(5));
            }
        }
        crate::platform::windows::app::tests::graphics_runtime();
        let _com = composition::Apartment::enter().unwrap();
        let path =
            std::env::temp_dir().join(format!("kiki-stroke-test-{}.ini", std::process::id()));
        std::fs::write(&path, "version=1\nstroke_width=8\nfirst_tip_seen=true\n").unwrap();
        // SAFETY: all HWNDs and messages are local to this test thread; only its own config
        // file is locked, and no borrow of Preview state crosses a window call.
        unsafe {
            register(GetModuleHandleW(None).unwrap().into()).unwrap();
            let (preview, p) = setup();
            let hwnd = preview.hwnd().unwrap();
            let (guard, warning) = preferences::initialize_at(hwnd, path.clone()).unwrap();
            assert!(warning.is_none());
            assert!(matches!(wait_status(), SaveStatus::Saved));
            assert_eq!(Disk::load(path.clone()).config.stroke_widths, [8; 3]);
            let original = std::fs::read(&path).unwrap();
            let lock = std::fs::OpenOptions::new()
                .read(true)
                .share_mode(0)
                .open(&path)
                .unwrap();

            let selection = (*p).selection.rect.unwrap();
            let point = |x, y| PixelPoint {
                x: selection.left + x,
                y: selection.top + y,
            };
            let wheel = |amount: i16| {
                SendMessageW(
                    hwnd,
                    WM_MOUSEWHEEL,
                    Some(WPARAM(usize::from(amount as u16) << 16)),
                    None,
                );
            };
            (*p).editor = Editor::default();
            for (tool, y, steps, width) in [
                (Tool::Rectangle, 50, 11, 14.),
                (Tool::Arrow, 160, 19, 22.),
                (Tool::Pen, 260, 15, 18.),
            ] {
                (*p).activate(tool_button(tool));
                (*p).editor.begin_at(point(40, y), None).unwrap();
                (*p).editor.update(point(150, y));
                wheel(60);
                assert_eq!((*p).editor.style().width, 3.);
                wheel(60);
                wheel(120 * (steps - 1));
                (*p).editor
                    .finish(point(390, if tool == Tool::Rectangle { y + 60 } else { y }));
                assert_eq!((*p).editor.style().width, width);
            }
            assert_eq!(preferences::current().stroke_widths, [14, 22, 18]);
            assert!(matches!(wait_status(), SaveStatus::Failed(_)));
            assert!((*p).parameter_message().unwrap().contains("保存失败"));
            drop(lock);
            assert_eq!(std::fs::read(&path).unwrap(), original);

            for _ in 0..100 {
                wheel(120);
                wheel(-120);
            }
            wheel(120);
            wheel(120);
            SendMessageW(hwnd, WM_TIMER, Some(WPARAM(PARAMETER_TIMER)), None);
            assert_eq!((*p).editor.style().width, 20.);
            (*p).editor.undo();
            assert_eq!((*p).editor.style().width, 18.);
            assert_eq!(preferences::current().stroke_widths, [14, 22, 20]);
            (*p).editor.redo();
            assert_eq!((*p).editor.style().width, 20.);
            (*p).editor.undo();
            open_parameter_edit(hwnd, p).unwrap();
            let edit = (*p).parameter_edit.as_ref().unwrap().hwnd;
            SetWindowTextW(edit, w!("65")).unwrap();
            SendMessageW(edit, WM_KEYDOWN, Some(WPARAM(13)), None);
            assert!((*p).parameter_edit.is_none());
            assert!((*p).parameter_message().unwrap().contains("1–64"));
            assert_eq!((*p).editor.style().width, 18.);
            assert!(matches!(wait_status(), SaveStatus::Saved));
            assert_eq!(Disk::load(path.clone()).config.stroke_widths, [14, 22, 20]);

            let image =
                composition::render(&(*p).canvas.source(), selection, &(*p).editor, 0).unwrap();
            let stride = image.stride() as usize;
            let measure = |center: usize| {
                (center - 20..center + 20)
                    .filter(|y| {
                        let offset = y * stride + 130 * 4;
                        image.pixels()[offset..offset + 4] == [64, 59, 255, 255]
                    })
                    .count()
            };
            assert_eq!([measure(50), measure(160), measure(260)], [14, 22, 18]);
            drop(guard);
            std::fs::remove_file(path).unwrap();
        }
    }
    #[test]
    fn text_size_wheel_reflows_rotated_annotations_and_retains_the_draft() {
        use crate::platform::windows::{settings::config_store::Disk, settings::preferences};

        crate::platform::windows::app::tests::graphics_runtime();
        let _com = composition::Apartment::enter().unwrap();
        let path =
            std::env::temp_dir().join(format!("kiki-text-size-test-{}.ini", std::process::id()));
        std::fs::write(&path, "version=2\ntext_size=24\npen_width=11\n").unwrap();
        // SAFETY: this test owns the hidden preview and its isolated config on this thread.
        unsafe {
            register(GetModuleHandleW(None).unwrap().into()).unwrap();
            let (preview, p) = setup();
            let hwnd = preview.hwnd().unwrap();
            let (guard, warning) = preferences::initialize_at(hwnd, path.clone()).unwrap();
            assert!(warning.is_none());
            (*p).activate(tool_button(Tool::Text));
            let index = (*p)
                .editor
                .objects()
                .iter()
                .position(|object| object.matches_tool(Tool::Text))
                .unwrap();
            (*p).editor.selected = Some(index);
            let original = (*p).editor.objects()[index].clone();
            let (cx, cy) = text_center(original.bounds());
            let wheel = |delta: i16| {
                SendMessageW(
                    hwnd,
                    WM_MOUSEWHEEL,
                    Some(WPARAM(usize::from(delta as u16) << 16)),
                    None,
                );
            };
            assert_eq!((*p).parameter().unwrap().1, 30);
            assert_eq!(preferences::current().text_size, 24);
            let mut samples = Vec::new();
            for _ in 0..30 {
                let started = Instant::now();
                wheel(120);
                samples.push(started.elapsed().as_micros());
            }
            samples.sort_unstable();
            println!(
                "F03 committed text wheel us: samples={samples:?}, p50={}, p95={}, max={}",
                samples[14], samples[28], samples[29]
            );
            SendMessageW(hwnd, WM_TIMER, Some(WPARAM(PARAMETER_TIMER)), None);
            let resized = (*p).editor.objects()[index].clone();
            let Shape::Text {
                size,
                angle,
                ref content,
                ..
            } = resized.shape
            else {
                panic!("expected text")
            };
            assert_eq!(size, 60.);
            assert_eq!(angle, 0.41);
            assert!(content.contains("中文标注\n第二行"));
            let (next_x, next_y) = text_center(resized.bounds());
            assert!((next_x - cx).abs() <= 0.5 && (next_y - cy).abs() <= 0.5);
            (*p).editor.undo();
            assert_eq!((*p).editor.objects()[index], original);
            assert_eq!(preferences::current().text_size, 60);
            (*p).editor.redo();
            assert_eq!((*p).editor.objects()[index], resized);

            start_text(hwnd, p, Some(index)).unwrap();
            SendMessageW(hwnd, WM_IME_STARTCOMPOSITION, None, None);
            wheel(120);
            assert!((*p).text_input.as_ref().unwrap().composing());
            assert_eq!((*p).text_input.as_ref().unwrap().size, 60.);
            assert_eq!((*p).parameter().unwrap().1, 61);
            open_parameter_edit(hwnd, p).unwrap();
            assert!(
                (*p).parameter_edit.is_none(),
                "numeric focus must not interrupt IME"
            );
            SendMessageW(hwnd, WM_IME_ENDCOMPOSITION, None, None);
            assert_eq!((*p).text_input.as_ref().unwrap().size, 61.);
            assert_eq!((*p).text_input.as_ref().unwrap().angle, 0.41);
            // The synthetic IME start replaces any native selection. Reopen the original
            // draft to exercise exact-value entry and commit with its full original content.
            SendMessageW(hwnd, WM_KEYDOWN, Some(WPARAM(27)), None);
            start_text(hwnd, p, Some(index)).unwrap();
            open_parameter_edit(hwnd, p).unwrap();
            let edit = (*p).parameter_edit.as_ref().unwrap().hwnd;
            SetWindowTextW(edit, w!("76")).unwrap();
            SendMessageW(edit, WM_KEYDOWN, Some(WPARAM(13)), None);
            let draft = (*p).text_input.as_ref().unwrap();
            assert_eq!(draft.size, 76.);
            assert_eq!(draft.content().unwrap(), *content);
            assert_eq!(draft.angle, 0.41);
            finish_text(hwnd, p).unwrap();
            let selection = (*p).selection.rect.unwrap();
            let output =
                composition::render(&(*p).canvas.source(), selection, &(*p).editor, 0).unwrap();
            let png = crate::platform::windows::output::encode::encode_png(&output).unwrap();
            assert_eq!(&png[..8], b"\x89PNG\r\n\x1a\n");
            let object = &(*p).editor.objects()[index];
            assert!(matches!(
                object.shape,
                Shape::Text {
                    size: 76.,
                    angle: 0.41,
                    ..
                }
            ));
            let (final_x, final_y) = text_center(object.bounds());
            assert!((final_x - next_x).abs() <= 0.5 && (final_y - next_y).abs() <= 0.5);
            drop(guard);
            let saved = Disk::load(path.clone()).config;
            assert_eq!(saved.text_size, 76);
            assert_eq!(saved.stroke_widths, [3, 3, 11]);
            std::fs::remove_file(path).unwrap();
        }
    }
    #[test]
    fn reset_capture_defaults_preserves_active_editor_and_seeds_next_preview() {
        use crate::core::config::{Config, Key, OutputFormat, Theme};
        use crate::platform::windows::{
            settings::config_store::Disk,
            settings::preferences::{self, SaveStatus},
        };

        crate::platform::windows::app::tests::graphics_runtime();
        let _com = composition::Apartment::enter().unwrap();
        let path = std::env::temp_dir().join(format!("kiki-reset-{}.ini", std::process::id()));
        let mut before = Config {
            theme: Theme::Dark,
            show_hints: false,
            first_tip_seen: true,
            color: [0, 122, 255],
            stroke_widths: [9, 12, 14],
            text_size: 47,
            corner_radius: 62,
            output_format: OutputFormat::Jpeg,
            last_directory: Some(r"C:\kiki-output".into()),
            ..Config::default()
        };
        before.hotkey.key = Key::Function(16);
        before.extra.insert("custom_option".into(), "a=b".into());
        std::fs::write(&path, before.encode().unwrap()).unwrap();
        // SAFETY: both hidden previews and their preference session belong to
        // this thread, and each editor is inspected outside window callbacks.
        unsafe {
            register(GetModuleHandleW(None).unwrap().into()).unwrap();
            let (active, p) = setup();
            let hwnd = active.hwnd().unwrap();
            let (guard, warning) = preferences::initialize_at(hwnd, path.clone()).unwrap();
            assert!(warning.is_none());
            assert!(preferences::active());
            let objects = (*p).editor.objects().to_vec();
            let index = objects
                .iter()
                .position(|o| o.matches_tool(Tool::Text))
                .unwrap();
            (*p).activate(tool_button(Tool::Text));
            start_text(hwnd, p, Some(index)).unwrap();
            let draft = (*p).text_input.as_ref().unwrap();
            let original = (draft.content().unwrap(), draft.size, draft.angle);

            preferences::reset_capture_defaults().unwrap();
            let defaults = Config::default();
            let expected = Config {
                theme: before.theme,
                hotkey: before.hotkey,
                first_tip_seen: before.first_tip_seen,
                last_directory: before.last_directory,
                extra: before.extra,
                ..defaults.clone()
            };
            assert_eq!(preferences::current(), expected);
            assert!(preferences::active());
            assert_eq!((*p).editor.objects(), objects);
            let draft = (*p).text_input.as_ref().unwrap();
            assert_eq!(
                (draft.content().unwrap(), draft.size, draft.angle),
                original
            );
            let deadline = Instant::now() + Duration::from_secs(3);
            while matches!(preferences::status(), SaveStatus::Saving) {
                assert!(Instant::now() < deadline, "reset was not persisted");
                preferences::poll();
                std::thread::sleep(Duration::from_millis(5));
            }
            assert!(matches!(preferences::status(), SaveStatus::Saved));
            let saved_at = std::fs::metadata(&path).unwrap().modified().unwrap();
            for _ in 0..2 {
                preferences::reset_capture_defaults().unwrap();
                assert!(matches!(preferences::status(), SaveStatus::Saved));
            }
            drop(guard);
            assert_eq!(
                std::fs::metadata(&path).unwrap().modified().unwrap(),
                saved_at
            );
            assert_eq!(Disk::load(path.clone()).config, expected);

            let (reopened, warning) = preferences::initialize_at(hwnd, path.clone()).unwrap();
            assert!(warning.is_none());
            assert_eq!(preferences::current(), expected);
            assert!(preferences::active());

            let (image, _) = composition::fixture().unwrap();
            let next = Preview::open_inner(
                CaptureResult {
                    image,
                    #[cfg(feature = "diagnostics")]
                    elapsed: Duration::ZERO,
                    screens: Vec::new(),
                    windows: Vec::new(),
                },
                false,
            )
            .unwrap();
            let next_state = GetWindowLongPtrW(next.hwnd().unwrap(), GWLP_USERDATA) as *const State;
            for (style, width) in (*next_state)
                .editor
                .styles
                .iter()
                .zip(defaults.stroke_widths)
            {
                assert_eq!(style.width, f32::from(width));
                assert_eq!(style.color, defaults.color);
            }
            assert_eq!((*next_state).editor.text_size, defaults.text_size);
            assert_eq!((*next_state).corner_radius, defaults.corner_radius);
            drop(next);
            drop(reopened);
        }
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn hiding_active_text_falls_back_and_keeps_draft_objects_and_visible_focus() {
        use crate::core::config::{Config, Key};

        crate::platform::windows::app::tests::graphics_runtime();
        let _com = composition::Apartment::enter().unwrap();
        let path =
            std::env::temp_dir().join(format!("kiki-tool-visibility-{}.ini", std::process::id()));
        let mut config = Config::default();
        config.hotkey.key = Key::Function(15);
        config.stroke_widths = [9, 12, 14];
        std::fs::write(&path, config.encode().unwrap()).unwrap();
        // SAFETY: all messages target the test's own hidden native preview on this thread.
        unsafe {
            register(GetModuleHandleW(None).unwrap().into()).unwrap();
            let (preview, pointer) = setup();
            let hwnd = preview.hwnd().unwrap();
            let (guard, warning) =
                crate::platform::windows::settings::preferences::initialize_at(hwnd, path.clone())
                    .unwrap();
            assert!(warning.is_none());
            let state = &mut *pointer;
            let original = state.editor.objects().to_vec();
            let text = original
                .iter()
                .position(|o| o.matches_tool(Tool::Text))
                .unwrap();
            state.activate(tool_button(Tool::Text));
            state.focus = tool_button(Tool::Text);
            state.keyboard_focus = true;
            start_text(hwnd, pointer, Some(text)).unwrap();
            let draft = (*pointer).text_input.as_ref().unwrap();
            let content = draft.content().unwrap();
            assert!(content.contains("中文标注"));
            let size = draft.size;
            let angle = draft.angle;

            config.capture_tools = [false, true, true, false, false, false, false, false];
            crate::platform::windows::settings::preferences::update(config.clone()).unwrap();
            let mut message = MSG::default();
            let changed = crate::platform::windows::settings::preferences::CHANGED;
            assert!(PeekMessageW(&mut message, Some(hwnd), changed, changed, PM_REMOVE).as_bool());
            DispatchMessageW(&message);

            let state = &mut *pointer;
            assert_eq!(state.editor.tool, Tool::Select);
            assert_eq!(state.focus, 2);
            assert_eq!(state.editor.objects(), original);
            assert!(state.layout().unwrap().parameters.is_none());
            let draft = state.text_input.as_ref().unwrap();
            assert_eq!(
                (draft.content().unwrap(), draft.size, draft.angle),
                (content, size, angle)
            );
            assert!(!state.activate(tool_button(Tool::Text)));
            assert!(!state.activate(tool_button(Tool::Rectangle)));
            assert_eq!(state.editor.tool, Tool::Select);
            // End the existing draft before exercising toolbar keyboard navigation.
            (*pointer).text_input = None;
            for expected in [3, capture_toolbar::UNDO, 7, 8, capture_toolbar::COPY, 10, 2] {
                SendMessageW(hwnd, WM_KEYDOWN, Some(WPARAM(9)), None);
                assert_eq!((*pointer).focus, expected);
            }
            (*pointer).advance_focus(true);
            assert_eq!((*pointer).focus, 10);
            assert_eq!(
                crate::platform::windows::settings::preferences::current().stroke_widths,
                [9, 12, 14]
            );

            config.capture_tools = crate::core::config::DEFAULT_CAPTURE_TOOLS;
            crate::platform::windows::settings::preferences::update(config.clone()).unwrap();
            SendMessageW(hwnd, changed, None, None);
            (*pointer).activate(tool_button(Tool::Text));
            assert_eq!((*pointer).editor.tool, Tool::Text);
            assert_eq!((*pointer).editor.objects(), original);
            drop(guard);
            assert_eq!(
                crate::platform::windows::settings::config_store::Disk::load(path.clone()).config,
                config
            );
        }
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn selection_edges_win_over_annotation_handles_and_space_moves_selection() {
        crate::platform::windows::app::tests::graphics_runtime();
        let _com = composition::Apartment::enter().unwrap();
        // SAFETY: the test owns the hidden preview and borrows its state only for synchronous model calls.
        unsafe {
            register(GetModuleHandleW(None).unwrap().into()).unwrap();
            let (_preview, p) = setup();
            let state = &mut *p;
            state.editor.tool = Tool::Rectangle;
            state.editor.selected = Some(0);
            let r = state.editor.objects()[0].bounds();
            let corner = PixelPoint {
                x: r.left,
                y: r.top,
            };
            let inner = PixelPoint {
                x: r.left + 50,
                y: r.top + 20,
            };
            assert!(matches!(
                state.canvas_at(corner, false, 1.),
                CanvasHit::Object(ObjectHit::Handle(0, 0))
            ));
            assert!(matches!(
                state.canvas_at(inner, false, 1.),
                CanvasHit::Blank
            ));
            assert!(matches!(
                state.canvas_at(inner, true, 1.),
                CanvasHit::MoveSelection
            ));
            state.selection.rect.as_mut().unwrap().left = r.left;
            assert!(matches!(
                state.canvas_at(corner, false, 1.),
                CanvasHit::ResizeSelection(7)
            ));
            assert!(matches!(
                state.canvas_at(corner, true, 1.),
                CanvasHit::ResizeSelection(7)
            ));
            state.activate(tool_button(Tool::Rectangle));
            assert_eq!(state.editor.tool, Tool::Select);
            assert!(matches!(
                state.canvas_at(inner, false, 1.),
                CanvasHit::MoveSelection
            ));
        }
    }
    #[test]
    fn draft_text_rotation_starts_on_first_press_and_keeps_the_text() {
        crate::platform::windows::app::tests::graphics_runtime();
        let _com = composition::Apartment::enter().unwrap();
        // SAFETY: the test owns the hidden preview on this thread, with no state borrow across native calls.
        unsafe {
            register(GetModuleHandleW(None).unwrap().into()).unwrap();
            let (preview, pointer) = setup();
            let hwnd = preview.hwnd().unwrap();
            (*pointer).editor.tool = Tool::Text;
            let start = PixelPoint { x: 20, y: 90 };
            (*pointer).pointer = start;
            start_text(hwnd, pointer, None).unwrap();
            let phrase = "文字 移动";
            for c in phrase.encode_utf16() {
                dispatch_text(hwnd, pointer, WM_CHAR, WPARAM(c as usize), LPARAM(1)).unwrap();
            }
            let desktop = (*pointer).canvas.bounds();
            let send_mouse = |msg, p: PixelPoint| {
                let x = (p.x - desktop.left) as u16;
                let y = (p.y - desktop.top) as u16;
                let packed = u32::from(x) | (u32::from(y) << 16);
                SendMessageW(hwnd, msg, Some(WPARAM(0)), Some(LPARAM(packed as isize)));
            };
            let bounds = {
                let input = (*pointer).text_input.as_ref().unwrap();
                let bounds = input.content_bounds();
                assert_eq!(input.hit_at(start, 1.5), Some(TextHit::Content));
                let border = PixelPoint {
                    x: bounds.left - 10,
                    y: start.y + 6,
                };
                assert_eq!(input.hit_at(border, 1.5), Some(TextHit::Move));
                let mut grab = crate::core::annotation::text_rotation_handle(bounds, 0., 1.5);
                grab.x += 8;
                assert_eq!(input.hit_at(grab, 1.5), Some(TextHit::Rotate));
                bounds
            };
            let border = PixelPoint {
                x: bounds.left - 6,
                y: bounds.top + 12,
            };
            let moved = PixelPoint {
                x: border.x + 25,
                y: border.y + 12,
            };
            send_mouse(WM_LBUTTONDOWN, border);
            send_mouse(WM_MOUSEMOVE, moved);
            send_mouse(WM_LBUTTONUP, moved);
            let input = (*pointer).text_input.as_ref().unwrap();
            assert_eq!(
                input.origin,
                PixelPoint {
                    x: start.x + 25,
                    y: start.y + 12
                }
            );
            assert_eq!(input.content().unwrap(), phrase);
            let mut grab = crate::core::annotation::text_rotation_handle(
                input.content_bounds(),
                0.,
                (*pointer).hit_scale(),
            );
            grab.x += 5;
            send_mouse(WM_LBUTTONDOWN, grab);
            assert!((*pointer).text_input.is_none());
            assert!((*pointer).editor.active());
            send_mouse(
                WM_LBUTTONUP,
                PixelPoint {
                    x: grab.x + 80,
                    y: grab.y + 60,
                },
            );
            let state = &mut *pointer;
            let object = state.editor.objects().last().unwrap();
            assert!(
                matches!(&object.shape, Shape::Text { content, angle, .. } if content == phrase && angle.abs() > 0.5)
            );
            state.editor.undo();
            assert!(matches!(&state.editor.objects().last().unwrap().shape,
                Shape::Text { content, angle, .. } if content == phrase && *angle == 0.));
        }
    }
    #[test]
    fn real_output_failures_preserve_editing_then_retry_and_cancel() {
        use crate::core::config::OutputFormat;

        crate::platform::windows::app::tests::graphics_runtime();
        let _com = composition::Apartment::enter().unwrap();
        // SAFETY: this test owns all hidden HWNDs; only genuine output calls, clipboard locks, native EDIT and window messages are exercised.
        unsafe {
            let instance = GetModuleHandleW(None).unwrap().into();
            register(instance).unwrap();
            if let Err(error) = crate::platform::windows::pinned::register(instance) {
                assert_eq!(
                    error.code(),
                    windows::core::HRESULT::from_win32(ERROR_CLASS_ALREADY_EXISTS.0)
                );
            }
            let (preview, p) = setup();
            let hwnd = preview.0.get().unwrap();
            let objects = (*p).editor.objects().to_vec();
            (*p).corner_radius = 256;
            let bounds = (*p).canvas.bounds();
            let draft = "保存失败后继续编辑";
            (*p).text_input = Some(
                TextInput::open(
                    hwnd,
                    TextStart {
                        index: None,
                        origin: PixelPoint {
                            x: bounds.left + 180,
                            y: bounds.top + 150,
                        },
                        desktop: bounds,
                        area: bounds,
                        content: draft,
                        size: 24.,
                        wrap_width: 320.,
                        style: crate::core::annotation::Style::default(),
                        angle: 0.,
                    },
                )
                .unwrap(),
            );
            let sequence = GetClipboardSequenceNumber();
            output::TEST_DIALOG.with_borrow_mut(|path| *path = Some(None));
            (*p).pending_output = Some(8);
            begin_output(hwnd, p).unwrap();
            assert!(!(*p).busy);
            assert!(preview.is_open());
            assert_eq!((*p).editor.objects(), objects);
            assert_eq!((*p).text_input.as_ref().unwrap().content().unwrap(), draft);
            let dir =
                std::env::temp_dir().join(format!("kiki-native-output-{}", std::process::id()));
            std::fs::create_dir_all(&dir).unwrap();
            let path = dir.join("只读 文件.jpeg");
            let target = output::SaveTarget::new(path.clone(), OutputFormat::Jpeg).unwrap();
            std::fs::write(&path, b"keep original").unwrap();
            let original_permissions = std::fs::metadata(&path).unwrap().permissions();
            let mut permissions = original_permissions.clone();
            permissions.set_readonly(true);
            std::fs::set_permissions(&path, permissions).unwrap();
            output::TEST_DIALOG.with_borrow_mut(|value| *value = Some(Some(target.clone())));
            (*p).pending_output = Some(8);
            begin_output(hwnd, p).unwrap();
            pump_until_done(&preview);
            assert!(preview.is_open());
            assert_eq!((*p).editor.objects(), objects);
            assert_eq!((*p).text_input.as_ref().unwrap().content().unwrap(), draft);
            assert_eq!(std::fs::read(&path).unwrap(), b"keep original");
            assert_eq!(take_ui_errors().len(), 1);
            assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
            assert_eq!(GetClipboardSequenceNumber(), sequence);
            drop((*p).text_input.take());
            // Real clipboard contention, without clearing the user's current formats.
            let locker = CreateWindowExW(
                WINDOW_EX_STYLE::default(),
                w!("STATIC"),
                w!("kiki clipboard contention test"),
                WS_POPUP,
                0,
                0,
                1,
                1,
                None,
                None,
                Some(instance),
                None,
            )
            .unwrap();
            OpenClipboard(Some(locker)).unwrap();
            (*p).capture_tools[Tool::Picker.index().unwrap()] = true;
            (*p).activate(tool_button(Tool::Picker));
            begin_color_copy(hwnd, p, "#A0CEBB".into());
            acceptance_tests::pump_until(|| (*p).output.is_none());
            assert!((*p).picker_notice == Some(PickerNotice::Failed));
            assert!(preview.is_open());
            assert_eq!((*p).editor.objects(), objects);
            assert_eq!(GetClipboardSequenceNumber(), sequence);
            let copy = (*p)
                .layout()
                .unwrap()
                .buttons()
                .find(|button| button.id == capture_toolbar::COPY)
                .unwrap()
                .bounds;
            acceptance_tests::click(
                hwnd,
                bounds,
                PixelPoint {
                    x: (copy.left + copy.right) / 2,
                    y: (copy.top + copy.bottom) / 2,
                },
            );
            assert!((*p).busy);
            pump_until_done(&preview);
            assert!(preview.is_open());
            assert_eq!((*p).editor.objects(), objects);
            assert!(take_ui_errors()[0].contains("占用"));

            (*p).focus = capture_toolbar::COPY;
            (*p).keyboard_focus = true;
            SendMessageW(hwnd, WM_KEYDOWN, Some(WPARAM(13)), None);
            assert!((*p).busy);
            pump_until_done(&preview);
            CloseClipboard().unwrap();
            DestroyWindow(locker).unwrap();
            assert!(preview.is_open());
            assert_eq!((*p).editor.objects(), objects);
            assert!(take_ui_errors()[0].contains("占用"));
            assert_eq!(GetClipboardSequenceNumber(), sequence);
            // Genuine retry after a locked target becomes writable, preserving all annotations.
            std::fs::set_permissions(&path, original_permissions).unwrap();
            use std::os::windows::fs::OpenOptionsExt;
            let locked = std::fs::OpenOptions::new()
                .read(true)
                .share_mode(0)
                .open(&path)
                .unwrap();
            output::TEST_DIALOG.with_borrow_mut(|value| *value = Some(Some(target.clone())));
            (*p).pending_output = Some(8);
            begin_output(hwnd, p).unwrap();
            pump_until_done(&preview);
            assert!(preview.is_open());
            assert_eq!(take_ui_errors().len(), 1);
            drop(locked);
            output::TEST_DIALOG.with_borrow_mut(|value| *value = Some(Some(target.clone())));
            (*p).pending_output = Some(8);
            begin_output(hwnd, p).unwrap();
            pump_until_done(&preview);
            assert!(!preview.is_open());
            assert_eq!(GetClipboardSequenceNumber(), sequence);
            let bytes = std::fs::read(&path).unwrap();
            assert_eq!(&bytes[..3], b"\xff\xd8\xff");
            assert!(take_ui_errors().is_empty());
            // A live native multi-line draft is committed before pinning; source desktop ownership is released.
            let (preview, p) = setup();
            let hwnd = preview.0.get().unwrap();
            let bounds = (*p).canvas.bounds();
            (*p).corner_radius = 256;
            (*p).text_input = Some(
                TextInput::open(
                    hwnd,
                    TextStart {
                        index: None,
                        origin: PixelPoint {
                            x: bounds.left + 40,
                            y: bounds.top + 40,
                        },
                        desktop: bounds,
                        area: bounds,
                        content: "未提交中文\n第二行",
                        size: 24.,
                        wrap_width: 320.,
                        style: crate::core::annotation::Style::default(),
                        angle: 0.,
                    },
                )
                .unwrap(),
            );
            SendMessageW(hwnd, WM_PAINT, None, None);
            assert!(
                take_ui_errors().is_empty(),
                "windowless editor must render on the real preview surface"
            );
            let source = Arc::downgrade(&(*p).canvas.source());
            (*p).pending_output = Some(7);
            begin_output(hwnd, p).unwrap();
            assert!((*p).text_input.is_none());
            assert_eq!((*p).editor.objects().len(), objects.len() + 1);
            pump_until_done(&preview);
            assert!(!preview.is_open());
            assert!(source.upgrade().is_none());
            assert_eq!(GetClipboardSequenceNumber(), sequence);
            crate::platform::windows::pinned::close_all();
            assert!(take_ui_errors().is_empty());
            // Closing a preview while its output worker is blocked cancels it; subsequent work remains possible.
            let (preview, p) = setup();
            let hwnd = preview.0.get().unwrap();
            let locker = CreateWindowExW(
                WINDOW_EX_STYLE::default(),
                w!("STATIC"),
                w!("kiki clipboard contention test"),
                WS_POPUP,
                0,
                0,
                1,
                1,
                None,
                None,
                Some(instance),
                None,
            )
            .unwrap();
            OpenClipboard(Some(locker)).unwrap();
            (*p).pending_output = Some(9);
            begin_output(hwnd, p).unwrap();
            let weak = Arc::downgrade(&(*p).canvas.source());
            drop(preview);
            CloseClipboard().unwrap();
            DestroyWindow(locker).unwrap();
            let deadline = Instant::now() + Duration::from_secs(3);
            while weak.upgrade().is_some() && Instant::now() < deadline {
                std::thread::sleep(Duration::from_millis(5));
            }
            assert!(weak.upgrade().is_none());
            let (image, editor) = composition::fixture().unwrap();
            let rendered = composition::render(&image, image.bounds(), &editor, 0).unwrap();
            output::save_atomic(&rendered, &target, &AtomicBool::new(false)).unwrap();
            assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
            std::fs::remove_file(path).unwrap();
            std::fs::remove_dir(dir).unwrap();
            crate::platform::windows::pinned::render::shutdown();
        }
    }
}
