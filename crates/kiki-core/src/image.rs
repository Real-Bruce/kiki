use super::{
    config::CaptureParameter,
    geometry::PixelRect,
    selection::{PixelPoint, contains},
};

pub fn blend_over_white(channel: u8, alpha: u8) -> u8 {
    let alpha = u16::from(alpha);
    ((u16::from(channel) * alpha + 255 * (255 - alpha) + 127) / 255) as u8
}

/// Owned, tightly packed, top-down BGRA8 SDR frame. No platform resources escape.
pub struct Image {
    bounds: PixelRect,
    pixels: Vec<u8>,
    stride: u32,
}

impl Image {
    pub fn bounds(&self) -> PixelRect {
        self.bounds
    }
    pub fn pixels(&self) -> &[u8] {
        &self.pixels
    }
    pub fn into_pixels(self) -> Vec<u8> {
        self.pixels
    }
    pub fn pixels_mut(&mut self) -> &mut [u8] {
        &mut self.pixels
    }
    pub fn stride(&self) -> u32 {
        self.stride
    }

    pub fn append_rows(&mut self, rows: &[u8], capacity_limit: usize) -> Result<(), String> {
        self.append_with(rows, capacity_limit, |pixels, additional| {
            pixels
                .try_reserve_exact(additional)
                .map_err(|_| "没有足够内存追加长截图".to_owned())
        })
    }

    fn append_with(
        &mut self,
        rows: &[u8],
        capacity_limit: usize,
        reserve: impl FnOnce(&mut Vec<u8>, usize) -> Result<(), String>,
    ) -> Result<(), String> {
        let stride = self.stride as usize;
        if rows.len() % stride != 0 {
            return Err("追加像素未对齐".into());
        }
        let length = self
            .pixels
            .len()
            .checked_add(rows.len())
            .ok_or("长图大小溢出")?;
        if length > capacity_limit {
            return Err("长图超出像素上限".into());
        }
        let height = i32::try_from(rows.len() / stride).map_err(|_| "长图高度溢出")?;
        let bottom = self
            .bounds
            .bottom
            .checked_add(height)
            .ok_or("长图坐标溢出")?;
        if length > self.pixels.capacity() {
            let capacity = self
                .pixels
                .capacity()
                .saturating_mul(2)
                .max(length)
                .min(capacity_limit);
            let additional = capacity - self.pixels.len();
            reserve(&mut self.pixels, additional)?;
        }
        self.pixels.extend_from_slice(rows);
        self.bounds.bottom = bottom;
        Ok(())
    }

    pub fn downsample(&self, width: u32, height: u32) -> Result<Self, String> {
        self.downsample_region(self.bounds, width, height)
    }

    pub fn downsample_region(
        &self,
        region: PixelRect,
        width: u32,
        height: u32,
    ) -> Result<Self, String> {
        let (source_width, source_height) = region.size().ok_or("无效原图尺寸")?;
        if self.bounds.intersection(region) != Some(region) {
            return Err("预览区域超出原图".into());
        }
        if width > source_width || height > source_height {
            return Err("预览尺寸超过原图".into());
        }
        let mut image = Self::new(PixelRect {
            left: 0,
            top: 0,
            right: i32::try_from(width).map_err(|_| "预览过宽")?,
            bottom: i32::try_from(height).map_err(|_| "预览过高")?,
        })?;
        let stride = self.stride as usize;
        let origin = self.row_range(region, region.top).start;
        for (i, pixel) in image.pixels.chunks_exact_mut(4).enumerate() {
            let x = i % width as usize * source_width as usize / width as usize;
            let y = i / width as usize * source_height as usize / height as usize;
            let offset = origin + y * stride + x * 4;
            pixel.copy_from_slice(&self.pixels[offset..offset + 4]);
        }
        Ok(image)
    }

    pub(super) fn trim_rows(&mut self, bounds: PixelRect) {
        debug_assert_eq!(bounds.left, self.bounds.left);
        debug_assert_eq!(bounds.right, self.bounds.right);
        debug_assert_eq!(bounds.intersection(self.bounds), Some(bounds));
        let first = self.row_range(bounds, bounds.top).start;
        let end = self.row_range(bounds, bounds.bottom - 1).end;
        self.pixels.copy_within(first..end, 0);
        self.pixels.truncate(end - first);
        self.bounds = bounds;
    }
    pub fn rgb_at(&self, point: PixelPoint) -> Option<[u8; 3]> {
        if !contains(self.bounds, point) {
            return None;
        }
        // In-bounds offsets fit the checked allocation created by Image::new.
        let x = (i64::from(point.x) - i64::from(self.bounds.left)) as usize;
        let y = (i64::from(point.y) - i64::from(self.bounds.top)) as usize;
        let offset = y * self.stride as usize + x * 4;
        let pixel = self.pixels.get(offset..offset + 4)?;
        (pixel[3] != 0).then_some([pixel[2], pixel[1], pixel[0]])
    }

    /// Copy an independently owned region; uncovered pixels remain transparent.
    pub fn region(&self, bounds: PixelRect) -> Result<Self, String> {
        let mut output = Self::new(bounds)?;
        output.blit(self);
        Ok(output)
    }
    pub fn new(bounds: PixelRect) -> Result<Self, String> {
        let (width, height) = bounds.size().ok_or("无效的截图范围")?;
        let stride = width.checked_mul(4).ok_or("图像行宽溢出")?;
        let len = usize::try_from(u64::from(stride) * u64::from(height)).map_err(|_| "图像过大")?;
        // Bound desktop allocations; allocation failure remains a recoverable error.
        if len > 512 * 1024 * 1024 {
            return Err("截图超过 512 MiB 内存限制".into());
        }
        let mut pixels = Vec::new();
        pixels
            .try_reserve_exact(len)
            .map_err(|_| "没有足够内存保存截图")?;
        pixels.resize(len, 0);
        Ok(Self {
            bounds,
            pixels,
            stride,
        })
    }

    pub fn blit(&mut self, source: &Self) {
        let Some(overlap) = self.bounds.intersection(source.bounds) else {
            return;
        };
        let width = (i64::from(overlap.right) - i64::from(overlap.left)) as usize * 4;
        for y in overlap.top..overlap.bottom {
            let dst = (i64::from(y) - i64::from(self.bounds.top)) as usize * self.stride as usize
                + (i64::from(overlap.left) - i64::from(self.bounds.left)) as usize * 4;
            let src = (i64::from(y) - i64::from(source.bounds.top)) as usize
                * source.stride as usize
                + (i64::from(overlap.left) - i64::from(source.bounds.left)) as usize * 4;
            self.pixels[dst..dst + width].copy_from_slice(&source.pixels[src..src + width]);
        }
    }

    /// Replace color within a mosaic rectangle with the average of each tile
    /// in the frozen source. Clip writes independently of the tile grid so
    /// changing the selection cannot change the color of a visible tile.
    pub fn pixelate(&mut self, source: &Self, bounds: PixelRect, size: u16) {
        for_each_mosaic_tile(bounds, source.bounds, self.bounds, size, |tile, write| {
            let mut sum = [0u32; 3];
            let mut weight = 0u32;
            for row in tile.top..tile.bottom {
                for pixel in source.row(tile, row).chunks_exact(4) {
                    let alpha = u32::from(pixel[3]);
                    weight += alpha;
                    for channel in 0..3 {
                        sum[channel] += u32::from(pixel[channel]) * alpha;
                    }
                }
            }
            if weight == 0 {
                return;
            }
            let color = sum.map(|channel| ((channel + weight / 2) / weight) as u8);
            for row in write.top..write.bottom {
                let range = self.row_range(write, row);
                for (dst, src) in self.pixels[range]
                    .chunks_exact_mut(4)
                    .zip(source.row(write, row).chunks_exact(4))
                {
                    if src[3] != 0 {
                        dst[..3].copy_from_slice(&color);
                        dst[3] = src[3];
                    }
                }
            }
        });
    }

    fn row_range(&self, area: PixelRect, row: i32) -> std::ops::Range<usize> {
        let offset = (i64::from(row) - i64::from(self.bounds.top)) as usize * self.stride as usize;
        let left = (i64::from(area.left) - i64::from(self.bounds.left)) as usize * 4;
        let right = (i64::from(area.right) - i64::from(self.bounds.left)) as usize * 4;
        offset + left..offset + right
    }

    fn row(&self, area: PixelRect, row: i32) -> &[u8] {
        &self.pixels[self.row_range(area, row)]
    }

    /// Convert in place for upload to a premultiplied Direct2D bitmap.
    pub fn premultiply(&mut self) {
        for pixel in self.pixels.chunks_exact_mut(4) {
            for channel in 0..3 {
                pixel[channel] =
                    ((u16::from(pixel[channel]) * u16::from(pixel[3]) + 127) / 255) as u8;
            }
        }
    }

    /// Mask a finished straight-alpha image in place. Only the four corner tiles
    /// can change. Preserve RGB on partially covered pixels to avoid dark fringes.
    pub fn round_corners(&mut self, configured: u16) {
        let stride = self.stride as usize;
        let height = self.pixels.len() / stride;
        for_each_rounded_corner_pixel(stride / 4, height, configured, |x, y, coverage| {
            let offset = y * stride + x * 4;
            let pixel = &mut self.pixels[offset..offset + 4];
            pixel[3] = (f64::from(pixel[3]) * coverage).round() as u8;
            if pixel[3] == 0 {
                pixel.fill(0);
            }
        });
    }
}

/// Visit each tile's sample area and its clipped write area on the object's pixel grid.
pub fn for_each_mosaic_tile(
    bounds: PixelRect,
    source: PixelRect,
    clip: PixelRect,
    size: u16,
    mut visit: impl FnMut(PixelRect, PixelRect),
) {
    let Some(area) = bounds.intersection(source) else {
        return;
    };
    let Some(visible) = area.intersection(clip) else {
        return;
    };
    let (min, max) = CaptureParameter::MosaicSize.bounds();
    let size = i64::from(size.clamp(min, max));
    let axis = |anchor: i32, start: i32, end: i32| {
        let first = i64::from(start) - (i64::from(start) - i64::from(anchor)) % size;
        (first..i64::from(end)).step_by(size as usize)
    };
    for y in axis(bounds.top, visible.top, visible.bottom) {
        for x in axis(bounds.left, visible.left, visible.right) {
            let tile = PixelRect {
                left: x.max(i64::from(area.left)) as i32,
                top: y.max(i64::from(area.top)) as i32,
                right: (x + size).min(i64::from(area.right)) as i32,
                bottom: (y + size).min(i64::from(area.bottom)) as i32,
            };
            if let Some(write) = tile.intersection(visible) {
                visit(tile, write);
            }
        }
    }
}

/// Visit pixels affected by a rounded rectangle mask with their remaining coverage.
pub fn for_each_rounded_corner_pixel(
    width: usize,
    height: usize,
    configured: u16,
    mut apply: impl FnMut(usize, usize, f64),
) {
    let radius = f64::from(configured).min(width.min(height) as f64 / 2.);
    let extent = radius.ceil() as usize;
    let radius_squared = radius * radius;
    for y in 0..extent {
        for x in 0..extent {
            let dx = radius - x as f64;
            let dy = radius - y as f64;
            if dx * dx + dy * dy <= radius_squared {
                continue;
            }
            let near_x = (dx - 1.).max(0.);
            let near_y = (dy - 1.).max(0.);
            // An odd center row or column is shared by two corner tiles.
            // Integrate this part, then count its mirrored part before rounding.
            let columns = (width - 2 * x).min(2);
            let rows = (height - 2 * y).min(2);
            let tile_area = (dx - near_x) * (dy - near_y);
            let inside_area = if near_x * near_x + near_y * near_y >= radius_squared {
                0.
            } else {
                arc_pixel_area(radius, near_x, dx, near_y, dy)
            };
            let coverage =
                (1. - (tile_area - inside_area) * (4 / (rows * columns)) as f64).clamp(0., 1.);
            for row in [y, height - y - 1].into_iter().take(rows) {
                for column in [x, width - x - 1].into_iter().take(columns) {
                    apply(column, row, coverage);
                }
            }
        }
    }
}

/// Area of a rectangle in the first quadrant covered by a circle at the origin.
/// The arc crosses the rectangle from its top edge (y1) to its bottom edge (y0).
/// Coverage of a caller-clipped pixel rectangle in a quarter circle.
pub fn arc_pixel_area(radius: f64, x0: f64, x1: f64, y0: f64, y1: f64) -> f64 {
    let radius_squared = radius * radius;
    let circle_x = |y: f64| (radius_squared - y * y).sqrt();
    let full_until = circle_x(y1).clamp(x0, x1);
    let arc_until = circle_x(y0).clamp(x0, x1);
    let primitive = |x: f64| (x * circle_x(x) + radius_squared * (x / radius).asin()) * 0.5;
    // A full-height strip, followed by the integral of sqrt(r² - x²) - y0.
    (full_until - x0) * (y1 - y0) + primitive(arc_until)
        - primitive(full_until)
        - (arc_until - full_until) * y0
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn failed_growth_does_not_change_pixels_or_bounds_and_can_be_retried() {
        let mut image = Image::new(PixelRect {
            left: 0,
            top: 0,
            right: 8,
            bottom: 4,
        })
        .unwrap();
        image.pixels_mut().fill(37);
        let bounds = image.bounds();
        let result = image.append_with(&[55; 32], 512, |pixels, additional| {
            if pixels.len() + additional > 144 {
                return Err("模拟分配预算不足".into());
            }
            pixels
                .try_reserve_exact(additional)
                .map_err(|e| e.to_string())
        });
        assert_eq!(result, Err("模拟分配预算不足".to_string()));
        assert_eq!(image.bounds(), bounds);
        assert_eq!(image.pixels(), &[37; 128]);
        image.append_rows(&[55; 32], 512).unwrap();
        assert_eq!(image.bounds().bottom, 5);
        assert_eq!(&image.pixels()[128..], &[55; 32]);
    }

    #[test]
    fn mosaic_grid_is_stable_when_cropped_and_overlaps_read_only_the_frozen_source() {
        let bounds = PixelRect {
            left: -5,
            top: -3,
            right: 3,
            bottom: 2,
        };
        let mut source = Image::new(bounds).unwrap();
        for (i, pixel) in source.pixels_mut().chunks_exact_mut(4).enumerate() {
            if i % 8 != 4 {
                pixel.copy_from_slice(&[(4 * i) as u8, 0, 0, 255]);
            }
        }
        let original = source.pixels().to_vec();
        let back = PixelRect {
            left: -6,
            top: -4,
            right: 3,
            bottom: 1,
        };
        let front = PixelRect {
            left: -2,
            top: -3,
            right: 3,
            bottom: 2,
        };
        let crop = PixelRect {
            left: -4,
            top: -2,
            right: 2,
            bottom: 1,
        };
        let mut full = source.region(bounds).unwrap();
        full.pixelate(&source, back, 3);
        // This first tile is cropped by the source to two rows and two columns.
        assert_eq!(&full.pixels()[..8], &[18, 0, 0, 255, 18, 0, 0, 255]);
        full.pixelate(&source, front, 2);
        let mut cropped = source.region(crop).unwrap();
        cropped.pixelate(&source, back, 3);
        cropped.pixelate(&source, front, 2);
        assert_eq!(cropped.pixels(), full.region(crop).unwrap().pixels());
        let mut front_only = source.region(front).unwrap();
        front_only.pixelate(&source, front, 2);
        assert_eq!(full.region(front).unwrap().pixels(), front_only.pixels());
        assert!(
            full.pixels()
                .chunks_exact(4)
                .skip(4)
                .step_by(8)
                .all(|p| p == [0; 4])
        );
        assert_eq!(source.pixels(), original);
    }
    #[test]
    fn rounded_mask_preserves_straight_color_and_clamps_on_tiny_images() {
        let mut image = Image::new(PixelRect {
            left: -12,
            top: -3,
            right: 1,
            bottom: 6,
        })
        .unwrap();
        for pixel in image.pixels_mut().chunks_exact_mut(4) {
            pixel.copy_from_slice(&[200, 50, 25, 128]);
        }
        let original = image.pixels().to_vec();
        image.round_corners(0);
        assert_eq!(image.pixels(), original);
        let gap = 4 * image.stride() as usize + 8;
        image.pixels_mut()[gap..gap + 4].fill(0);
        assert_eq!(image.bounds().corner_radius(256), 4.5);
        image.round_corners(256);
        let pixel = |x: usize, y: usize| {
            let offset = y * image.stride() as usize + 4 * x;
            &image.pixels()[offset..offset + 4]
        };
        assert_eq!(pixel(0, 0), [0; 4]);
        assert_eq!(pixel(12, 8), [0; 4]);
        let edge = pixel(2, 0);
        assert!((1..128).contains(&edge[3]));
        assert_eq!(&edge[..3], &[200, 50, 25]);
        assert_eq!(edge, pixel(10, 8));
        assert_eq!(pixel(6, 4), [200, 50, 25, 128]);
        assert_eq!(pixel(2, 4), [0; 4]);

        let mut tiny = Image::new(PixelRect {
            left: 0,
            top: 0,
            right: 1,
            bottom: 1,
        })
        .unwrap();
        tiny.pixels_mut().copy_from_slice(&[60, 100, 200, 255]);
        tiny.round_corners(256);
        assert_eq!(tiny.bounds().corner_radius(256), 0.5);
        assert_eq!(&tiny.pixels()[..3], &[60, 100, 200]);
        assert_eq!(tiny.pixels()[3], 200);
    }

    #[test]
    fn rounded_mask_counts_both_corners_in_shared_pixels() {
        for (width, height, expected) in [
            (1, 7, &[228, 255, 255, 255, 255, 255, 228][..]),
            (7, 1, &[228, 255, 255, 255, 255, 255, 228]),
            (3, 3, &[139, 248, 139, 248, 255, 248, 139, 248, 139]),
        ] {
            let mut image = Image::new(PixelRect {
                left: 0,
                top: 0,
                right: width,
                bottom: height,
            })
            .unwrap();
            image.pixels_mut().fill(255);
            image.round_corners(256);
            assert!(
                image
                    .pixels()
                    .chunks_exact(4)
                    .map(|p| p[3])
                    .eq(expected.iter().copied())
            );
        }
    }

    #[test]
    fn rounded_arc_matches_numerically_integrated_coverage() {
        const RADIUS: u16 = 79;
        const WIDTH: usize = 921;
        const HEIGHT: usize = 473;
        let mut image = Image::new(PixelRect {
            left: 0,
            top: 0,
            right: WIDTH as i32,
            bottom: HEIGHT as i32,
        })
        .unwrap();
        for pixel in image.pixels_mut().chunks_exact_mut(4) {
            pixel.copy_from_slice(&[12, 34, 56, 128]);
        }
        image.round_corners(RADIUS);
        let radius = f64::from(RADIUS);
        let edge = |x: f64| radius - (radius * radius - (radius - x).powi(2)).sqrt();
        let pixel = |x: usize, y: usize| &image.pixels()[(y * WIDTH + x) * 4..][..4];
        for y in 0..usize::from(RADIUS) {
            for x in 0..usize::from(RADIUS) {
                let bottom = y as f64 + 1.;
                // Integrate the vertical overlap along x by the midpoint rule.
                let covered = if edge(x as f64) <= y as f64 {
                    1.
                } else if edge(x as f64 + 1.) >= bottom {
                    0.
                } else {
                    const STEPS: usize = 8192;
                    (0..STEPS)
                        .map(|i| {
                            let pos = x as f64 + (i as f64 + 0.5) / STEPS as f64;
                            (bottom - edge(pos)).clamp(0., 1.)
                        })
                        .sum::<f64>()
                        / STEPS as f64
                };
                let expected = (128. * covered).round() as u8;
                let actual = pixel(x, y);
                assert!(actual[3].abs_diff(expected) <= 1, "pixel ({x}, {y})");
                let rgb = if actual[3] == 0 { [0; 3] } else { [12, 34, 56] };
                assert_eq!(&actual[..3], &rgb);
                assert_eq!(actual, pixel(WIDTH - 1 - x, y));
                assert_eq!(actual, pixel(x, HEIGHT - 1 - y));
                assert_eq!(actual, pixel(WIDTH - 1 - x, HEIGHT - 1 - y));
            }
        }
    }
    #[test]
    fn composition_preserves_transparent_gap_and_negative_origin() {
        let mut desktop = Image::new(PixelRect {
            left: -2,
            top: 0,
            right: 2,
            bottom: 1,
        })
        .unwrap();
        let mut screen = Image::new(PixelRect {
            left: -2,
            top: 0,
            right: -1,
            bottom: 1,
        })
        .unwrap();
        screen.pixels.copy_from_slice(&[10, 20, 30, 255]);
        desktop.blit(&screen);
        assert_eq!(&desktop.pixels[..4], &[10, 20, 30, 255]);
        assert!(desktop.pixels[4..].iter().all(|v| *v == 0));
        assert!(
            Image::new(PixelRect {
                left: 0,
                top: 0,
                right: i32::MAX,
                bottom: 2
            })
            .is_err()
        );
    }

    #[test]
    fn clipping_all_edges_uses_source_stride_and_preserves_global_origin() {
        let mut source = Image::new(PixelRect {
            left: -2,
            top: -1,
            right: 2,
            bottom: 2,
        })
        .unwrap();
        for (index, pixel) in source.pixels.chunks_exact_mut(4).enumerate() {
            pixel.copy_from_slice(&[index as u8, 0, 0, 255]);
        }
        let clipped = source
            .region(PixelRect {
                left: -1,
                top: 0,
                right: 1,
                bottom: 1,
            })
            .unwrap();
        assert_eq!(clipped.bounds.left, -1);
        assert_eq!(clipped.stride, 8);
        assert_eq!(clipped.pixels, vec![5, 0, 0, 255, 6, 0, 0, 255]);
        let expanded = source
            .region(PixelRect {
                left: -3,
                top: -2,
                right: 3,
                bottom: 3,
            })
            .unwrap();
        assert_eq!(expanded.pixels[..28], [0; 28]);
        assert_eq!(expanded.pixels[28..32], [0, 0, 0, 255]);
        assert_eq!(expanded.pixels[76..80], [8, 0, 0, 255]);
        let outside = source
            .region(PixelRect {
                left: 10,
                top: 10,
                right: 12,
                bottom: 12,
            })
            .unwrap();
        assert!(outside.pixels.iter().all(|v| *v == 0));
        assert!(
            source
                .region(PixelRect {
                    left: 1,
                    top: 1,
                    right: 1,
                    bottom: 2
                })
                .is_err()
        );
    }
}
