//! For matching without a scroll direction hint. Rasterized lettering can change by a few
//! levels in every line, invalidating otherwise well-aligned row hashes.
const TOLERANCE: u8 = 8;
const PROBES: usize = 12;

pub(super) struct Repaint<'a> {
    incoming: &'a [u8],
    stride: usize,
    inset: usize,
    edges: Vec<usize>,
}

impl<'a> Repaint<'a> {
    pub(super) fn new(incoming: &'a [u8], stride: usize) -> Result<Self, String> {
        let width = stride / 4;
        let inset = (width / 16).min(48) * 4;
        let mut edges = Vec::new();
        edges
            .try_reserve_exact(incoming.len() / stride)
            .map_err(|_| "没有足够内存检查重绘边缘")?;
        // At most one high-contrast vertical transition per row. Use the
        // green channel to find probes, then verify every channel below.
        for start in (stride..incoming.len()).step_by(stride) {
            let mut columns =
                (start + inset + 1..start + stride - inset).step_by((width / 64).max(1) * 4);
            if let Some(i) = columns.find(|&i| incoming[i].abs_diff(incoming[i - stride]) >= 64) {
                edges.push(i);
            }
        }
        Ok(Self {
            incoming,
            stride,
            inset,
            edges,
        })
    }

    pub(super) fn plausible(&self, old: &[u8]) -> bool {
        let n = self.edges.partition_point(|&i| i < old.len());
        if n < PROBES || (self.edges[n - 1] - self.edges[0]) / self.stride < 24 {
            return false;
        }
        (0..PROBES).all(|k| {
            let i = self.edges[k * (n - 1) / (PROBES - 1)];
            let start = i / self.stride * self.stride;
            old[i].abs_diff(self.incoming[i]) <= TOLERANCE
                && old[i - self.stride].abs_diff(self.incoming[i - self.stride]) <= TOLERANCE
                && (start + self.inset + 1..start + self.stride - self.inset)
                    .step_by((self.stride / 128).max(1) * 4)
                    .all(|x| old[x].abs_diff(self.incoming[x]) <= TOLERANCE)
        })
    }

    pub(super) fn aligned(&self, old: &[u8]) -> bool {
        // The probes never decide a seam by themselves. Ignore the same
        // scrollbar gutters as the row fingerprints, but check every byte of
        // the remaining overlap. No averaging or resampling of output pixels.
        old.chunks_exact(self.stride)
            .zip(self.incoming.chunks_exact(self.stride))
            .all(|(a, b)| {
                let body = self.inset..self.stride - self.inset;
                a[body.clone()]
                    .iter()
                    .zip(&b[body])
                    .all(|(&x, &y)| x.abs_diff(y) <= TOLERANCE)
            })
    }
}
