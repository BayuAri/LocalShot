//! Stitches the frames of a scrolling capture into one tall image.
//!
//! Each frame is the same screen area after some scrolling. For a new frame we find how
//! far the content moved (`dy`) by comparing row signatures with the previous frame,
//! ignoring rows that didn't move at all (sticky headers and footers). Then the rows that
//! scrolled into view are appended. A sticky footer is kept only once, at the very end;
//! a sticky header only once, at the top.

/// RGBA frame, `w * h * 4` bytes.
#[derive(Clone)]
pub struct Frame {
    pub w: usize,
    pub h: usize,
    pub rgba: Vec<u8>,
}

/// What a new frame did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Step {
    /// The frame is the same as the last one (nothing scrolled).
    Same,
    /// `dy` new rows were added.
    Added(usize),
    /// It changed but doesn't line up with the last frame (scrolled too far, scrolled up,
    /// or nothing to match on). Nothing was added.
    NoMatch,
}

const CELLS: usize = 96;
/// Per-cell tolerance (sum over a cell's RGB average), for caret blinks and dithering.
const CELL_TOLERANCE: u32 = 6;
/// How many differing cells still count as "the same row".
const ROW_TOLERANCE: usize = 3;
const MIN_OVERLAP: usize = 16;

type Sig = Vec<[u8; 3]>;

fn signatures(f: &Frame) -> Vec<Sig> {
    let cells = CELLS.min(f.w).max(1);
    (0..f.h)
        .map(|y| {
            let row = &f.rgba[y * f.w * 4..(y + 1) * f.w * 4];
            (0..cells)
                .map(|c| {
                    let x0 = c * f.w / cells;
                    let x1 = ((c + 1) * f.w / cells).max(x0 + 1);
                    let mut sum = [0u32; 3];
                    for x in x0..x1 {
                        for k in 0..3 {
                            sum[k] += row[x * 4 + k] as u32;
                        }
                    }
                    let n = (x1 - x0) as u32;
                    [(sum[0] / n) as u8, (sum[1] / n) as u8, (sum[2] / n) as u8]
                })
                .collect()
        })
        .collect()
}

fn same_row(a: &Sig, b: &Sig) -> bool {
    let mut off = 0;
    for (p, q) in a.iter().zip(b) {
        let d = (p[0] as i32 - q[0] as i32).unsigned_abs()
            + (p[1] as i32 - q[1] as i32).unsigned_abs()
            + (p[2] as i32 - q[2] as i32).unsigned_abs();
        if d > CELL_TOLERANCE {
            off += 1;
            if off > ROW_TOLERANCE {
                return false;
            }
        }
    }
    true
}

/// A row with some detail in it. Plain rows (backgrounds, blank lines) match anything,
/// so they can't tell us where the content is.
fn informative(s: &Sig) -> bool {
    let first = s[0];
    s.iter().any(|c| {
        (c[0] as i32 - first[0] as i32).abs() + (c[1] as i32 - first[1] as i32).abs() + (c[2] as i32 - first[2] as i32).abs() > 24
    })
}

pub struct Stitcher {
    w: usize,
    h: usize,
    out: Vec<u8>,
    last_sigs: Vec<Sig>,
    max_height: usize,
}

impl Stitcher {
    pub fn new(first: &Frame, max_height: usize) -> Stitcher {
        Stitcher {
            w: first.w,
            h: first.h,
            out: first.rgba.clone(),
            last_sigs: signatures(first),
            max_height,
        }
    }

    pub fn height(&self) -> usize {
        self.out.len() / (self.w * 4)
    }

    pub fn full(&self) -> bool {
        self.height() >= self.max_height
    }

    pub fn push(&mut self, f: &Frame) -> Step {
        if f.w != self.w || f.h != self.h {
            return Step::NoMatch;
        }
        let a = &self.last_sigs;
        let b = signatures(f);
        let h = self.h;

        // Rows that stayed put at the top (sticky header) and bottom (sticky footer).
        let top = (0..h).take_while(|&r| same_row(&a[r], &b[r])).count();
        if top == h {
            return Step::Same;
        }
        let bottom = (0..h).rev().take_while(|&r| same_row(&a[r], &b[r])).count();
        // Don't let a footer swallow most of the frame.
        let bottom = bottom.min(h / 3);
        let top = top.min(h / 3);
        let content = h - top - bottom;
        if content <= MIN_OVERLAP {
            return Step::NoMatch;
        }

        let Some(dy) = Self::find_shift(a, &b, top, h - bottom) else { return Step::NoMatch };

        // Drop the last frame's footer, then add the new rows and the new footer.
        let row = self.w * 4;
        let room = self.max_height.saturating_sub(self.height() - bottom);
        let add = (dy + bottom).min(room);
        self.out.truncate(self.out.len() - bottom * row);
        let from = h - bottom - dy;
        self.out.extend_from_slice(&f.rgba[from * row..(from + add) * row]);
        self.last_sigs = b;
        Step::Added(dy)
    }

    /// The smallest `dy` such that new rows `r` match old rows `r + dy` across the
    /// content band `[lo, hi)`.
    fn find_shift(a: &[Sig], b: &[Sig], lo: usize, hi: usize) -> Option<usize> {
        let mut best: Option<(usize, usize)> = None; // (mismatches, dy)
        for dy in 1..=(hi - lo - MIN_OVERLAP) {
            let rows = lo..hi - dy;
            let useful = rows.clone().filter(|&r| informative(&b[r])).count();
            if useful < 4 {
                continue;
            }
            let budget = useful / 20; // allow 5% (hover effects, a blinking caret)
            let limit = best.map(|(m, _)| m.min(budget)).unwrap_or(budget);
            let mut bad = 0;
            let mut ok = true;
            for r in rows {
                if !same_row(&b[r], &a[r + dy]) {
                    bad += 1;
                    if bad > limit {
                        ok = false;
                        break;
                    }
                }
            }
            if ok && best.map_or(true, |(m, _)| bad < m) {
                best = Some((bad, dy));
                if bad == 0 {
                    break;
                }
            }
        }
        best.map(|(_, dy)| dy)
    }

    pub fn into_image(self) -> (usize, usize, Vec<u8>) {
        let h = self.height();
        (self.w, h, self.out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A tall "page" with varied rows, plus a sticky header and footer.
    fn page(w: usize, h: usize) -> Vec<u8> {
        let mut v = vec![255u8; w * h * 4];
        let mut seed = 7u32;
        for y in 0..h {
            // Text-like lines every few rows, blank rows in between.
            if y % 9 < 5 {
                for x in 0..w {
                    seed = seed.wrapping_mul(1103515245).wrapping_add(12345);
                    if (seed >> 16) % 3 == 0 {
                        let i = (y * w + x) * 4;
                        v[i] = (y % 200) as u8;
                        v[i + 1] = (x % 250) as u8;
                        v[i + 2] = 40;
                    }
                }
            }
        }
        v
    }

    fn view(page: &[u8], w: usize, scroll: usize, h: usize, header: usize, footer: usize) -> Frame {
        let mut rgba = page[scroll * w * 4..(scroll + h) * w * 4].to_vec();
        for y in 0..header {
            for x in 0..w {
                let i = (y * w + x) * 4;
                rgba[i..i + 4].copy_from_slice(&[20, 60, (x % 200) as u8, 255]);
            }
        }
        for y in h - footer..h {
            for x in 0..w {
                let i = (y * w + x) * 4;
                rgba[i..i + 4].copy_from_slice(&[200, (x % 100) as u8, 30, 255]);
            }
        }
        Frame { w, h, rgba }
    }

    #[test]
    fn stitches_plain_scroll() {
        let (w, h, total) = (300, 200, 1000);
        let p = page(w, total);
        let mut s = Stitcher::new(&view(&p, w, 0, h, 0, 0), 100_000);
        let mut scroll = 0;
        for step in [70, 120, 33, 150, 90] {
            scroll += step;
            assert_eq!(s.push(&view(&p, w, scroll, h, 0, 0)), Step::Added(step));
        }
        let (_, oh, out) = s.into_image();
        assert_eq!(oh, scroll + h);
        assert_eq!(&out[..], &p[..(scroll + h) * w * 4]);
    }

    #[test]
    fn keeps_header_and_footer_once() {
        let (w, h, total, hd, ft) = (240, 300, 1500, 40, 30);
        let p = page(w, total);
        let mut s = Stitcher::new(&view(&p, w, 0, h, hd, ft), 100_000);
        let mut scroll = 0;
        for step in [100, 100, 150, 60] {
            scroll += step;
            assert_eq!(s.push(&view(&p, w, scroll, h, hd, ft)), Step::Added(step));
        }
        let (_, oh, out) = s.into_image();
        assert_eq!(oh, h + scroll);
        let last = view(&p, w, scroll, h, hd, ft);
        let row = w * 4;
        // Header at the top, footer at the bottom, page content in between.
        assert_eq!(&out[..hd * row], &view(&p, w, 0, h, hd, ft).rgba[..hd * row]);
        assert_eq!(&out[(oh - ft) * row..], &last.rgba[(h - ft) * row..]);
        assert_eq!(&out[hd * row..(oh - ft) * row], &p[hd * row..(scroll + h - ft) * row]);
    }

    #[test]
    fn same_and_no_match() {
        let (w, h) = (200, 150);
        let p = page(w, 2000);
        let mut s = Stitcher::new(&view(&p, w, 0, h, 0, 0), 100_000);
        assert_eq!(s.push(&view(&p, w, 0, h, 0, 0)), Step::Same);
        // Jumped past the whole frame: can't line up.
        assert_eq!(s.push(&view(&p, w, 500, h, 0, 0)), Step::NoMatch);
        // Scrolling back up isn't appended either.
        assert_eq!(s.push(&view(&p, w, 40, h, 0, 0)), Step::Added(40));
        assert_eq!(s.push(&view(&p, w, 10, h, 0, 0)), Step::NoMatch);
        assert_eq!(s.height(), h + 40);
    }

    #[test]
    fn stops_at_max_height() {
        let (w, h) = (100, 100);
        let p = page(w, 3000);
        let mut s = Stitcher::new(&view(&p, w, 0, h, 0, 0), 250);
        let mut scroll = 0;
        while !s.full() {
            scroll += 60;
            assert!(matches!(s.push(&view(&p, w, scroll, h, 0, 0)), Step::Added(60)));
        }
        assert_eq!(s.height(), 250);
    }
}
