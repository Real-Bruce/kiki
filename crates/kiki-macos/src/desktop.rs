use std::sync::Arc;

use kiki_core::{geometry::PixelRect, image::for_each_mosaic_tile, selection::PixelPoint};

use crate::{
    engine::Status,
    window_targets::{PointRect, WindowTargets},
};

/// Editor geometry stays in fixed desktop point units, independent of the selected output scale.
pub(crate) const UNITS_PER_POINT: f64 = 128.0;
pub(crate) const MAX_CAPTURE_BYTES: usize = 384 * 1024 * 1024;
pub(crate) const MAX_OUTPUT_BYTES: usize = 256 * 1024 * 1024;

pub(crate) fn packed_bgra_layout(width: u32, height: u32) -> Result<(u32, usize), Status> {
    let stride = width.checked_mul(4).ok_or(Status::TooLarge)?;
    let length = (stride as usize)
        .checked_mul(height as usize)
        .filter(|length| *length <= MAX_OUTPUT_BYTES)
        .ok_or(Status::TooLarge)?;
    if length == 0 {
        return Err(Status::Invalid);
    }
    Ok((stride, length))
}

pub(crate) fn desktop_point(x: f64, y: f64) -> Result<PixelPoint, Status> {
    fn coordinate(value: f64) -> Result<i32, Status> {
        let rounded = (value * UNITS_PER_POINT).round();
        if !(f64::from(i32::MIN)..=f64::from(i32::MAX)).contains(&rounded) {
            return Err(Status::Invalid);
        }
        Ok(rounded as i32)
    }
    Ok(PixelPoint {
        x: coordinate(x)?,
        y: coordinate(y)?,
    })
}

pub(crate) fn desktop_rect(rect: PointRect) -> Result<PixelRect, Status> {
    let a = desktop_point(rect.left, rect.top)?;
    let b = desktop_point(rect.right, rect.bottom)?;
    let bounds = PixelRect {
        left: a.x,
        top: a.y,
        right: b.x,
        bottom: b.y,
    };
    bounds.size().ok_or(Status::Invalid)?;
    Ok(bounds)
}

pub(crate) fn logical_rect(rect: PixelRect) -> PointRect {
    PointRect {
        left: f64::from(rect.left) / UNITS_PER_POINT,
        top: f64::from(rect.top) / UNITS_PER_POINT,
        right: f64::from(rect.right) / UNITS_PER_POINT,
        bottom: f64::from(rect.bottom) / UNITS_PER_POINT,
    }
}

pub(crate) fn union(rects: impl IntoIterator<Item = PointRect>) -> Option<PointRect> {
    rects.into_iter().reduce(|a, b| PointRect {
        left: a.left.min(b.left),
        top: a.top.min(b.top),
        right: a.right.max(b.right),
        bottom: a.bottom.max(b.bottom),
    })
}

/// Frozen display in sRGB, top row first, with premultiplied BGRA8 samples.
pub(crate) struct Frame {
    pub(crate) bytes: Vec<u8>,
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) row_bytes: u32,
    pub(crate) display_id: u32,
    pub(crate) bounds: PointRect,
    pub(crate) rotation: f64,
}

impl Frame {
    pub(crate) fn new(
        bytes: Vec<u8>,
        width: u32,
        height: u32,
        row_bytes: u32,
        display_id: u32,
    ) -> Result<Self, Status> {
        let packed = width.checked_mul(4).ok_or(Status::Invalid)?;
        let length = (row_bytes as usize)
            .checked_mul(height as usize)
            .ok_or(Status::Invalid)?;
        let bounds = PointRect::from_size(0.0, 0.0, f64::from(width), f64::from(height))
            .ok_or(Status::Invalid)?;
        if row_bytes < packed || bytes.len() != length {
            return Err(Status::Invalid);
        }
        Ok(Self {
            bytes,
            width,
            height,
            row_bytes,
            display_id,
            bounds,
            rotation: 0.0,
        })
    }

    fn scales(&self) -> (f64, f64) {
        (
            f64::from(self.width) / (self.bounds.right - self.bounds.left),
            f64::from(self.height) / (self.bounds.bottom - self.bounds.top),
        )
    }

    pub(crate) fn pixels(&self, rect: PointRect) -> PixelRect {
        let (sx, sy) = self.scales();
        let x = |point: f64| {
            ((point - self.bounds.left) * sx)
                .round()
                .clamp(0.0, f64::from(self.width)) as i32
        };
        let y = |point: f64| {
            ((point - self.bounds.top) * sy)
                .round()
                .clamp(0.0, f64::from(self.height)) as i32
        };
        PixelRect {
            left: x(rect.left),
            top: y(rect.top),
            right: x(rect.right),
            bottom: y(rect.bottom),
        }
    }
}

pub(crate) struct Desktop {
    pub(crate) frames: Vec<Arc<Frame>>,
    pub(crate) windows: Option<WindowTargets>,
    pub(crate) bounds: PointRect,
}

impl Desktop {
    pub(crate) fn new(frames: Vec<Frame>, windows: Option<WindowTargets>) -> Result<Self, Status> {
        let bounds = union(frames.iter().map(|frame| frame.bounds)).ok_or(Status::Invalid)?;
        desktop_rect(bounds)?;
        let mut bytes = 0_usize;
        for (index, frame) in frames.iter().enumerate() {
            let (x, y) = frame.scales();
            if !(0.01..=64.0).contains(&x)
                || !(0.01..=64.0).contains(&y)
                || frame.width > i32::MAX as u32
                || frame.height > i32::MAX as u32
                || !frame.rotation.is_finite()
                || frames[..index].iter().any(|previous| {
                    previous.display_id == frame.display_id
                        || previous.bounds.intersection(frame.bounds).is_some()
                })
            {
                return Err(Status::Invalid);
            }
            bytes = bytes
                .checked_add(frame.bytes.len())
                .filter(|total| *total <= MAX_CAPTURE_BYTES)
                .ok_or(Status::TooLarge)?;
        }
        Ok(Self {
            frames: frames.into_iter().map(Arc::new).collect(),
            windows,
            bounds,
        })
    }

    pub(crate) fn display(&self, id: u32) -> Result<&Frame, Status> {
        self.frames
            .iter()
            .find(|frame| frame.display_id == id)
            .map(Arc::as_ref)
            .ok_or(Status::Invalid)
    }

    pub(crate) fn color_at(&self, x: f64, y: f64) -> Option<u32> {
        let frame = self
            .frames
            .iter()
            .find(|frame| frame.bounds.contains(x, y))?;
        let (sx, sy) = frame.scales();
        // A point belongs to the native pixel cell under it, even in a mixed-scale selection.
        let column = (((x - frame.bounds.left) * sx) as usize).min(frame.width as usize - 1);
        let row = (((y - frame.bounds.top) * sy) as usize).min(frame.height as usize - 1);
        let offset = row * frame.row_bytes as usize + column * 4;
        let &[b, g, r, alpha] = frame.bytes.get(offset..offset + 4)? else {
            return None;
        };
        let alpha = u32::from(alpha);
        if alpha == 0 {
            return None;
        }
        let channel = |value: u8| ((u32::from(value) * 255 + alpha / 2) / alpha).min(255) as u8;
        Some(u32::from_be_bytes([0, channel(r), channel(g), channel(b)]))
    }

    pub(crate) fn plan(&self, selection: PixelRect) -> Option<Plan> {
        selection.size()?;
        let selected = logical_rect(selection);
        let sources: Vec<_> = self
            .frames
            .iter()
            .filter_map(|frame| Some((frame, selected.intersection(frame.bounds)?)))
            .collect();

        let (layout, tiles) = match sources.as_slice() {
            [] => return None,
            [(frame, rect)] if selected == *rect => {
                let source = frame.pixels(*rect);
                let (width, height) = source.size()?;
                let (sx, sy) = frame.scales();
                let layout = RenderLayout {
                    x: frame.bounds.left + f64::from(source.left) / sx,
                    y: frame.bounds.top + f64::from(source.top) / sy,
                    sx,
                    sy,
                    width,
                    height,
                };
                (
                    layout,
                    vec![Tile {
                        frame: (*frame).clone(),
                        source,
                        destination: PixelRect {
                            left: 0,
                            top: 0,
                            right: width as i32,
                            bottom: height as i32,
                        },
                    }],
                )
            }
            sources => {
                let scale = sources
                    .iter()
                    .map(|(frame, _)| {
                        let (x, y) = frame.scales();
                        x.max(y)
                    })
                    .reduce(f64::max)?;
                let (sx, sy) = match sources {
                    [(frame, _)] => frame.scales(),
                    _ => (scale, scale),
                };
                let x = |edge: f64| ((edge - selected.left) * sx).round() as i32;
                let y = |edge: f64| ((edge - selected.top) * sy).round() as i32;
                let width = x(selected.right);
                let height = y(selected.bottom);
                if width <= 0 || height <= 0 {
                    return None;
                }
                let layout = RenderLayout {
                    x: selected.left,
                    y: selected.top,
                    sx,
                    sy,
                    width: width as u32,
                    height: height as u32,
                };
                let tiles: Vec<_> = sources
                    .iter()
                    .filter_map(|(frame, rect)| {
                        let destination = PixelRect {
                            left: x(rect.left),
                            top: y(rect.top),
                            right: x(rect.right),
                            bottom: y(rect.bottom),
                        };
                        destination.size()?;
                        let mut source = frame.pixels(*rect);
                        // A sliver can cover an output pixel while both native edges round to the same pixel.
                        if source.left == source.right {
                            source.left = source.left.min(frame.width as i32 - 1);
                            source.right = source.left + 1;
                        }
                        if source.top == source.bottom {
                            source.top = source.top.min(frame.height as i32 - 1);
                            source.bottom = source.top + 1;
                        }
                        Some(Tile {
                            frame: (*frame).clone(),
                            source,
                            destination,
                        })
                    })
                    .collect();
                (layout, tiles)
            }
        };
        Some(Plan { layout, tiles })
    }
}

#[derive(Clone, Copy, Default)]
#[repr(C)]
pub(crate) struct RenderLayout {
    pub x: f64,
    pub y: f64,
    pub sx: f64,
    pub sy: f64,
    pub width: u32,
    pub height: u32,
}

impl RenderLayout {
    pub(crate) fn pixel(self, point: PixelPoint) -> PixelPoint {
        PixelPoint {
            x: ((f64::from(point.x) / UNITS_PER_POINT - self.x) * self.sx).round() as i32,
            y: ((f64::from(point.y) / UNITS_PER_POINT - self.y) * self.sy).round() as i32,
        }
    }
}

pub(crate) struct Tile {
    frame: Arc<Frame>,
    source: PixelRect,
    pub(crate) destination: PixelRect,
}

impl Tile {
    fn sample_coordinate(index: usize, source: usize, destination: usize) -> usize {
        (index * 2 + 1) * source / (destination * 2)
    }

    fn source_row(&self, y: i32) -> &[u8] {
        let width = (self.source.right - self.source.left) as usize;
        let height = (self.source.bottom - self.source.top) as usize;
        let destination_height = (self.destination.bottom - self.destination.top) as usize;
        let row = Self::sample_coordinate(
            (y - self.destination.top) as usize,
            height,
            destination_height,
        );
        let start = (self.source.top as usize + row) * self.frame.row_bytes as usize
            + self.source.left as usize * 4;
        &self.frame.bytes[start..start + width * 4]
    }

    fn source_column(&self, x: i32) -> usize {
        Self::sample_coordinate(
            (x - self.destination.left) as usize,
            (self.source.right - self.source.left) as usize,
            (self.destination.right - self.destination.left) as usize,
        ) * 4
    }
}

pub(crate) struct Plan {
    pub(crate) layout: RenderLayout,
    pub(crate) tiles: Vec<Tile>,
}

impl Plan {
    pub(crate) fn bounds(&self) -> PixelRect {
        PixelRect {
            left: 0,
            top: 0,
            right: self.layout.width as i32,
            bottom: self.layout.height as i32,
        }
    }

    /// Copy the intersecting display pixels, preserving their sampling on the full output grid.
    pub(crate) fn crop_into(&self, region: PixelRect, pixels: &mut [u8]) -> Result<(), Status> {
        let (width, height) = region.size().ok_or(Status::Invalid)?;
        let (stride, length) = packed_bgra_layout(width, height)?;
        if pixels.len() != length || self.bounds().intersection(region) != Some(region) {
            return Err(Status::Invalid);
        }
        let stride = stride as usize;
        for tile in &self.tiles {
            let Some(area) = tile.destination.intersection(region) else {
                continue;
            };
            let length = (area.right - area.left) as usize * 4;
            for y in area.top..area.bottom {
                let dst =
                    (y - region.top) as usize * stride + (area.left - region.left) as usize * 4;
                let input = tile.source_row(y);
                let output = &mut pixels[dst..dst + length];
                if tile.source.right - tile.source.left
                    == tile.destination.right - tile.destination.left
                {
                    let start = tile.source_column(area.left);
                    output.copy_from_slice(&input[start..start + length]);
                } else {
                    for (x, pixel) in (area.left..area.right).zip(output.chunks_exact_mut(4)) {
                        let from = tile.source_column(x);
                        pixel.copy_from_slice(&input[from..from + 4]);
                    }
                }
            }
        }
        Ok(())
    }

    pub(crate) fn pixelate(
        &self,
        region: PixelRect,
        pixels: &mut [u8],
        mosaics: &[(PixelRect, u16)],
    ) {
        let stride = (region.right - region.left) as usize * 4;
        for &(bounds, size) in mosaics {
            for_each_mosaic_tile(bounds, self.bounds(), region, size, |sample, write| {
                let Some(color) = self.mosaic_color(sample) else {
                    return;
                };
                let bytes = (write.right - write.left) as usize * 4;
                for y in write.top..write.bottom {
                    let start = (y - region.top) as usize * stride
                        + (write.left - region.left) as usize * 4;
                    for pixel in pixels[start..start + bytes].chunks_exact_mut(4) {
                        let alpha = u32::from(pixel[3]);
                        for channel in 0..3 {
                            pixel[channel] = ((color[channel] * alpha + 127) / 255) as u8;
                        }
                    }
                }
            });
        }
    }

    fn mosaic_color(&self, sample: PixelRect) -> Option<[u32; 3]> {
        let mut sums = [0u32; 3];
        let mut alpha = 0u32;
        for tile in &self.tiles {
            let Some(area) = tile.destination.intersection(sample) else {
                continue;
            };
            for y in area.top..area.bottom {
                let input = tile.source_row(y);
                for x in area.left..area.right {
                    let from = tile.source_column(x);
                    for channel in 0..3 {
                        sums[channel] += u32::from(input[from + channel]);
                    }
                    alpha += u32::from(input[from + 3]);
                }
            }
        }
        // The capture channels are already premultiplied. Recover their weighted mean.
        (alpha != 0).then(|| sums.map(|sum| (sum * 255 + alpha / 2) / alpha))
    }

    #[cfg(test)]
    fn pixels(&self) -> Result<Vec<u8>, Status> {
        let (_, length) = packed_bgra_layout(self.layout.width, self.layout.height)?;
        let mut pixels = vec![0; length];
        self.crop_into(self.bounds(), &mut pixels)?;
        Ok(pixels)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(
        id: u32,
        bounds: PointRect,
        width: usize,
        height: usize,
        pixel: impl Fn(usize, usize) -> [u8; 4],
    ) -> Frame {
        let stride = (width + 2) * 4;
        let mut bytes = vec![0xA5; stride * height];
        for (y, row) in bytes.chunks_exact_mut(stride).enumerate() {
            for (x, sample) in row[..width * 4].chunks_exact_mut(4).enumerate() {
                sample.copy_from_slice(&pixel(x, y));
            }
        }
        let mut frame = Frame::new(bytes, width as u32, height as u32, stride as u32, id).unwrap();
        frame.bounds = bounds;
        frame
    }

    fn pixel(bytes: &[u8], width: usize, x: usize, y: usize) -> &[u8] {
        let offset = (y * width + x) * 4;
        &bytes[offset..offset + 4]
    }

    #[test]
    fn picker_reads_native_pixel_cells_and_skips_transparent_pixels() {
        let left = PointRect::from_size(-2., 0., 2., 2.).unwrap();
        let right = PointRect::from_size(1., 0., 2., 2.).unwrap();
        let desktop = Desktop::new(
            vec![
                frame(1, left, 2, 2, |x, _| {
                    if x == 0 { [16, 32, 64, 128] } else { [0; 4] }
                }),
                frame(2, right, 4, 4, |x, y| [10 + x as u8, 20 + y as u8, 30, 255]),
            ],
            None,
        )
        .unwrap();
        assert_eq!(desktop.color_at(-1.01, 0.75), Some(0x80_40_20));
        assert_eq!(desktop.color_at(-1.0, 0.75), None);
        assert_eq!(desktop.color_at(0.5, 0.75), None);
        assert_eq!(desktop.color_at(1.49, 1.99), Some(0x1E_17_0A));
        assert_eq!(desktop.color_at(1.5, 1.99), Some(0x1E_17_0B));
        assert_eq!(desktop.color_at(3.0, 1.99), None);
    }

    #[test]
    fn mosaic_weights_premultiplied_samples_and_preserves_each_pixels_alpha() {
        let bounds = PointRect::from_size(0., 0., 2., 2.).unwrap();
        let desktop = Desktop::new(
            vec![frame(1, bounds, 2, 2, |x, _| {
                if x == 0 {
                    [0, 0, 120, 128]
                } else {
                    [0, 0, 60, 255]
                }
            })],
            None,
        )
        .unwrap();
        let plan = desktop.plan(desktop_rect(bounds).unwrap()).unwrap();
        let mut pixels = plan.pixels().unwrap();
        plan.pixelate(plan.bounds(), &mut pixels, &[(plan.bounds(), 2)]);
        assert_eq!(pixel(&pixels, 2, 0, 0), &[0, 0, 60, 128]);
        assert_eq!(pixel(&pixels, 2, 1, 0), &[0, 0, 120, 255]);
    }

    #[test]
    fn mixed_scale_uses_shared_edge_and_preserves_native_pixels() {
        let left = PointRect::from_size(-100., 0., 100., 100.).unwrap();
        let right = PointRect::from_size(0., 0., 100., 100.).unwrap();
        let desktop = Desktop::new(
            vec![
                frame(5, left, 100, 100, |x, y| [x as u8, y as u8, 100, 255]),
                frame(7, right, 200, 200, |x, y| [x as u8, y as u8, 200, 255]),
            ],
            None,
        )
        .unwrap();
        let plan = desktop.plan(desktop_rect(desktop.bounds).unwrap()).unwrap();
        assert_eq!((plan.layout.width, plan.layout.height), (400, 200));
        let pixels = plan.pixels().unwrap();
        assert_eq!(pixel(&pixels, 400, 198, 126), &[99, 63, 100, 255]);
        assert_eq!(pixel(&pixels, 400, 199, 127), &[99, 63, 100, 255]);
        assert_eq!(pixel(&pixels, 400, 200, 127), &[0, 127, 200, 255]);
        assert_eq!(pixel(&pixels, 400, 399, 127), &[199, 127, 200, 255]);
        let native = desktop.plan(desktop_rect(left).unwrap()).unwrap();
        assert_eq!((native.layout.width, native.layout.height), (100, 100));
        assert_eq!(
            pixel(&native.pixels().unwrap(), 100, 99, 63),
            &[99, 63, 100, 255]
        );
    }

    #[test]
    fn upper_portrait_display_and_physical_gaps_keep_orientation_and_alpha() {
        let top = PointRect::from_size(-2., -4., 2., 4.).unwrap();
        let bottom = PointRect::from_size(0., 0., 3., 2.).unwrap();
        let mut portrait = frame(3, top, 2, 4, |x, y| [x as u8, 10 + y as u8, 50, 255]);
        portrait.rotation = 90.;
        let desktop = Desktop::new(
            vec![portrait, frame(9, bottom, 6, 4, |_, _| [1, 2, 80, 255])],
            None,
        )
        .unwrap();
        let plan = desktop.plan(desktop_rect(desktop.bounds).unwrap()).unwrap();
        assert_eq!((plan.layout.width, plan.layout.height), (10, 12));
        let pixels = plan.pixels().unwrap();
        assert_eq!(pixel(&pixels, 10, 0, 0), &[0, 10, 50, 255]);
        assert_eq!(pixel(&pixels, 10, 3, 7), &[1, 13, 50, 255]);
        assert_eq!(pixel(&pixels, 10, 4, 7), &[0, 0, 0, 0]);
        assert_eq!(pixel(&pixels, 10, 3, 8), &[0, 0, 0, 0]);
        assert_eq!(pixel(&pixels, 10, 4, 8), &[1, 2, 80, 255]);

        let edge = PointRect::from_size(-1., -4., 4., 4.).unwrap();
        let one_display_with_gap = desktop.plan(desktop_rect(edge).unwrap()).unwrap();
        assert_eq!(
            (
                one_display_with_gap.layout.width,
                one_display_with_gap.layout.height
            ),
            (4, 4)
        );
        assert_eq!(
            pixel(&one_display_with_gap.pixels().unwrap(), 4, 1, 0),
            &[0, 0, 0, 0]
        );
    }
}
