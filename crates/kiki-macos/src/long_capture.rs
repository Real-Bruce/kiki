pub(crate) mod live;
use std::sync::Arc;

use kiki_core::geometry::PixelRect;

use crate::desktop::{Desktop, desktop_rect, logical_rect};
use crate::engine::Status;
use crate::window_targets::PointRect;

/// Quartz points are used for hit testing. Both pixel rectangles are in
/// native display coordinates, with exactly the same horizontal extent.
#[derive(Clone, Copy)]
pub(crate) struct Region {
    pub display_id: u32,
    pub screen: PointRect,
    pub rotation: f64,
    pub native_size: (u32, u32),
    pub selection: PixelRect,
    pub output: PixelRect,
    pub capture: PixelRect,
}

pub(crate) enum LongSetup {
    SelectOutput {
        desktop: Arc<Desktop>,
        reference: bool,
    },
    SelectReference {
        desktop: Arc<Desktop>,
        region: Region,
    },
    Ready(Region),
}

impl LongSetup {
    pub fn new(desktop: Arc<Desktop>, selection: Option<PixelRect>, reference: bool) -> Self {
        let mut setup = Self::SelectOutput { desktop, reference };
        if let Some(selection) = selection {
            setup.choose_output(selection);
        }
        setup
    }

    fn choose_output(&mut self, selection: PixelRect) {
        let Self::SelectOutput { desktop, reference } = self else {
            return;
        };
        let points = logical_rect(selection);
        let Some(frame) = desktop
            .frames
            .iter()
            .find(|frame| frame.bounds.intersection(points) == Some(points))
        else {
            return;
        };
        let output = frame.pixels(points);
        if output.size().is_none() {
            return;
        }
        let region = Region {
            display_id: frame.display_id,
            screen: frame.bounds,
            rotation: frame.rotation,
            native_size: (frame.width, frame.height),
            selection,
            output,
            capture: output,
        };
        *self = if *reference {
            Self::SelectReference {
                desktop: desktop.clone(),
                region,
            }
        } else {
            Self::Ready(region)
        };
    }

    pub fn select(&mut self, points: PointRect) -> Result<(), Status> {
        let rect = desktop_rect(points)?;
        match self {
            Self::SelectOutput { .. } => self.choose_output(rect),
            Self::SelectReference { desktop, region } => {
                let frame = desktop.display(region.display_id)?;
                let points = logical_rect(rect);
                if frame.bounds.intersection(points) == Some(points)
                    && rect.intersection(region.selection) == Some(region.selection)
                {
                    // Side margins may contain independently scrolling panes.
                    let reference = frame.pixels(points);
                    let capture = PixelRect {
                        left: region.output.left,
                        right: region.output.right,
                        ..reference
                    };
                    *self = Self::Ready(Region { capture, ..*region });
                }
            }
            Self::Ready(_) => return Err(Status::Busy),
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::desktop::Frame;
    use kiki_core::{
        image::Image,
        long_image::{Step, Stitcher},
    };

    fn desktop() -> Arc<Desktop> {
        let mut frame = Frame::new(vec![0; 400 * 200 * 4], 400, 200, 1600, 7).unwrap();
        frame.bounds = PointRect::from_size(-200., -50., 200., 100.).unwrap();
        Arc::new(Desktop::new(vec![frame], None).unwrap())
    }

    #[test]
    fn reference_on_negative_retina_display_crops_sides_and_exports_only_output_rows() {
        let desktop = desktop();
        let output = PointRect::from_size(-180., -20., 40., 30.).unwrap();
        let mut setup = LongSetup::new(desktop.clone(), Some(desktop_rect(output).unwrap()), true);
        for invalid in [
            PointRect::from_size(-201., -40., 150., 80.).unwrap(),
            PointRect::from_size(-179., -40., 120., 80.).unwrap(),
            PointRect::from_size(-190., -19., 100., 59.).unwrap(),
        ] {
            setup.select(invalid).unwrap();
            assert!(matches!(setup, LongSetup::SelectReference { .. }));
        }
        let reference = PointRect::from_size(-200., -40., 180., 80.).unwrap();
        setup.select(reference).unwrap();
        assert_eq!(setup.select(reference), Err(Status::Busy));
        let LongSetup::Ready(region) = setup else {
            panic!("reference rejected")
        };
        assert_eq!(Arc::strong_count(&desktop), 1);
        assert_eq!(region.display_id, 7);
        assert_eq!(
            region.capture,
            PixelRect {
                left: 40,
                top: 20,
                right: 120,
                bottom: 180
            }
        );
        assert_eq!(
            region.output,
            PixelRect {
                left: 40,
                top: 60,
                right: 120,
                bottom: 120
            }
        );
        let make = |offset: u8| {
            let mut image = Image::new(region.capture).unwrap();
            for (y, row) in image.pixels_mut().chunks_exact_mut(80 * 4).enumerate() {
                row.fill(y as u8 + offset + 20);
            }
            image
        };
        let mut stitch = Stitcher::with_output(make(0), region.output).unwrap();
        assert_eq!(stitch.accept_auto(&make(60)).unwrap(), Step::Unmatched);
        assert_eq!(stitch.accept_auto(&make(35)).unwrap(), Step::Added);
        let image = stitch.into_image();
        assert_eq!(image.bounds().size(), Some((80, 95)));
        for (y, row) in image.pixels().chunks_exact(80 * 4).enumerate() {
            assert!(row.iter().all(|&v| v == 60 + y as u8));
        }
    }

    #[test]
    fn invalid_and_subpixel_regions_do_not_lock_in_a_clipped_selection() {
        let mut setup = LongSetup::new(desktop(), None, false);
        let invalid = PointRect::from_size(-80., 0., 40., 10.).unwrap();
        assert_eq!(
            setup.select(PointRect {
                top: f64::NAN,
                ..invalid
            }),
            Err(Status::Invalid)
        );
        setup
            .select(PointRect::from_size(-40., 0., 0.1, 20.).unwrap())
            .unwrap();
        assert!(matches!(setup, LongSetup::SelectOutput { .. }));
        setup
            .select(PointRect::from_size(-40., 0., 41., 20.).unwrap())
            .unwrap();
        assert!(matches!(setup, LongSetup::SelectOutput { .. }));
        setup
            .select(PointRect::from_size(-40., 0., 40., 20.).unwrap())
            .unwrap();
        let LongSetup::Ready(region) = setup else {
            panic!("valid selection rejected")
        };
        assert_eq!(region.output, region.capture);
    }
}
