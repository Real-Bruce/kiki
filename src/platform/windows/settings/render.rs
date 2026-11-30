//! Retained Direct2D surface and palette for the settings window.
use crate::core::{config::OutputFormat, geometry::PixelRect, selection::PixelPoint};
pub use crate::platform::windows::ui::palette::*;
use crate::platform::windows::{
    editor::toolbar::Layout,
    ui::toolbar_icons::{BarPaint, BarState, ToolbarIcons},
};
use windows::{
    Win32::{
        Foundation::RECT,
        Graphics::{
            Direct2D::{Common::*, *},
            DirectWrite::*,
            Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM,
            Gdi::HDC,
        },
    },
    core::{Result, w},
};
use windows_numerics::Vector2;

pub(super) fn toolbar_preview_layout(
    width: i32,
    height: i32,
    capture_tools: [bool; crate::core::annotation::Tool::TOOLBAR.len()],
) -> Layout {
    Layout::preview(
        PixelRect {
            left: 4,
            top: 4,
            right: width - 4,
            bottom: height - 4,
        },
        capture_tools,
    )
}

thread_local! {
    static CONTROL_SURFACE: std::cell::Cell<Option<ControlSurface>> = const { std::cell::Cell::new(None) };
}

struct ControlSurface {
    target: ID2D1DCRenderTarget,
    brush: ID2D1SolidColorBrush,
    icons: ToolbarIcons,
}

impl ControlSurface {
    fn new() -> Result<Self> {
        // SAFETY: the factory, target and brush are created and used on the settings UI thread.
        unsafe {
            let factory: ID2D1Factory = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None)?;
            let target = factory.CreateDCRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES {
                pixelFormat: D2D1_PIXEL_FORMAT {
                    format: DXGI_FORMAT_B8G8R8A8_UNORM,
                    alphaMode: D2D1_ALPHA_MODE_IGNORE,
                },
                // Win32 supplies physical pixels; the caller already scales DIP dimensions.
                dpiX: 96.,
                dpiY: 96.,
                ..Default::default()
            })?;
            target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            let brush = target.CreateSolidColorBrush(&color(0), None)?;
            let icons = ToolbarIcons::new(&factory)?;
            Ok(Self {
                target,
                brush,
                icons,
            })
        }
    }
}

/// Paint into the DC borrowed from a native child. The caller can draw GDI text after this
/// returns. A failed bind or draw discards the target so the next paint can recreate it.
pub fn paint_control<T>(
    dc: HDC,
    bounds: RECT,
    background: u32,
    draw: impl FnOnce(&ControlShapes<'_>) -> T,
) -> Option<T> {
    if bounds.left >= bounds.right || bounds.top >= bounds.bottom {
        return None;
    }
    let surface = CONTROL_SURFACE
        .take()
        .or_else(|| ControlSurface::new().ok())?;
    // SAFETY: dc remains live through EndDraw. No GDI calls or window dispatch occur during
    // the closure, which can only issue Direct2D drawing commands on this thread.
    unsafe {
        surface.target.BindDC(dc, &bounds).ok()?;
        surface.target.BeginDraw();
        surface.target.Clear(Some(&color(background)));
        let output = draw(&ControlShapes {
            surface: &surface,
            origin: [bounds.left, bounds.top],
        });
        surface.target.EndDraw(None, None).ok()?;
        CONTROL_SURFACE.set(Some(surface));
        Some(output)
    }
}

pub fn release_control_surface() {
    drop(CONTROL_SURFACE.take());
}

/// Track centers shared by native pointer mapping and drawing.
pub fn slider_endpoints(bounds: RECT, scale: f32) -> (i32, i32) {
    // The 7 DIP ring needs room at both endpoints, plus antialiasing clearance.
    let inset = ((9. * scale).round() as i32).min((bounds.right - bounds.left) / 2);
    (bounds.left + inset, bounds.right - inset)
}

pub struct ControlShapes<'a> {
    surface: &'a ControlSurface,
    origin: [i32; 2],
}

impl ControlShapes<'_> {
    pub fn parameter_slider(&self, bounds: RECT, scale: f32, fraction: f32, dark: bool) {
        let dip = |value: f32| (value * scale).round() as i32;
        let (left, right) = slider_endpoints(bounds, scale);
        let y = (bounds.top + bounds.bottom) / 2;
        let radius = dip(7.).max(1);
        let x = left + (fraction.clamp(0., 1.) * (right - left) as f32).round() as i32;
        let track = RECT {
            left,
            top: y - dip(1.),
            right,
            bottom: y + dip(2.),
        };
        self.rounded(track, dip(3.), divider(dark));
        if x > left {
            self.rounded(RECT { right: x, ..track }, dip(3.), accent(dark));
        }
        let thumb = RECT {
            left: x - radius,
            top: y - radius,
            right: x + radius,
            bottom: y + radius,
        };
        self.rounded(thumb, 2 * radius, background(dark));
        self.focus_ring(thumb, radius as f32, 1.5 * scale, accent(dark));
    }

    fn rect(&self, bounds: RECT) -> D2D_RECT_F {
        let [x, y] = self.origin;
        D2D_RECT_F {
            left: (bounds.left - x) as f32,
            top: (bounds.top - y) as f32,
            right: (bounds.right - x) as f32,
            bottom: (bounds.bottom - y) as f32,
        }
    }

    pub fn rounded(&self, bounds: RECT, diameter: i32, rgb: u32) {
        let rect = self.rect(bounds);
        let radius =
            (diameter as f32 / 2.).min((rect.right - rect.left).min(rect.bottom - rect.top) / 2.);
        if radius <= 0. {
            return;
        }
        // SAFETY: the target and brush are borrowed for the active draw, with no GDI calls.
        unsafe {
            self.surface.brush.SetColor(&color(rgb));
            self.surface.target.FillRoundedRectangle(
                &D2D1_ROUNDED_RECT {
                    rect,
                    radiusX: radius,
                    radiusY: radius,
                },
                &self.surface.brush,
            );
        }
    }

    pub fn focus_ring(&self, bounds: RECT, radius: f32, width: f32, rgb: u32) {
        let mut rect = self.rect(bounds);
        let half = width / 2.;
        rect.left += half;
        rect.top += half;
        rect.right -= half;
        rect.bottom -= half;
        if rect.right <= rect.left || rect.bottom <= rect.top {
            return;
        }
        let radius = (radius - half)
            .max(0.)
            .min((rect.right - rect.left).min(rect.bottom - rect.top) / 2.);
        // SAFETY: the brush belongs to this active target. The stroke stays within the bounds.
        unsafe {
            self.surface.brush.SetColor(&color(rgb));
            self.surface.target.DrawRoundedRectangle(
                &D2D1_ROUNDED_RECT {
                    rect,
                    radiusX: radius,
                    radiusY: radius,
                },
                &self.surface.brush,
                width,
                None,
            );
        }
    }

    pub fn toolbar_preview(
        &self,
        bounds: RECT,
        dpi: u32,
        capture_tools: [bool; crate::core::annotation::Tool::TOOLBAR.len()],
        dark: bool,
    ) {
        let rect = self.rect(bounds);
        let dip = |px: f32| (px * 96. / dpi as f32).round() as i32;
        let layout = toolbar_preview_layout(dip(rect.right), dip(rect.bottom), capture_tools);
        // SAFETY: the control owns the bound target during this paint. Restore its
        // physical-pixel coordinate system before drawing the focus ring.
        unsafe {
            self.surface.target.SetDpi(dpi as f32, dpi as f32);
            BarPaint {
                target: &self.surface.target,
                brush: &self.surface.brush,
                icons: &self.surface.icons,
                dark,
            }
            .draw(&layout, PixelPoint { x: 0, y: 0 }, BarState::default());
            self.surface.target.SetDpi(96., 96.);
        }
    }

    pub fn icon(&self, bounds: RECT, id: usize, scale: f32, rgb: u32) {
        let rect = self.rect(bounds);
        // SAFETY: retained icon geometry and brush belong to this active UI-thread target.
        unsafe {
            self.surface.brush.SetColor(&color(rgb));
            self.surface.icons.draw(
                &self.surface.target,
                &self.surface.brush,
                id,
                Vector2 {
                    X: (rect.left + rect.right) / 2.,
                    Y: (rect.top + rect.bottom) / 2.,
                },
                scale,
            );
        }
    }

    pub fn chevron_down(&self, bounds: RECT, width: f32, rgb: u32) {
        let rect = self.rect(bounds);
        let left = Vector2 {
            X: rect.left,
            Y: rect.top,
        };
        let middle = Vector2 {
            X: (rect.left + rect.right) / 2.,
            Y: rect.bottom,
        };
        let right = Vector2 {
            X: rect.right,
            Y: rect.top,
        };
        // SAFETY: the target and brush belong to the active control paint.
        unsafe {
            self.surface.brush.SetColor(&color(rgb));
            self.surface
                .target
                .DrawLine(left, middle, &self.surface.brush, width, None);
            self.surface
                .target
                .DrawLine(middle, right, &self.surface.brush, width, None);
        }
    }

    pub fn clipped(&self, bounds: RECT, draw: impl FnOnce()) {
        // SAFETY: this clip belongs to the active draw. The closure only draws within this pass.
        unsafe {
            self.surface
                .target
                .PushAxisAlignedClip(&self.rect(bounds), D2D1_ANTIALIAS_MODE_ALIASED);
            draw();
            self.surface.target.PopAxisAlignedClip();
        }
    }
}

pub fn text_factory() -> Result<IDWriteFactory> {
    // SAFETY: the shared DirectWrite factory is used on the settings UI thread.
    unsafe { DWriteCreateFactory::<IDWriteFactory>(DWRITE_FACTORY_TYPE_SHARED) }
}

pub struct Paragraph {
    layout: IDWriteTextLayout,
    pub height: i32,
}

impl Paragraph {
    pub fn new(factory: &IDWriteFactory, text: &str, size: f32, width: i32) -> Result<Self> {
        // SAFETY: DirectWrite copies the input text. The metrics buffer lives through the call.
        unsafe {
            let format = factory.CreateTextFormat(
                text_font(text),
                None,
                DWRITE_FONT_WEIGHT_NORMAL,
                DWRITE_FONT_STYLE_NORMAL,
                DWRITE_FONT_STRETCH_NORMAL,
                size,
                w!("zh-CN"),
            )?;
            let wide: Vec<_> = text.encode_utf16().collect();
            let layout = factory.CreateTextLayout(&wide, &format, width as f32, 10_000_000.)?;
            let mut metrics = DWRITE_TEXT_METRICS::default();
            layout.GetMetrics(&mut metrics)?;
            Ok(Self {
                layout,
                height: metrics.height.ceil() as i32,
            })
        }
    }
}

pub struct Canvas {
    target: ID2D1DCRenderTarget,
    brush: ID2D1SolidColorBrush,
    factory: IDWriteFactory,
}
impl Canvas {
    pub fn new(text_factory: &IDWriteFactory) -> Result<Self> {
        // SAFETY: the factory, target and brush are used exclusively on the settings UI thread.
        unsafe {
            let factory: ID2D1Factory = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None)?;
            let target = factory.CreateDCRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES {
                pixelFormat: D2D1_PIXEL_FORMAT {
                    format: DXGI_FORMAT_B8G8R8A8_UNORM,
                    alphaMode: D2D1_ALPHA_MODE_IGNORE,
                },
                ..Default::default()
            })?;
            let brush = target.CreateSolidColorBrush(&color(0), None)?;
            Ok(Self {
                target,
                brush,
                factory: text_factory.clone(),
            })
        }
    }
    /// Draw into the Win32 paint DC so the page and its native children share GDI composition.
    pub fn begin(&self, dc: HDC, bounds: &RECT, dpi: u32, dark: bool) -> Result<()> {
        // SAFETY: the caller keeps the paint DC alive until end() and binds it anew on each paint.
        unsafe {
            self.target.BindDC(dc, bounds)?;
            self.target.SetDpi(dpi as f32, dpi as f32);
            self.target.BeginDraw();
            self.target.Clear(Some(&color(sidebar(dark))));
        }
        Ok(())
    }
    pub fn end(&self) -> Result<()> {
        // SAFETY: the draw is active on this thread and its bound DC is still live.
        unsafe { self.target.EndDraw(None, None) }
    }
    pub fn fill(&self, x: f32, y: f32, w: f32, h: f32, rgb: u32) {
        // SAFETY: brush and target are owned by this active render pass.
        unsafe {
            self.brush.SetColor(&color(rgb));
            self.target.FillRectangle(
                &D2D_RECT_F {
                    left: x,
                    top: y,
                    right: x + w,
                    bottom: y + h,
                },
                &self.brush,
            );
        }
    }
    pub fn panel(&self, bounds: [f32; 4], dark: bool) {
        let [x, y, width, height] = bounds;
        let panel = D2D1_ROUNDED_RECT {
            rect: D2D_RECT_F {
                left: x,
                top: y,
                right: x + width,
                bottom: y + height,
            },
            radiusX: 12.,
            radiusY: 12.,
        };
        // SAFETY: this UI-thread render pass owns the target and its brush.
        unsafe {
            self.brush.SetColor(&color(background(dark)));
            self.target.FillRoundedRectangle(&panel, &self.brush);
            self.brush.SetColor(&color(divider(dark)));
            self.target
                .DrawRoundedRectangle(&panel, &self.brush, 1., None);
        }
    }
    pub fn corner_preview(
        &self,
        [x, y, width, height]: [f32; 4],
        configured: u16,
        format: OutputFormat,
        dark: bool,
    ) {
        let cell = 12.;
        let rows = (height / cell).ceil() as i32;
        let columns = (width / cell).ceil() as i32;
        for row in 0..rows {
            for column in 0..columns {
                self.fill(
                    x + column as f32 * cell,
                    y + row as f32 * cell,
                    cell.min(width - column as f32 * cell),
                    cell.min(height - row as f32 * cell),
                    if (row + column) % 2 == 0 {
                        divider(dark)
                    } else {
                        sidebar(dark)
                    },
                );
            }
        }
        // Fit a 768 × 512 px image inside a persistent checkerboard border.
        let image_width = (width - 24.).min((height - 24.) * 1.5).max(1.);
        let image_height = image_width * 2. / 3.;
        let x = x + (width - image_width) / 2.;
        let y = y + (height - image_height) / 2.;
        if format == OutputFormat::Jpeg {
            self.fill(x, y, image_width, image_height, 0xffffff);
        }
        let radius = f32::from(configured) * image_height / 512.;
        // SAFETY: the settings window owns the brush and target during this paint.
        unsafe {
            self.brush.SetColor(&color(accent(dark)));
            self.target.FillRoundedRectangle(
                &D2D1_ROUNDED_RECT {
                    rect: D2D_RECT_F {
                        left: x,
                        top: y,
                        right: x + image_width,
                        bottom: y + image_height,
                    },
                    radiusX: radius,
                    radiusY: radius,
                },
                &self.brush,
            );
        }
    }
    pub fn heading(&self, text: &str, x: f32, y: f32, width: f32, size: f32, rgb: u32) {
        self.write(
            text,
            [x, y, width, size * 2.5, size],
            rgb,
            DWRITE_FONT_WEIGHT_SEMI_BOLD,
            (
                DWRITE_TEXT_ALIGNMENT_LEADING,
                DWRITE_PARAGRAPH_ALIGNMENT_NEAR,
            ),
            text_font(text),
        );
    }
    /// Center a label or readout in the same row bounds used to position its control.
    pub fn row_text(&self, text: &str, bounds: [f32; 4], size: f32, rgb: u32, trailing: bool) {
        let [x, y, width, height] = bounds;
        self.write(
            text,
            [x, y, width, height, size],
            rgb,
            DWRITE_FONT_WEIGHT_NORMAL,
            (
                if trailing {
                    DWRITE_TEXT_ALIGNMENT_TRAILING
                } else {
                    DWRITE_TEXT_ALIGNMENT_LEADING
                },
                DWRITE_PARAGRAPH_ALIGNMENT_CENTER,
            ),
            text_font(text),
        );
    }
    pub fn glyph(&self, text: &str, x: f32, y: f32, rgb: u32) {
        self.write(
            text,
            [x, y, 22., 42.5, 17.],
            rgb,
            DWRITE_FONT_WEIGHT_NORMAL,
            (
                DWRITE_TEXT_ALIGNMENT_LEADING,
                DWRITE_PARAGRAPH_ALIGNMENT_NEAR,
            ),
            w!("Segoe Fluent Icons"),
        );
    }
    pub fn text(&self, text: &str, x: f32, y: f32, width: f32, size: f32, rgb: u32) {
        self.write(
            text,
            [x, y, width, size * 2.5, size],
            rgb,
            DWRITE_FONT_WEIGHT_NORMAL,
            (
                DWRITE_TEXT_ALIGNMENT_LEADING,
                DWRITE_PARAGRAPH_ALIGNMENT_NEAR,
            ),
            text_font(text),
        );
    }
    pub fn paragraph(&self, paragraph: &Paragraph, x: f32, y: f32, rgb: u32) {
        // SAFETY: the layout and brush are live throughout this settings paint pass.
        unsafe {
            self.brush.SetColor(&color(rgb));
            self.target.DrawTextLayout(
                Vector2 { X: x, Y: y },
                &paragraph.layout,
                &self.brush,
                D2D1_DRAW_TEXT_OPTIONS_NONE,
            );
        }
    }
    fn write(
        &self,
        text: &str,
        [x, y, width, height, size]: [f32; 5],
        rgb: u32,
        weight: DWRITE_FONT_WEIGHT,
        (alignment, vertical): (DWRITE_TEXT_ALIGNMENT, DWRITE_PARAGRAPH_ALIGNMENT),
        font: windows::core::PCWSTR,
    ) {
        // SAFETY: UTF-16 slice and layout rectangle live through this synchronous drawing call.
        unsafe {
            if let Ok(format) = self.factory.CreateTextFormat(
                font,
                None,
                weight,
                DWRITE_FONT_STYLE_NORMAL,
                DWRITE_FONT_STRETCH_NORMAL,
                size,
                w!("zh-CN"),
            ) {
                let _ = format.SetTextAlignment(alignment);
                let _ = format.SetParagraphAlignment(vertical);
                let wide: Vec<_> = text.encode_utf16().collect();
                self.brush.SetColor(&color(rgb));
                self.target.DrawText(
                    &wide,
                    &format,
                    &D2D_RECT_F {
                        left: x,
                        top: y,
                        right: x + width,
                        bottom: y + height,
                    },
                    &self.brush,
                    D2D1_DRAW_TEXT_OPTIONS_CLIP,
                    DWRITE_MEASURING_MODE_NATURAL,
                );
            }
        }
    }
}
fn text_font(text: &str) -> windows::core::PCWSTR {
    if text.chars().any(|c| c > '\u{2e7f}') {
        w!("Microsoft YaHei UI")
    } else {
        w!("Segoe UI")
    }
}
fn color(rgb: u32) -> D2D1_COLOR_F {
    D2D1_COLOR_F {
        r: ((rgb >> 16) & 255) as f32 / 255.,
        g: ((rgb >> 8) & 255) as f32 / 255.,
        b: (rgb & 255) as f32 / 255.,
        a: 1.,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows::Win32::Graphics::Gdi::*;

    #[test]
    fn slider_endpoint_rings_stay_inside_the_native_control() {
        // SAFETY: this test owns the memory DC and bitmap until all Direct2D draws and
        // GDI pixel reads finish; it restores the old bitmap before releasing both resources.
        unsafe {
            let dc = CreateCompatibleDC(None);
            assert!(!dc.is_invalid());
            let info = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: 600,
                    biHeight: -80,
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut bits = std::ptr::null_mut();
            let bitmap = CreateDIBSection(None, &info, DIB_RGB_COLORS, &mut bits, None, 0).unwrap();
            let old = SelectObject(dc, bitmap.into());
            let mut failures = Vec::new();
            for scale in [1_f32, 1.25, 1.5, 2.] {
                for width in [100_f32, 280.] {
                    for dark in [false, true] {
                        for fraction in [0., 0.5, 1.] {
                            let bounds = RECT {
                                right: (width * scale).round() as i32,
                                bottom: (28. * scale).round() as i32,
                                ..Default::default()
                            };
                            let bg = background(dark);
                            let bg = ((bg & 255) << 16) | (bg & 0xff00) | ((bg >> 16) & 255);
                            let drawn = paint_control(dc, bounds, background(dark), |shapes| {
                                shapes.parameter_slider(bounds, scale, fraction, dark);
                            })
                            .is_some();
                            let edges_clear = (0..bounds.bottom).all(|y| {
                                GetPixel(dc, 0, y).0 == bg
                                    && GetPixel(dc, bounds.right - 1, y).0 == bg
                            });
                            let (left, right) = slider_endpoints(bounds, scale);
                            let center = left + (fraction * (right - left) as f32).round() as i32;
                            let radius = (7. * scale).round() as i32;
                            let ring_present = [center - radius, center + radius - 1]
                                .into_iter()
                                .all(|x| GetPixel(dc, x, bounds.bottom / 2).0 != bg);
                            if !(drawn && edges_clear && ring_present) {
                                failures.push((
                                    scale,
                                    width,
                                    dark,
                                    fraction,
                                    drawn,
                                    edges_clear,
                                    ring_present,
                                ));
                            }
                        }
                    }
                }
            }
            release_control_surface();
            SelectObject(dc, old);
            let _ = DeleteObject(bitmap.into());
            let _ = DeleteDC(dc);
            assert!(
                failures.is_empty(),
                "clipped or missing slider rings: {failures:?}"
            );
        }
    }

    #[test]
    fn native_control_edges_have_blended_pixels_at_multiple_scales() {
        // SAFETY: the test owns the memory DC and bitmap for the entire render and readback.
        unsafe {
            let dc = CreateCompatibleDC(None);
            assert!(!dc.is_invalid());
            let info = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: 144,
                    biHeight: -100,
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut bits = std::ptr::null_mut();
            let bitmap = CreateDIBSection(None, &info, DIB_RGB_COLORS, &mut bits, None, 0).unwrap();
            let old = SelectObject(dc, bitmap.into());
            let bounds = RECT {
                left: 7,
                top: 9,
                right: 135,
                bottom: 92,
            };
            let mut sampled = Vec::new();
            for percent in [100, 125, 150, 200] {
                let scale = |dip: i32| (dip * percent + 50) / 100;
                let circle = RECT {
                    left: 13,
                    top: 15,
                    right: 13 + scale(22),
                    bottom: 15 + scale(22),
                };
                let frame = RECT {
                    left: 65,
                    top: 16,
                    right: 65 + scale(29),
                    bottom: 16 + scale(24),
                };
                let ok = paint_control(dc, bounds, 0xffffff, |shapes| {
                    shapes.rounded(circle, scale(22), 0x000000);
                    shapes.focus_ring(frame, scale(6) as f32, percent as f32 / 100., 0x000000);
                    // Mosaic's alternating alpha must not dim the next toolbar icon.
                    shapes.surface.brush.SetOpacity(0.63);
                    shapes.icon(
                        RECT {
                            left: 100,
                            top: 55,
                            right: 124,
                            bottom: 79,
                        },
                        crate::platform::windows::editor::toolbar::MOSAIC,
                        percent as f32 / 100.,
                        0x365f56,
                    );
                    assert_eq!(shapes.surface.brush.GetOpacity(), 0.63);
                    shapes.surface.brush.SetOpacity(1.);
                })
                .is_some();
                // Sample the corners rather than text or filled centers. Binary GDI masks
                // would yield only black and white for the same shapes.
                let corner_has_blend = |r: RECT| {
                    (r.top..r.top + scale(6)).any(|y| {
                        (r.left..r.left + scale(6)).any(|x| {
                            let pixel = GetPixel(dc, x, y).0;
                            pixel > 0 && pixel < 0x00ffffff
                        })
                    })
                };
                sampled.push((
                    percent,
                    ok,
                    GetPixel(dc, circle.left, circle.top).0,
                    GetPixel(dc, circle.left + scale(11), circle.top + scale(11)).0,
                    corner_has_blend(circle),
                    corner_has_blend(frame),
                ));
            }
            release_control_surface();
            SelectObject(dc, old);
            let _ = DeleteObject(bitmap.into());
            let _ = DeleteDC(dc);
            for (percent, drawn, corner, center, circle_blend, frame_blend) in sampled {
                assert!(
                    drawn && corner == 0xffffff && center == 0,
                    "{percent}%: circle placement"
                );
                assert!(
                    circle_blend && frame_blend,
                    "{percent}%: antialiased circle and outline"
                );
            }
        }
    }
}
