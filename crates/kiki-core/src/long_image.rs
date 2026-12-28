mod repaint;

use super::{geometry::PixelRect, image::Image, selection::PixelPoint};

const MAX_HEIGHT: usize = 32_768;
const MAX_BYTES: usize = 256 * 1024 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Step {
    Added,
    Known,
    Unmatched,
    Limit,
}

pub struct Stitcher {
    image: Image,
    rows: Vec<RowKey>,
    frame_height: usize,
    viewed: usize,
    output_top: usize,
    output_bottom: usize,
}

type RowKey = [u64; 3];

fn fingerprint(row: &[u8]) -> RowKey {
    let width = row.len() / 4;
    let inset = (width / 16).min(48);
    let body = width - 2 * inset;
    std::array::from_fn(|lane| {
        let start = inset + body * lane / 3;
        let end = inset + body * (lane + 1) / 3;
        (start..end)
            .step_by(((end - start) / 32).max(1))
            .fold(0xcbf29ce484222325, |hash, x| {
                let i = x * 4;
                let rgb = u32::from_le_bytes([row[i], row[i + 1], row[i + 2], row[i + 3]]);
                (hash ^ u64::from(rgb)).wrapping_mul(0x100000001b3)
            })
    })
}

fn matching_lanes(a: RowKey, b: RowKey) -> usize {
    a.into_iter().zip(b).filter(|(a, b)| a == b).count()
}

fn detail_prefix_len(rows: impl IntoIterator<Item = RowKey>) -> Option<usize> {
    let mut distinct = [None; 4];
    for (y, row) in rows.into_iter().enumerate() {
        if distinct.contains(&Some(row)) {
            continue;
        }
        if let Some(slot) = distinct.iter_mut().find(|slot| slot.is_none()) {
            *slot = Some(row);
            if distinct[3].is_some() {
                return Some(y + 1);
            }
        }
    }
    None
}

fn exact_detail_prefix_len(rows: &[RowKey]) -> usize {
    let varied = detail_prefix_len(rows.iter().copied()).unwrap_or(rows.len() + 1);
    let mut first_edge = None;
    // Two separated, wide transitions can anchor an exact seam even if the
    // overlap has few colors. A single edge or a thin isolated row cannot.
    for (y, pair) in rows[..varied.min(rows.len())].windows(2).enumerate() {
        if matching_lanes(pair[0], pair[1]) <= 1 {
            let first = *first_edge.get_or_insert(y);
            if y - first >= 2 {
                return y + 2;
            }
        }
    }
    varied
}

fn coarse_match(old: &[RowKey], new: &[RowKey], changes: &[usize]) -> bool {
    let changes = &changes[..changes.partition_point(|&y| y < old.len())];
    let samples = changes.len().min(24);
    if samples < 3 {
        return false;
    }
    let mut checked = 0;
    let mut matched = 0;
    for n in 0..samples {
        let y = changes[n * changes.len() / samples];
        for lane in 0..3 {
            if new[y - 1][lane] != new[y][lane] {
                checked += 1;
                matched += usize::from(
                    new[y - 1][lane] == old[y - 1][lane] && new[y][lane] == old[y][lane],
                );
            }
        }
    }
    matched * 100 >= checked * 68
}

fn reliable_overlap(old: &[RowKey], new: &[RowKey]) -> bool {
    let mut matched = 0;
    let mut transitions = 0;
    let mut aligned_transitions = 0;
    for (y, (a, b)) in old.iter().zip(new).enumerate() {
        matched += matching_lanes(*a, *b);
        if y == 0 {
            continue;
        }
        for lane in 0..3 {
            let previous = old[y - 1][lane];
            let incoming = new[y - 1][lane];
            if previous != a[lane] || incoming != b[lane] {
                transitions += 1;
                aligned_transitions += usize::from(previous == incoming && a[lane] == b[lane]);
            }
        }
    }
    // Flat background alone cannot establish a seam. Most changes between consecutive
    // rows must align as well, and there must be several distinct matching rows.
    matched * 100 >= old.len() * 3 * 94
        && aligned_transitions >= 6
        && aligned_transitions * 100 >= transitions * 80
        && detail_prefix_len(
            old.iter()
                .zip(new)
                .filter_map(|(a, b)| (a == b).then_some(*a)),
        )
        .is_some()
}

fn row_limit(stride: usize) -> usize {
    MAX_HEIGHT.min(MAX_BYTES.checked_div(stride).unwrap_or_default())
}

impl Stitcher {
    /// Check a tightly packed BGRA frame before requesting a stream or allocating pixels.
    pub fn fits_frame(width: u32, height: u32) -> bool {
        height != 0
            && width
                .checked_mul(4)
                .is_some_and(|stride| height as usize <= row_limit(stride as usize))
    }

    pub fn at_limit(&self) -> bool {
        self.rows.len() >= row_limit(self.image.stride() as usize)
    }

    #[cfg(any(test, feature = "test-support"))]
    pub fn new(image: Image) -> Result<Self, String> {
        let output = image.bounds();
        Self::with_output(image, output)
    }

    pub fn with_output(image: Image, output: PixelRect) -> Result<Self, String> {
        let bounds = image.bounds();
        if bounds.intersection(output) != Some(output)
            || bounds.left != output.left
            || bounds.right != output.right
        {
            return Err("拼接参考区必须覆盖原截图选区".into());
        }
        let (width, height) = image.bounds().size().ok_or("无效长截图尺寸")?;
        if !Self::fits_frame(width, height) {
            return Err("选区超过长截图像素上限".into());
        }
        let mut rows = Vec::new();
        rows.try_reserve_exact(MAX_HEIGHT)
            .map_err(|_| "没有足够内存建立拼接索引")?;
        rows.extend(
            image
                .pixels()
                .chunks_exact(image.stride() as usize)
                .map(fingerprint),
        );
        Ok(Self {
            image,
            rows,
            frame_height: height as usize,
            viewed: 0,
            output_top: (i64::from(output.top) - i64::from(bounds.top)) as usize,
            output_bottom: (i64::from(output.bottom) - i64::from(bounds.top)) as usize,
        })
    }

    #[cfg(any(test, feature = "test-support"))]
    pub fn image(&self) -> &Image {
        &self.image
    }

    pub fn output_bounds(&self) -> PixelRect {
        let bounds = self.image.bounds();
        PixelRect {
            top: bounds.top + self.output_top as i32,
            bottom: bounds.bottom - (self.frame_height - self.output_bottom) as i32,
            ..bounds
        }
    }

    pub fn thumbnail(&self) -> Result<Image, String> {
        thumbnail_region(&self.image, self.output_bounds())
    }

    pub fn into_image(mut self) -> Image {
        let output = self.output_bounds();
        self.image.trim_rows(output);
        self.image
    }

    pub fn viewport(&self) -> (usize, usize) {
        (self.viewed, self.output_bottom - self.output_top)
    }

    /// The Windows caller supplies the direction of the forwarded wheel event.
    pub fn accept(&mut self, frame: &Image, down: bool) -> Result<Step, String> {
        self.observe(frame, Some(down))
    }

    /// Match without input events. A rollback can move the viewport but never
    /// extends the document. Ambiguous motion leaves both unchanged.
    pub fn accept_auto(&mut self, frame: &Image) -> Result<Step, String> {
        self.observe(frame, None)
    }

    fn observe(&mut self, frame: &Image, down: Option<bool>) -> Result<Step, String> {
        let stride = self.image.stride() as usize;
        let height = self.frame_height;
        if frame.stride() as usize != stride || frame.pixels().len() != stride * height {
            return Err("长截图视口尺寸已变化".into());
        }
        let data = frame.pixels();
        if self.image.pixels()[self.viewed * stride..(self.viewed + height) * stride] == *data {
            return Ok(Step::Known);
        }
        let mut hashes = Vec::new();
        hashes
            .try_reserve_exact(height)
            .map_err(|_| "没有足够内存匹配长截图")?;
        hashes.extend(data.chunks_exact(stride).map(fingerprint));
        let Some(offset) = self.locate(frame, &hashes, down)? else {
            return Ok(Step::Unmatched);
        };
        self.commit(data, &hashes, offset)
    }

    fn locate(
        &self,
        frame: &Image,
        hashes: &[RowKey],
        down: Option<bool>,
    ) -> Result<Option<usize>, String> {
        let height = self.frame_height;
        let min_overlap = (height / 4).max(12);
        let end = self.rows.len().saturating_sub(min_overlap);
        let offsets = match down {
            Some(true) => self.viewed..=end,
            Some(false) => 0..=self.viewed,
            None => 0..=end,
        };
        let document = Band {
            rows: &self.rows,
            pixels: self.image.pixels(),
        };
        let incoming = Band {
            rows: hashes,
            pixels: frame.pixels(),
        };
        let output_height = self.output_bottom - self.output_top;
        let search = Search {
            stride: frame.stride() as usize,
            min_overlap,
            allow_repaint: output_height == height && frame.stride() >= 64 * 4,
            automatic: down.is_none(),
        };
        let Alignment::Unique(offset) = search.find(document, incoming, offsets)? else {
            return Ok(None);
        };
        let overlap = self.rows.len() - offset;
        if overlap < height && search.automatic {
            // A reverse scroll past the initial viewport can also look like a
            // forward seam on periodic pages. Test the opposite overlap without
            // ever prepending rows or mutating the current viewport.
            let first = Band {
                rows: &self.rows[..height],
                pixels: &self.image.pixels()[..frame.pixels().len()],
            };
            if search.find(incoming, first, 1..=height.saturating_sub(min_overlap))?
                != Alignment::None
            {
                return Ok(None);
            }
            // A solid strip at the output edge can be elastic overscroll.
            // A taller reference can independently align a blank output, and
            // its bottom edge is outside the exported viewport.
            let tail = &incoming.pixels[overlap * search.stride..];
            if self.output_bottom == height && tail.chunks_exact(4).all(|pixel| pixel == &tail[..4])
            {
                return Ok(None);
            }
        }
        Ok(Some(offset))
    }

    fn commit(&mut self, data: &[u8], hashes: &[RowKey], offset: usize) -> Result<Step, String> {
        let height = self.frame_height;
        let overlap = self.rows.len() - offset;
        if overlap >= height {
            self.viewed = offset;
            return Ok(Step::Known);
        }
        let stride = self.image.stride() as usize;
        let new_rows = height - overlap;
        // A reference can match across a gap larger than the output viewport.
        if new_rows >= self.output_bottom - self.output_top {
            return Ok(Step::Unmatched);
        }
        let max_rows = row_limit(stride);
        if self.rows.len() + new_rows > max_rows {
            return Ok(Step::Limit);
        }
        self.image
            .append_rows(&data[overlap * stride..], max_rows * stride)?;
        self.rows.extend_from_slice(&hashes[overlap..]);
        self.viewed = offset;
        Ok(Step::Added)
    }
}

#[derive(Clone, Copy)]
struct Band<'a> {
    rows: &'a [RowKey],
    pixels: &'a [u8],
}

#[derive(Debug, PartialEq, Eq)]
enum Alignment {
    None,
    Unique(usize),
    Ambiguous,
}

struct Search {
    stride: usize,
    min_overlap: usize,
    allow_repaint: bool,
    automatic: bool,
}

impl Search {
    fn find(
        &self,
        document: Band<'_>,
        incoming: Band<'_>,
        offsets: std::ops::RangeInclusive<usize>,
    ) -> Result<Alignment, String> {
        let hashes = incoming.rows;
        let height = hashes.len();
        let stride = self.stride;
        let mut found = Alignment::None;
        let exact_detail = exact_detail_prefix_len(hashes);
        for offset in offsets.clone() {
            let overlap = (document.rows.len() - offset).min(height);
            if overlap < exact_detail
                || document.rows[offset] != hashes[0]
                || document.rows[offset + overlap - 1] != hashes[overlap - 1]
                || document.rows[offset + overlap / 2] != hashes[overlap / 2]
                || document.rows[offset..offset + overlap] != hashes[..overlap]
                || document.pixels[offset * stride..(offset + overlap) * stride]
                    != incoming.pixels[..overlap * stride]
            {
                continue;
            }
            if found != Alignment::None {
                return Ok(Alignment::Ambiguous);
            }
            found = Alignment::Unique(offset);
        }

        // With no direction hint, even an exact tail must compete with a
        // slightly repainted known viewport. Keep the directed fast path.
        if !self.allow_repaint || (!self.automatic && found != Alignment::None) {
            return Ok(found);
        }
        let mut changes = Vec::new();
        changes
            .try_reserve_exact(height)
            .map_err(|_| "没有足够内存检查长截图接缝")?;
        changes.extend((1..height).filter(|&y| hashes[y - 1] != hashes[y]));
        let repaint = self
            .automatic
            .then(|| repaint::Repaint::new(incoming.pixels, stride))
            .transpose()?;
        let mut plausible = 0;
        for offset in offsets {
            let overlap = (document.rows.len() - offset).min(height);
            if overlap < self.min_overlap || found == Alignment::Unique(offset) {
                continue;
            }
            let old = &document.rows[offset..offset + overlap];
            let new = &hashes[..overlap];
            let pixels = &document.pixels[offset * stride..(offset + overlap) * stride];
            let hash_candidate = coarse_match(old, new, &changes);
            let edge_candidate = repaint.as_ref().filter(|check| check.plausible(pixels));
            if !hash_candidate && edge_candidate.is_none() {
                continue;
            }
            plausible += 1;
            if plausible > 64 {
                return Ok(Alignment::Ambiguous);
            }
            if (hash_candidate && reliable_overlap(old, new))
                || edge_candidate.is_some_and(|check| check.aligned(pixels))
            {
                if found != Alignment::None {
                    return Ok(Alignment::Ambiguous);
                }
                found = Alignment::Unique(offset);
            }
        }
        Ok(found)
    }
}

#[cfg(any(test, feature = "test-support"))]
pub fn thumbnail(source: &Image) -> Result<Image, String> {
    thumbnail_region(source, source.bounds())
}

fn thumbnail_region(source: &Image, bounds: PixelRect) -> Result<Image, String> {
    let (width, height) = bounds.size().ok_or("无效长图预览尺寸")?;
    let divisor = width.div_ceil(160).max(height.div_ceil(1000)).max(1);
    source.downsample_region(bounds, width.div_ceil(divisor), height.div_ceil(divisor))
}
#[derive(Clone, Copy)]
pub struct View {
    pub canvas: PixelRect,
    pub scale: f32,
    pub offset: i32,
    pub document: PixelRect,
}

impl View {
    pub fn new(canvas: PixelRect, document: PixelRect) -> Option<Self> {
        let (width, _) = canvas.size()?;
        let (doc_width, _) = document.size()?;
        let scale = (width as f32 / doc_width as f32).min(1.);
        let fitted = (doc_width as f32 * scale).round() as i32;
        let left = canvas.left + (width as i32 - fitted) / 2;
        Some(Self {
            canvas: PixelRect {
                left,
                right: left + fitted,
                ..canvas
            },
            scale,
            offset: 0,
            document,
        })
    }
    pub fn visible_rows(self) -> i32 {
        ((self.canvas.bottom - self.canvas.top) as f32 / self.scale).ceil() as i32
    }
    pub fn max_offset(self) -> i32 {
        (self.document.bottom - self.document.top)
            .saturating_sub(self.visible_rows())
            .max(0)
    }
    pub fn band(self) -> PixelRect {
        let top = self.document.top + self.offset;
        PixelRect {
            top,
            bottom: top
                .saturating_add(self.visible_rows())
                .min(self.document.bottom),
            ..self.document
        }
    }
    pub fn to_document(self, point: PixelPoint) -> PixelPoint {
        PixelPoint {
            x: self.document.left
                + ((point.x - self.canvas.left) as f32 / self.scale).floor() as i32,
            y: self.document.top
                + self.offset
                + ((point.y - self.canvas.top) as f32 / self.scale).floor() as i32,
        }
    }
    pub fn to_screen(self, point: PixelPoint) -> PixelPoint {
        PixelPoint {
            x: self.canvas.left
                + ((point.x - self.document.left) as f32 * self.scale).round() as i32,
            y: self.canvas.top
                + ((point.y - self.document.top - self.offset) as f32 * self.scale).round() as i32,
        }
    }
}

#[cfg(any(test, feature = "test-support"))]
pub fn fixture(width: i32, top: i32, height: i32) -> Image {
    let Ok(mut image) = Image::new(PixelRect {
        left: 0,
        top: 0,
        right: width,
        bottom: height,
    }) else {
        unreachable!("fixture dimensions are bounded constants");
    };
    for (i, pixel) in image.pixels_mut().chunks_exact_mut(4).enumerate() {
        let y = (i / width as usize) as u32 + top as u32;
        let x = (i % width as usize) as u32;
        let color = y.wrapping_mul(2654435761) ^ x.wrapping_mul(2166136261);
        let [b, g, r, _] = color.to_le_bytes();
        pixel.copy_from_slice(&[b, g, r, 255]);
    }
    image
}

#[cfg(test)]
mod tests {
    use super::*;

    fn document_view(top: usize, scrollbar: usize) -> Image {
        let width = 480;
        let mut image = fixture(width, 0, 280);
        for (y, row) in image
            .pixels_mut()
            .chunks_exact_mut(width as usize * 4)
            .enumerate()
        {
            let line = (top + y) / 19;
            let within_line = (top + y) % 19;
            for (x, px) in row.chunks_exact_mut(4).enumerate() {
                let ink = within_line < 10
                    && x > 30
                    && x < 150 + (line * 97 % 270)
                    && (x + line * 5 + within_line * 11) % 23 > 5;
                let slider = x > 469 && (scrollbar..scrollbar + 28).contains(&y);
                let gray = if ink || slider { 30 } else { 250 };
                px.copy_from_slice(&[gray, gray, gray, 255]);
            }
        }
        image
    }

    #[test]
    fn automatic_scroll_matches_slightly_repainted_text_and_a_moving_scrollbar() {
        let mut stitch = Stitcher::new(document_view(0, 0)).unwrap();
        for (top, expected) in [(41, Step::Added), (18, Step::Known), (103, Step::Added)] {
            let mut page = document_view(top, top / 3);
            for pixel in page.pixels_mut().chunks_exact_mut(4) {
                if pixel[0] == 30 {
                    pixel[..3].fill(33);
                }
            }
            assert_eq!(stitch.accept_auto(&page).unwrap(), expected);
            assert_eq!(stitch.viewport(), (top, 280));
        }
        assert_eq!(stitch.image().bounds().bottom, 383);
    }

    #[test]
    fn similar_edges_cannot_hide_a_changed_paragraph_or_a_repeated_page() {
        let mut stitch = Stitcher::new(document_view(0, 0)).unwrap();
        let mut page = document_view(41, 10);
        for pixel in page.pixels_mut().chunks_exact_mut(4) {
            if pixel[0] == 30 {
                pixel[..3].fill(33);
            }
        }
        let stride = page.stride() as usize;
        for y in 30..60 {
            page.pixels_mut()[y * stride + 900..y * stride + 1000].fill(120);
        }
        assert_eq!(stitch.accept_auto(&page).unwrap(), Step::Unmatched);
        assert_eq!(stitch.image().pixels(), document_view(0, 0).pixels());

        let repeated = |shift: usize, ink: u8| {
            let mut image = document_view(0, 0);
            for (y, row) in image.pixels_mut().chunks_exact_mut(stride).enumerate() {
                row.fill(if (y + shift) % 10 < 3 { ink } else { 245 });
            }
            image
        };
        let mut stitch = Stitcher::new(repeated(0, 30)).unwrap();
        assert_eq!(
            stitch.accept_auto(&repeated(4, 33)).unwrap(),
            Step::Unmatched
        );
        assert_eq!(stitch.viewport(), (0, 280));
    }

    #[test]
    fn scrolling_text_stitches_with_a_moving_scrollbar_and_a_small_repaint() {
        let initial = document_view(0, 0);
        let mut next = document_view(89, 23);
        let stride = next.stride() as usize;
        for y in 50..54 {
            next.pixels_mut()[y * stride + 212 * 4..y * stride + 220 * 4].fill(80);
        }
        let mut stitch = Stitcher::new(initial).unwrap();
        assert_eq!(stitch.accept(&next, true).unwrap(), Step::Added);
        assert_eq!(stitch.viewport(), (89, 280));
        assert_eq!(
            &stitch.image().pixels()[280 * stride..],
            &next.pixels()[191 * stride..]
        );
        assert_eq!(
            stitch.accept(&document_view(89, 65), true).unwrap(),
            Step::Known
        );
        assert_eq!(
            stitch.accept(&document_view(41, 15), false).unwrap(),
            Step::Known
        );
        assert_eq!(stitch.image().bounds().bottom, 369);
        assert_eq!(
            stitch.accept(&document_view(1500, 99), true).unwrap(),
            Step::Unmatched
        );
    }

    #[test]
    fn dirty_gutters_do_not_turn_repeated_patterns_into_a_seam() {
        let pattern = |shift: usize, gutter: u8| {
            let mut image = fixture(256, 0, 200);
            for (y, row) in image.pixels_mut().chunks_exact_mut(1024).enumerate() {
                row.fill(((y + shift) % 8) as u8);
                row[1000..].fill(gutter);
            }
            image
        };
        let mut stitch = Stitcher::new(pattern(0, 0)).unwrap();
        assert_eq!(
            stitch.accept(&pattern(3, 1), true).unwrap(),
            Step::Unmatched
        );
        assert_eq!(stitch.image().bounds().bottom, 200);
    }

    #[test]
    fn exact_content_match_survives_competing_blank_overlaps() {
        let view = |top, height| {
            let mut image = fixture(1057, top, height);
            let stride = image.stride() as usize;
            for (y, row) in image.pixels_mut().chunks_exact_mut(stride).enumerate() {
                let document_y = top + y as i32;
                if !(185..231).contains(&document_y) && document_y != 370 {
                    row.fill(250);
                }
            }
            image
        };
        let mut stitch = Stitcher::new(view(0, 362)).unwrap();
        assert_eq!(stitch.accept(&view(60, 362), true).unwrap(), Step::Added);
        assert_eq!(stitch.viewport(), (60, 362));
        assert_eq!(stitch.image().pixels(), view(0, 422).pixels());
    }

    #[test]
    fn reference_rows_locate_a_blank_output_and_stay_out_of_the_image() {
        let document = {
            let mut image = fixture(120, 0, 1_000);
            let stride = image.stride() as usize;
            image.pixels_mut()[230 * stride..730 * stride].fill(240);
            image
        };
        let viewport = PixelRect {
            bottom: 620,
            ..document.bounds()
        };
        let output = PixelRect {
            top: 48,
            bottom: 228,
            ..viewport
        };
        let frame = |offset| {
            document
                .region(PixelRect {
                    top: offset,
                    bottom: offset + 620,
                    ..viewport
                })
                .unwrap()
        };
        let first = frame(0);
        let mut stitch = Stitcher::with_output(first, output).unwrap();
        assert_eq!(stitch.viewport(), (0, 180));
        assert_eq!(stitch.accept(&frame(180), true).unwrap(), Step::Unmatched);
        assert_eq!(stitch.output_bounds(), output);

        for offset in (16..=368).step_by(16) {
            assert_eq!(stitch.accept(&frame(offset), true).unwrap(), Step::Added);
        }
        assert_eq!(stitch.accept(&frame(352), false).unwrap(), Step::Known);
        assert_eq!(stitch.viewport(), (352, 180));
        let expected = document
            .region(PixelRect {
                bottom: 228 + 368,
                ..output
            })
            .unwrap();
        assert_eq!(
            stitch.thumbnail().unwrap().pixels(),
            thumbnail(&expected).unwrap().pixels()
        );
        assert_eq!(stitch.into_image().pixels(), expected.pixels());
    }

    #[test]
    fn exact_sparse_band_aligns_but_blank_and_repeated_bands_do_not() {
        let view = |top, height, repeated| {
            let mut image = fixture(1057, top, height);
            let stride = image.stride() as usize;
            for (y, row) in image.pixels_mut().chunks_exact_mut(stride).enumerate() {
                let document_y = top + y as i32;
                row.fill(250);
                if (92..96).contains(&document_y)
                    || (repeated
                        && ((192..196).contains(&document_y) || (292..296).contains(&document_y)))
                    || (375..382).contains(&document_y)
                {
                    row[100 * 4..680 * 4].fill(60);
                }
            }
            image
        };
        let mut stitch = Stitcher::new(view(0, 362, false)).unwrap();
        assert_eq!(
            stitch.accept(&view(16, 362, false), true).unwrap(),
            Step::Added
        );
        assert_eq!(stitch.image().pixels(), view(0, 378, false).pixels());
        assert_eq!(
            stitch.accept(&view(0, 362, false), false).unwrap(),
            Step::Known
        );
        assert_eq!(stitch.viewport(), (0, 362));

        let mut repeated = Stitcher::new(view(0, 362, true)).unwrap();
        assert_eq!(
            repeated.accept(&view(16, 362, true), true).unwrap(),
            Step::Unmatched
        );
        assert_eq!(repeated.image().pixels(), view(0, 362, true).pixels());

        let mut blank = Stitcher::new(view(400, 362, false)).unwrap();
        assert_eq!(
            blank.accept(&view(416, 362, false), true).unwrap(),
            Step::Known
        );
        assert_eq!(blank.viewport(), (0, 362));
        let mut past_blank = view(416, 362, false);
        past_blank
            .pixels_mut()
            .chunks_exact_mut(1057 * 4)
            .last()
            .unwrap()
            .fill(60);
        assert_eq!(blank.accept(&past_blank, true).unwrap(), Step::Unmatched);
        assert_eq!(
            blank.accept(&view(360, 362, false), false).unwrap(),
            Step::Unmatched
        );
        assert_eq!(blank.image().pixels(), view(400, 362, false).pixels());
    }

    #[test]
    fn stitches_without_duplicates_on_reverse_and_repeated_frames() {
        let mut s = Stitcher::new(fixture(32, 0, 100)).unwrap();
        assert_eq!(s.accept(&fixture(32, 60, 100), true).unwrap(), Step::Added);
        assert_eq!(s.accept(&fixture(32, 60, 100), true).unwrap(), Step::Known);
        assert_eq!(s.accept(&fixture(32, 20, 100), false).unwrap(), Step::Known);
        assert_eq!(s.viewport(), (20, 100));
        assert_eq!(s.accept(&fixture(32, 60, 100), true).unwrap(), Step::Known);
        assert_eq!(s.accept(&fixture(32, 124, 100), true).unwrap(), Step::Added);
        assert_eq!(s.image().pixels(), fixture(32, 0, 224).pixels());
    }

    #[test]
    fn ambiguous_or_disjoint_rows_preserve_the_confirmed_document() {
        let repeated = |offset| {
            let mut image = fixture(32, 0, 100);
            for (row, pixels) in image.pixels_mut().chunks_exact_mut(128).enumerate() {
                pixels.fill(((row + offset) % 8) as u8);
            }
            image
        };
        let mut s = Stitcher::new(repeated(0)).unwrap();
        assert_eq!(s.accept(&repeated(3), true).unwrap(), Step::Unmatched);
        assert_eq!(
            s.accept(&fixture(32, 510, 100), true).unwrap(),
            Step::Unmatched
        );
        assert_eq!(s.image().pixels(), repeated(0).pixels());
    }

    #[test]
    fn enforces_both_limits_and_maps_bottom_view_in_original_pixels() {
        assert_eq!(MAX_HEIGHT.min(MAX_BYTES / (4096 * 4)), 16_384);
        let mut s = Stitcher::new(fixture(2, 0, 16_384)).unwrap();
        assert_eq!(
            s.accept(&fixture(2, 8_192, 16_384), true).unwrap(),
            Step::Added
        );
        assert_eq!(
            s.accept(&fixture(2, 16_384, 16_384), true).unwrap(),
            Step::Added
        );
        assert_eq!(
            s.accept(&fixture(2, 16_385, 16_384), true).unwrap(),
            Step::Limit
        );
        assert_eq!(s.image().bounds().bottom, MAX_HEIGHT as i32);
        let mut v = View::new(
            PixelRect {
                left: -300,
                top: 10,
                right: -100,
                bottom: 410,
            },
            PixelRect {
                left: 0,
                top: 0,
                right: 400,
                bottom: 32_768,
            },
        )
        .unwrap();
        v.offset = v.max_offset();
        assert_eq!(v.band().bottom, 32_768);
        let p = PixelPoint { x: -101, y: 409 };
        assert_eq!(v.to_screen(v.to_document(p)), p);
    }
}

#[cfg(test)]
mod auto_tests;
