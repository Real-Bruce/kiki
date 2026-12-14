use std::sync::Arc;

use kiki_core::{
    geometry::PixelRect,
    selection::{PixelPoint, Selection},
};

use crate::engine::{Frame, Status};

#[derive(Clone, Copy)]
pub(crate) struct DisplayMap {
    x_scale: f64,
    y_scale: f64,
    bounds: PixelRect,
}

impl DisplayMap {
    fn new(bounds: PixelRect, width: f64, height: f64) -> Result<Self, Status> {
        let (pixels_wide, pixels_high) = bounds.size().ok_or(Status::Invalid)?;
        let x_scale = f64::from(pixels_wide) / width;
        let y_scale = f64::from(pixels_high) / height;
        if ![x_scale, y_scale]
            .into_iter()
            .all(|scale| (0.01..=64.0).contains(&scale))
        {
            return Err(Status::Invalid);
        }
        Ok(Self {
            x_scale,
            y_scale,
            bounds,
        })
    }

    pub(crate) fn point(self, x: f64, y: f64) -> Result<PixelPoint, Status> {
        if !x.is_finite() || !y.is_finite() {
            return Err(Status::Invalid);
        }
        Ok(PixelPoint {
            x: (x * self.x_scale)
                .round()
                .clamp(0.0, f64::from(self.bounds.right)) as i32,
            y: (y * self.y_scale)
                .round()
                .clamp(0.0, f64::from(self.bounds.bottom)) as i32,
        })
    }

    fn hit_radius(self) -> i32 {
        (5.0 * self.x_scale.max(self.y_scale)).round().max(1.0) as i32
    }
}

pub(crate) struct Document {
    pub(crate) frame: Arc<Frame>,
    map: Option<DisplayMap>,
    selection: Selection,
}

impl Document {
    pub(crate) fn new(frame: Arc<Frame>) -> Result<Self, Status> {
        let bounds = PixelRect {
            left: 0,
            top: 0,
            right: i32::try_from(frame.width).map_err(|_| Status::Invalid)?,
            bottom: i32::try_from(frame.height).map_err(|_| Status::Invalid)?,
        };
        Ok(Self {
            frame,
            map: None,
            selection: Selection::new(bounds),
        })
    }

    pub(crate) fn configure(
        &mut self,
        display_id: u32,
        width: f64,
        height: f64,
    ) -> Result<(), Status> {
        if self.frame.display_id != display_id {
            return Err(Status::Invalid);
        }
        let bounds = PixelRect {
            left: 0,
            top: 0,
            right: self.frame.width as i32,
            bottom: self.frame.height as i32,
        };
        self.map = Some(DisplayMap::new(bounds, width, height)?);
        Ok(())
    }

    pub(crate) fn drag(&mut self, phase: u32, x: f64, y: f64) -> Result<(), Status> {
        let map = self.map.ok_or(Status::Invalid)?;
        let point = map.point(x, y)?;
        match phase {
            1 => self.selection.begin(point, map.hit_radius()),
            2 => self.selection.update(point),
            3 => {
                self.selection.update(point);
                // Preserve a valid 1 px drag even below the shared window-click threshold.
                self.selection.finish(point, self.selection.rect);
            }
            _ => return Err(Status::Invalid),
        }
        Ok(())
    }

    pub(crate) fn selection(&self) -> Option<PixelRect> {
        self.selection.rect
    }

    pub(crate) fn cancel_gesture(&mut self) -> bool {
        self.selection.cancel_drag()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reverse_retina_selection_crosses_edges_and_clamps() {
        let frame = Frame::new(vec![0; 1600 * 600 * 4], 1600, 600, 6400, 42).unwrap();
        let mut doc = Document::new(Arc::new(frame)).unwrap();
        assert_eq!(doc.configure(99, 800.0, 300.0), Err(Status::Invalid));
        assert_eq!(doc.configure(42, f64::NAN, 300.0), Err(Status::Invalid));
        doc.configure(42, 800.0, 300.0).unwrap();
        doc.drag(1, 600.0, 250.0).unwrap();
        doc.drag(3, 76.0, 66.0).unwrap();
        let selection = doc.selection().unwrap();
        assert_eq!(selection.size(), Some((1048, 368)));
        doc.drag(1, 600.0, 140.0).unwrap();
        doc.drag(2, 1200.0, 140.0).unwrap();
        assert_eq!(doc.selection().unwrap().right, 1600);
        assert!(doc.cancel_gesture());
        assert_eq!(doc.selection(), Some(selection));
        assert_eq!(doc.drag(2, f64::INFINITY, 1.0), Err(Status::Invalid));
    }

    #[test]
    fn one_pixel_selection_survives_mouse_up_on_a_one_x_display() {
        let frame = Frame::new(vec![0; 400], 10, 10, 40, 42).unwrap();
        let mut doc = Document::new(Arc::new(frame)).unwrap();
        doc.configure(42, 10.0, 10.0).unwrap();
        doc.drag(1, 9.0, 9.0).unwrap();
        doc.drag(3, 10.0, 10.0).unwrap();
        assert_eq!(doc.selection().unwrap().size(), Some((1, 1)));
    }
}
