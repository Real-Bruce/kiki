use std::sync::Arc;

use kiki_core::{geometry::PixelRect, selection::PixelPoint};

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

    fn pixels(&self, rect: PointRect) -> PixelRect {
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

pub(crate) struct Plan {
    pub(crate) layout: RenderLayout,
    pub(crate) tiles: Vec<Tile>,
}

impl Plan {
    /// Copy the display tiles over an initialized bitmap. Leave uncovered pixels as supplied.
    pub(crate) fn crop_into(&self, pixels: &mut [u8]) -> Result<(), Status> {
        let (stride, length) = packed_bgra_layout(self.layout.width, self.layout.height)?;
        if pixels.len() != length {
            return Err(Status::Invalid);
        }
        let stride = stride as usize;
        for tile in &self.tiles {
            let (sw, sh) = tile.source.size().ok_or(Status::Invalid)?;
            let (dw, dh) = tile.destination.size().ok_or(Status::Invalid)?;
            let (sw, sh, dw, dh) = (sw as usize, sh as usize, dw as usize, dh as usize);
            let from_stride = tile.frame.row_bytes as usize;
            for row in 0..dh {
                let src = (tile.source.top as usize + (row * 2 + 1) * sh / (dh * 2)) * from_stride
                    + tile.source.left as usize * 4;
                let dst = (tile.destination.top as usize + row) * stride
                    + tile.destination.left as usize * 4;
                let input = &tile.frame.bytes[src..src + sw * 4];
                let output = &mut pixels[dst..dst + dw * 4];
                if sw == dw {
                    output.copy_from_slice(input);
                } else {
                    for (column, pixel) in output.chunks_exact_mut(4).enumerate() {
                        let from = ((column * 2 + 1) * sw / (dw * 2)) * 4;
                        pixel.copy_from_slice(&input[from..from + 4]);
                    }
                }
            }
        }
        Ok(())
    }

    #[cfg(test)]
    fn pixels(&self) -> Result<Vec<u8>, Status> {
        let (_, length) = packed_bgra_layout(self.layout.width, self.layout.height)?;
        let mut pixels = vec![0; length];
        self.crop_into(&mut pixels)?;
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
