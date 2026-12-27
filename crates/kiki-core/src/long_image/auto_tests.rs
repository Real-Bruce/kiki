use super::*;

// Store the absolute document row in every pixel, independent of the matcher.
fn numbered(top: u16, height: u16) -> Image {
    let mut image = Image::new(PixelRect {
        left: 0,
        top: 0,
        right: 96,
        bottom: i32::from(height),
    })
    .unwrap();
    let stride = image.stride() as usize;
    for (number, row) in (top..).zip(image.pixels_mut().chunks_exact_mut(stride)) {
        let [lo, hi] = number.to_le_bytes();
        for (x, pixel) in row.chunks_exact_mut(4).enumerate() {
            pixel.copy_from_slice(&[lo, hi, x as u8, 255]);
        }
    }
    image
}

fn check_rows(image: &Image, top: u16, height: u16) {
    assert_eq!(image.bounds().size(), Some((96, height.into())));
    for (y, row) in image.pixels().chunks_exact(96 * 4).enumerate() {
        for (x, pixel) in row.chunks_exact(4).enumerate() {
            assert_eq!(
                u16::from_le_bytes([pixel[0], pixel[1]]),
                top + y as u16,
                "row {y}, column {x}"
            );
            assert_eq!(&pixel[2..], &[x as u8, 255]);
        }
    }
}

#[test]
fn fast_scroll_rollback_idle_and_recovery_preserve_every_row() {
    let mut stitch = Stitcher::new(numbered(0, 100)).unwrap();
    for (top, step, viewed, height) in [
        (75, Step::Added, 75, 175),
        (151, Step::Unmatched, 75, 175),
        (800, Step::Unmatched, 75, 175),
        (126, Step::Added, 126, 226),
        (181, Step::Added, 181, 281),
        (4, Step::Known, 4, 281),
        (4, Step::Known, 4, 281),
        (112, Step::Known, 112, 281),
        (181, Step::Known, 181, 281),
        (220, Step::Added, 220, 320),
        (220, Step::Known, 220, 320),
        (220, Step::Known, 220, 320),
    ] {
        assert_eq!(
            stitch.accept_auto(&numbered(top, 100)).unwrap(),
            step,
            "top {top}"
        );
        assert_eq!(stitch.viewport(), (viewed, 100));
        check_rows(stitch.image(), 0, height);
    }
    assert!(stitch.accept_auto(&numbered(240, 99)).is_err());
    assert_eq!(stitch.viewport(), (220, 100));
    check_rows(&stitch.into_image(), 0, 320);
}

#[test]
fn elastic_bands_at_both_edges_do_not_enter_the_document() {
    let mut stitch = Stitcher::new(numbered(0, 100)).unwrap();
    let mut top = numbered(0, 100);
    let band = 8 * top.stride() as usize;
    let len = top.pixels().len();
    top.pixels_mut().copy_within(..len - band, band);
    top.pixels_mut()[..band].fill(235);
    assert_eq!(stitch.accept_auto(&top).unwrap(), Step::Unmatched);
    assert_eq!(stitch.accept_auto(&numbered(0, 100)).unwrap(), Step::Known);
    assert_eq!(stitch.accept_auto(&numbered(60, 100)).unwrap(), Step::Added);
    let mut bottom = numbered(68, 100);
    bottom.pixels_mut()[len - band..].fill(235);
    assert_eq!(stitch.accept_auto(&bottom).unwrap(), Step::Unmatched);
    assert_eq!(stitch.viewport(), (60, 100));
    assert_eq!(stitch.accept_auto(&numbered(60, 100)).unwrap(), Step::Known);
    check_rows(stitch.image(), 0, 160);
    assert_eq!(stitch.accept_auto(&numbered(68, 100)).unwrap(), Step::Added);
    check_rows(&stitch.into_image(), 0, 168);
}

#[test]
fn a_seam_in_each_direction_is_ambiguous_even_before_the_first_scroll() {
    // Period 120. The same pixels can mean either +60 or -60.
    let mut stitch = Stitcher::new(numbered(0, 100)).unwrap();
    let mut page = numbered(60, 100);
    let split = 60 * page.stride() as usize;
    page.pixels_mut()[split..].copy_from_slice(numbered(0, 40).pixels());
    assert_eq!(stitch.accept_auto(&page).unwrap(), Step::Unmatched);
    page.pixels_mut()[split + 12] ^= 1;
    assert_eq!(stitch.accept_auto(&page).unwrap(), Step::Unmatched);
    assert_eq!(stitch.viewport(), (0, 100));
    check_rows(stitch.image(), 0, 100);
}

#[test]
fn exact_tail_cannot_win_over_known_or_repainted_history() {
    let mut stitch = Stitcher::new(numbered(0, 100)).unwrap();
    let mut page = numbered(60, 100);
    let split = 64 * page.stride() as usize;
    page.pixels_mut()[split..].copy_from_slice(numbered(0, 36).pixels());
    // Seed a repeated section with a known direction, then remove that hint.
    assert_eq!(stitch.accept(&page, true).unwrap(), Step::Added);
    let mut previous = numbered(0, 100);
    for repaint in [false, true] {
        if repaint {
            previous.pixels_mut()[split + 80] ^= 1;
        }
        assert_eq!(stitch.accept_auto(&previous).unwrap(), Step::Unmatched);
        assert_eq!(stitch.viewport(), (60, 100));
        assert_eq!(stitch.image().bounds().bottom, 160);
    }
}

#[test]
fn blank_or_periodic_frames_never_guess_an_offset() {
    for period in [1, 8] {
        let pattern = |shift| {
            let mut frame = numbered(0, 100);
            for (y, row) in frame.pixels_mut().chunks_exact_mut(96 * 4).enumerate() {
                row.fill(((y + shift) % period) as u8);
            }
            frame
        };
        let mut stitch = Stitcher::new(pattern(0)).unwrap();
        assert_eq!(stitch.accept_auto(&pattern(0)).unwrap(), Step::Known);
        let mut changed = pattern(3);
        changed.pixels_mut()[99 * 96 * 4..].fill(255);
        assert_eq!(stitch.accept_auto(&changed).unwrap(), Step::Unmatched);
        assert_eq!(stitch.viewport(), (0, 100));
        assert_eq!(stitch.image().pixels(), pattern(0).pixels());
    }
}

#[test]
fn small_repaints_are_tolerated_but_large_dynamic_regions_pause() {
    let mut stitch = Stitcher::new(numbered(0, 100)).unwrap();
    let mut next = numbered(45, 100);
    let stride = next.stride() as usize;
    next.pixels_mut()[stride..stride * 30].fill(0);
    assert_eq!(stitch.accept_auto(&next).unwrap(), Step::Unmatched);
    check_rows(stitch.image(), 0, 100);
    for (top, step) in [(45, Step::Added), (15, Step::Known), (90, Step::Added)] {
        let mut page = numbered(top, 100);
        page.pixels_mut()[stride..stride * 2].fill(0);
        assert_eq!(stitch.accept_auto(&page).unwrap(), step);
        assert_eq!(stitch.viewport(), (usize::from(top), 100));
    }
    check_rows(&stitch.into_image(), 0, 190);
}

#[test]
fn reference_match_requires_contiguous_output_and_excludes_reference_rows() {
    let first = numbered(0, 180);
    let output = PixelRect {
        top: 40,
        bottom: 80,
        ..first.bounds()
    };
    let mut stitch = Stitcher::with_output(first, output).unwrap();
    assert_eq!(
        stitch.accept_auto(&numbered(40, 180)).unwrap(),
        Step::Unmatched
    );
    for top in [39, 70, 100] {
        assert_eq!(
            stitch.accept_auto(&numbered(top, 180)).unwrap(),
            Step::Added
        );
    }
    assert_eq!(stitch.accept_auto(&numbered(22, 180)).unwrap(), Step::Known);
    assert_eq!(stitch.viewport(), (22, 40));
    check_rows(&stitch.into_image(), 40, 140);
}

#[test]
fn reference_detail_keeps_a_short_selection_moving_across_blank_space() {
    let mut source = numbered(0, 400);
    let stride = source.stride() as usize;
    source.pixels_mut()[140 * stride..280 * stride].fill(240);
    let frame = |top| {
        source
            .region(PixelRect {
                top,
                bottom: top + 200,
                ..source.bounds()
            })
            .unwrap()
    };
    let output = PixelRect {
        top: 120,
        bottom: 160,
        ..source.bounds()
    };
    let mut stitch = Stitcher::with_output(frame(0), output).unwrap();
    for top in (20..=160).step_by(20) {
        assert_eq!(
            stitch.accept_auto(&frame(top)).unwrap(),
            Step::Added,
            "top {top}"
        );
    }
    let expected = source
        .region(PixelRect {
            bottom: 320,
            ..output
        })
        .unwrap();
    assert_eq!(stitch.into_image().pixels(), expected.pixels());
}

#[test]
fn height_and_byte_caps_are_independent_and_require_whole_rows() {
    for (width, last) in [(96, 32768), (2048, 32768), (4096, 16384), (4097, 16380)] {
        assert!(Stitcher::fits_frame(width, last - 1));
        assert!(Stitcher::fits_frame(width, last));
        assert!(!Stitcher::fits_frame(width, last + 1));
    }
    assert!(!Stitcher::fits_frame(u32::MAX, 1));
    assert!(!Stitcher::fits_frame(0, 100));
    assert!(!Stitcher::fits_frame(1, 0));
}

#[test]
fn real_twelve_mib_document_reaches_the_exact_height_and_stays_intact() {
    let mut stitch = Stitcher::new(numbered(0, 8192)).unwrap();
    for top in (4096..=24576).step_by(4096) {
        assert!(!stitch.at_limit());
        assert_eq!(
            stitch.accept_auto(&numbered(top, 8192)).unwrap(),
            Step::Added
        );
    }
    assert!(stitch.at_limit());
    assert_eq!(
        stitch.accept_auto(&numbered(24577, 8192)).unwrap(),
        Step::Limit
    );
    assert_eq!(stitch.viewport(), (24576, 8192));
    check_rows(&stitch.into_image(), 0, 32768);
}
