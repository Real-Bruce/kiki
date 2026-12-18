use crate::{
    core::{
        geometry::PixelRect,
        image::{Image, arc_pixel_area},
    },
    platform::windows::ui::palette,
};
use windows::Win32::Graphics::Direct2D::{
    Common::D2D_RECT_F, D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR, ID2D1Bitmap,
    ID2D1RenderTarget,
};

const HALF_STROKE: f64 = 0.75;
pub(super) const SHADE_OPACITY: f64 = 0.5;

/// A single premultiplied overlay for the shade and the rounded selection outline.
/// The bitmap has a one-pixel gutter for the part of the stroke outside the selection.
#[derive(Clone, Copy, PartialEq)]
pub(super) struct RoundedFrame {
    radius: f32,
    width: u32,
    height: u32,
    dark: bool,
}

impl RoundedFrame {
    pub(super) fn new(width: u32, height: u32, radius: f32, dark: bool) -> Self {
        // A single straight pixel between the corner tiles can be stretched.
        let limit = 2 * radius.ceil() as u32 + 1;
        Self {
            radius,
            width: width.min(limit),
            height: height.min(limit),
            dark,
        }
    }

    pub(super) fn raster(self) -> Result<Image, String> {
        let mut image = Image::new(PixelRect {
            left: 0,
            top: 0,
            right: self.width as i32 + 2,
            bottom: self.height as i32 + 2,
        })?;
        let shade = channels(palette::foreground(false));
        let accent = channels(palette::accent(self.dark));
        let stride = image.stride() as usize;
        let px_width = self.width as usize + 2;
        let px_height = self.height as usize + 2;
        for row in 0..px_height.div_ceil(2) {
            for col in 0..px_width.div_ceil(2) {
                let x = col as f64 - 1.;
                let y = row as f64 - 1.;
                let outer = self.coverage(x, y, HALF_STROKE);
                let inner = self.coverage(x, y, -HALF_STROKE);
                let ring = (outer - inner).max(0.);
                let dim = (1. - outer) * SHADE_OPACITY;
                let mut pixel = [0; 4];
                for (i, channel) in pixel[..3].iter_mut().enumerate() {
                    *channel = (shade[i] * dim + accent[i] * ring).round() as u8;
                }
                pixel[3] = ((dim + ring) * 255.).round() as u8;
                for row in [row, px_height - 1 - row] {
                    for col in [col, px_width - 1 - col] {
                        let at = row * stride + col * 4;
                        image.pixels_mut()[at..at + 4].copy_from_slice(&pixel);
                    }
                }
            }
        }
        Ok(image)
    }

    /// Area of the pixel inside the outlined shape, measured on the near side.
    fn coverage(self, x: f64, y: f64, outset: f64) -> f64 {
        let width = f64::from(self.width);
        let height = f64::from(self.height);
        let left = x.max(-outset);
        let top = y.max(-outset);
        let right = (x + 1.).min(width + outset);
        let bottom = (y + 1.).min(height + outset);
        let base = (right - left).max(0.) * (bottom - top).max(0.);
        let center = f64::from(self.radius);
        let radius = center + outset;
        if base == 0. || left >= center || top >= center || radius <= 0. {
            return base;
        }
        let x0 = (center - right).max(0.);
        let y0 = (center - bottom).max(0.);
        let x1 = center - left;
        let y1 = center - top;
        let radius_squared = radius * radius;
        if x1 * x1 + y1 * y1 <= radius_squared {
            return base;
        }
        let inside = if x0 * x0 + y0 * y0 >= radius_squared {
            0.
        } else {
            arc_pixel_area(radius, x0, x1, y0, y1)
        };
        // At the odd middle column or row, the same pixel spans symmetric corners.
        let copies = (1 + u8::from(2. * x + 1. == width)) * (1 + u8::from(2. * y + 1. == height));
        let outside = (x1 - x0) * (y1 - y0) - inside;
        (base - outside * f64::from(copies)).clamp(0., 1.)
    }

    pub(super) fn draw(self, target: &ID2D1RenderTarget, bitmap: &ID2D1Bitmap, rect: D2D_RECT_F) {
        // SAFETY: the target and bitmap stay on the UI thread during the active draw.
        unsafe {
            for (source, destination) in self.tiles(rect) {
                target.DrawBitmap(
                    bitmap,
                    Some(&destination),
                    1.,
                    D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR,
                    Some(&source),
                );
            }
        }
    }

    fn tiles(self, rect: D2D_RECT_F) -> impl Iterator<Item = (D2D_RECT_F, D2D_RECT_F)> {
        let (src_x, dst_x) = slices(self.width, rect.left, rect.right);
        let (src_y, dst_y) = slices(self.height, rect.top, rect.bottom);
        (0..3).flat_map(move |y| {
            (0..3)
                .filter(move |&x| src_x[x] < src_x[x + 1] && src_y[y] < src_y[y + 1])
                .map(move |x| (tile(src_x, src_y, x, y), tile(dst_x, dst_y, x, y)))
        })
    }
}

fn channels(rgb: u32) -> [f64; 3] {
    [0, 8, 16].map(|shift| f64::from((rgb >> shift) & 255))
}

fn slices(size: u32, start: f32, end: f32) -> ([f32; 4], [f32; 4]) {
    let edge = (size / 2 + 1) as f32;
    let padded = size as f32 + 2.;
    (
        [0., edge, padded - edge, padded],
        [start - 1., start - 1. + edge, end + 1. - edge, end + 1.],
    )
}

fn tile(xs: [f32; 4], ys: [f32; 4], x: usize, y: usize) -> D2D_RECT_F {
    D2D_RECT_F {
        left: xs[x],
        right: xs[x + 1],
        top: ys[y],
        bottom: ys[y + 1],
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::platform::windows::output::composition::Apartment;
    use windows::Win32::{
        Graphics::{
            Direct2D::{Common::*, *},
            Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM,
            Imaging::*,
        },
        System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance},
    };

    #[test]
    fn rounded_frame_blends_shade_and_outline_once() {
        let frame = RoundedFrame::new(1061, 457, 79., false);
        let raster = frame.raster().unwrap();
        let sample =
            |x: usize, y: usize| &raster.pixels()[y * raster.stride() as usize + x * 4..][..4];
        let reference_area = |x: f64, y: f64, outset: f64| {
            let radius = 79. + outset;
            let edge = |x: f64| {
                let dx = (79. - x).max(0.);
                if dx > radius {
                    return 0.;
                }
                let y_start = 79. - (radius * radius - dx * dx).sqrt();
                (y + 1. - y.max(y_start)).clamp(0., 1.)
            };
            if edge(x) == edge(x + 1.) {
                return edge(x);
            }
            const COUNT: usize = 2048;
            (0..COUNT)
                .map(|i| edge(x + (i as f64 + 0.5) / COUNT as f64))
                .sum::<f64>()
                / COUNT as f64
        };
        let shade = channels(palette::foreground(false));
        let accent = channels(palette::accent(false));
        for y in 0..81 {
            for x in 0..81 {
                let outer = reference_area(x as f64 - 1., y as f64 - 1., 0.75);
                let inner = reference_area(x as f64 - 1., y as f64 - 1., -0.75);
                let ring = outer - inner;
                let shade_amount = (1. - outer) / 2.;
                let expected = [
                    shade[0] * shade_amount + accent[0] * ring,
                    shade[1] * shade_amount + accent[1] * ring,
                    shade[2] * shade_amount + accent[2] * ring,
                    255. * (shade_amount + ring),
                ];
                let pixel = sample(x, y);
                for (actual, reference) in pixel.iter().zip(expected) {
                    assert!(
                        actual.abs_diff(reference.round() as u8) <= 1,
                        "pixel ({x}, {y})"
                    );
                }
                assert_eq!(pixel, sample(160 - x, y));
                assert_eq!(pixel, sample(x, 160 - y));
            }
        }
    }

    #[test]
    fn rounded_frame_tiles_draw_without_seams_on_a_wic_target() {
        let _apartment = Apartment::enter().unwrap();
        let frame = RoundedFrame::new(1061, 457, 79., true);
        let raster = frame.raster().unwrap();
        let (width, height) = (1063, 459);
        let rect = D2D_RECT_F {
            left: 1.,
            top: 1.,
            right: 1062.,
            bottom: 458.,
        };
        // SAFETY: this test owns all COM resources and pixel buffers on one thread.
        unsafe {
            let factory: IWICImagingFactory =
                CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).unwrap();
            let output = factory
                .CreateBitmap(
                    width,
                    height,
                    &GUID_WICPixelFormat32bppPBGRA,
                    WICBitmapCacheOnLoad,
                )
                .unwrap();
            let d2d: ID2D1Factory =
                D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None).unwrap();
            let format = D2D1_PIXEL_FORMAT {
                format: DXGI_FORMAT_B8G8R8A8_UNORM,
                alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
            };
            let target = d2d
                .CreateWicBitmapRenderTarget(
                    &output,
                    &D2D1_RENDER_TARGET_PROPERTIES {
                        pixelFormat: format,
                        dpiX: 96.,
                        dpiY: 96.,
                        ..Default::default()
                    },
                )
                .unwrap();
            let bitmap = target
                .CreateBitmap(
                    D2D_SIZE_U {
                        width: frame.width + 2,
                        height: frame.height + 2,
                    },
                    Some(raster.pixels().as_ptr().cast()),
                    raster.stride(),
                    &D2D1_BITMAP_PROPERTIES {
                        pixelFormat: format,
                        dpiX: 96.,
                        dpiY: 96.,
                    },
                )
                .unwrap();
            target.BeginDraw();
            target.Clear(Some(&D2D1_COLOR_F::default()));
            frame.draw(&target, &bitmap, rect);
            target.EndDraw(None, None).unwrap();
            let mut pixels = vec![0; (4 * width * height) as usize];
            output
                .CopyPixels(std::ptr::null(), 4 * width, &mut pixels)
                .unwrap();

            let atlas_axis = |x, size| {
                if x < 80 {
                    x
                } else if x >= size - 80 {
                    x + 161 - size
                } else {
                    80
                }
            };
            for y in 0..height {
                for x in 0..width {
                    let source = (161 * atlas_axis(y, height) + atlas_axis(x, width)) as usize * 4;
                    let dest = (y * width + x) as usize * 4;
                    for (actual, reference) in pixels[dest..dest + 4]
                        .iter()
                        .zip(&raster.pixels()[source..source + 4])
                    {
                        // The software target can round premultiplied colors during drawing.
                        assert!(actual.abs_diff(*reference) <= 1, "pixel ({x}, {y})");
                    }
                }
            }
        }
    }
}
