//! qss-detect: find boxes and pictures on a frozen still, for region mode's
//! hover-and-click picking and edge snapping.
//!
//! Plain pixel checks, no AI. Two kinds of area:
//!   box    a rectangle drawn with straight edges (a panel, a card, a pane,
//!          an input field); rounded corners are fine. Found from long
//!          straight runs of colour change: two horizontal ones with two
//!          vertical ones between them.
//!   image  a photo or video: many small colour steps, few hard ones. A box
//!          that is mostly that becomes an image; picture areas without a
//!          box round them get their edges from the nearest straight runs.
//!
//! Usage: qss-detect [--windows] STILL X Y W H [STILL X Y W H ...]
//!   STILL    a binary PPM (P6) of one monitor, as grim -t ppm writes it
//!   X Y W H  that monitor in layout (logical) coordinates; the still may be
//!            bigger (scaled monitor), coordinates are scaled by W / width
//! Prints one area a line, smallest first: "KIND X Y W H" in layout
//! coordinates. Monitors are read in parallel.
//!   --motion   each monitor is STILL EARLIER X Y W H: EARLIER is a still
//!              taken a moment before (a second or so); what moved between
//!              them (a playing video) is a picture
//!   --windows  also print "window X Y W H" for each Hyprland window on
//!              show (hyprctl -j; a shown special workspace hides the one
//!              under it), unless an area found matches it
//!
//! Debug: qss-detect --draw OUT.ppm STILL [EARLIER] draws what it found onto a copy
//! (boxes magenta, images green) and prints timings to stderr.
//!
//! Exit codes: 0 ok (an area list, maybe empty), 1 a still cannot be read,
//! 2 bad arguments.

use std::process::ExitCode;
use std::time::Instant;

const USAGE: &str = "usage: qss-detect [--windows] STILL X Y W H [STILL X Y W H ...]\n       qss-detect [--windows] --motion STILL EARLIER X Y W H [...]\n       qss-detect --draw OUT.ppm STILL [EARLIER]";

/// Colour step (largest channel difference between neighbours) that counts
/// as an edge. Low enough for dark-theme panels one shade apart from their
/// background, which is why runs must also be long.
const EDGE: u8 = 7;
/// Shortest straight run that can be a side of a box
const MIN_RUN: usize = 24;
/// A run may skip this many pixels (a thin line crossing it)
const GAP: usize = 6;
/// Largest corner radius
const RADIUS: usize = 32;
/// Slack when matching runs to each other
const TOL: usize = 3;
/// Smallest box
const MIN_BOX: usize = 28;
/// Tallest pill (a box found by its top and bottom only)
const PILL: usize = 72;
/// Block size for the picture test
const BLOCK: usize = 16;
/// Smallest picture
const MIN_PICTURE: usize = 48;
/// Largest colour step that is still plain background: blurred, grainy
/// backgrounds (a translucent window over the wallpaper) step by 1-3
const GRAIN: u8 = 4;
/// Share of middling colour steps that makes a block picture-like (text
/// blocks have under 15 %, photos 30 % and more)
const MID_SHARE: f64 = 0.25;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    Box,
    Image,
}

impl Kind {
    fn name(self) -> &'static str {
        match self {
            Kind::Box => "box",
            Kind::Image => "image",
        }
    }
}

/// x0, y0 inclusive; x1, y1 exclusive (pixel coordinates in the still)
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Rect {
    x0: usize,
    y0: usize,
    x1: usize,
    y1: usize,
}

impl Rect {
    fn w(&self) -> usize {
        self.x1 - self.x0
    }
    fn h(&self) -> usize {
        self.y1 - self.y0
    }
    fn area(&self) -> usize {
        self.w() * self.h()
    }
    /// o lies inside self (d px of slack)
    fn holds(&self, o: &Rect, d: usize) -> bool {
        o.x0 + d >= self.x0 && o.y0 + d >= self.y0 && o.x1 <= self.x1 + d && o.y1 <= self.y1 + d
    }
    /// The part of self inside o (empty if they don't meet)
    fn cut(&self, o: &Rect) -> Rect {
        let (x0, y0) = (self.x0.max(o.x0), self.y0.max(o.y0));
        Rect { x0, y0, x1: self.x1.min(o.x1).max(x0), y1: self.y1.min(o.y1).max(y0) }
    }
    fn overlaps(&self, o: &Rect) -> bool {
        self.x0 < o.x1 && o.x0 < self.x1 && self.y0 < o.y1 && o.y0 < self.y1
    }
    fn near(&self, o: &Rect, d: usize) -> bool {
        self.x0.abs_diff(o.x0) <= d
            && self.y0.abs_diff(o.y0) <= d
            && self.x1.abs_diff(o.x1) <= d
            && self.y1.abs_diff(o.y1) <= d
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Area {
    kind: Kind,
    r: Rect,
}

struct Image {
    w: usize,
    h: usize,
    /// RGB, row by row
    px: Vec<u8>,
}

impl Image {
    fn at(&self, x: usize, y: usize) -> [u8; 3] {
        let i = (y * self.w + x) * 3;
        [self.px[i], self.px[i + 1], self.px[i + 2]]
    }
}

fn step(a: [u8; 3], b: [u8; 3]) -> u8 {
    a[0].abs_diff(b[0]).max(a[1].abs_diff(b[1])).max(a[2].abs_diff(b[2]))
}

fn parse_ppm(data: &[u8]) -> Result<Image, String> {
    // Header: P6, width, height, maxval, separated by whitespace (comments
    // allowed), then one whitespace byte and the pixels
    let mut pos = 0;
    let mut fields = Vec::new();
    while fields.len() < 4 {
        while pos < data.len() && (data[pos].is_ascii_whitespace() || data[pos] == b'#') {
            if data[pos] == b'#' {
                while pos < data.len() && data[pos] != b'\n' {
                    pos += 1;
                }
            } else {
                pos += 1;
            }
        }
        let start = pos;
        while pos < data.len() && !data[pos].is_ascii_whitespace() {
            pos += 1;
        }
        if start == pos {
            return Err("short PPM header".into());
        }
        fields.push(std::str::from_utf8(&data[start..pos]).map_err(|_| "bad PPM header")?);
    }
    pos += 1;
    if fields[0] != "P6" {
        return Err("not a binary PPM (P6)".into());
    }
    let num = |s: &str| s.parse::<usize>().map_err(|_| format!("bad PPM header field {s:?}"));
    let (w, h, max) = (num(fields[1])?, num(fields[2])?, num(fields[3])?);
    if max != 255 {
        return Err("only 8-bit PPM is supported".into());
    }
    let n = w.checked_mul(h).and_then(|n| n.checked_mul(3)).ok_or("PPM too big")?;
    if w == 0 || h == 0 || data.len() < pos + n {
        return Err("PPM is cut short".into());
    }
    Ok(Image { w, h, px: data[pos..pos + n].to_vec() })
}

/// A straight run of edge pixels: along `line` (a row for horizontal runs,
/// a column for vertical ones), covering a..b (b exclusive)
#[derive(Debug, Clone, Copy)]
struct Run {
    line: usize,
    /// Last line of a merged segment (a border 2 px thick ends here)
    end: usize,
    a: usize,
    b: usize,
}

/// Runs in each line of an edge mask (`lines` lines of `len` pixels)
fn runs(mask: &[bool], lines: usize, len: usize, along_rows: bool, w: usize) -> Vec<Run> {
    let mut out = Vec::new();
    // Long enough and solid: 85 % edge at least (a picture's border has
    // gaps where its colour meets the background's; a line of letters
    // joined over the gaps between them is far less solid)
    let mut keep = |l: usize, s: usize, last: usize, on: usize| {
        let n = last + 1 - s;
        if n >= MIN_RUN && on * 100 >= n * 85 {
            out.push(Run { line: l, end: l, a: s, b: last + 1 });
        }
    };
    for l in 0..lines {
        let at = |i: usize| if along_rows { mask[l * w + i] } else { mask[i * w + l] };
        let mut start = None;
        let (mut last, mut on) = (0, 0);
        for i in 0..len {
            if at(i) {
                if start.is_none() {
                    start = Some(i);
                    on = 0;
                }
                last = i;
                on += 1;
            } else if let Some(s) = start
                && i - last > GAP
            {
                keep(l, s, last, on);
                start = None;
            }
        }
        if let Some(s) = start {
            keep(l, s, last, on);
        }
    }
    out
}

/// Runs in neighbouring lines (a 1 px line has an edge on both sides, a
/// soft edge spans a few rows) become one segment: line = the first one,
/// span = their union
fn merge(mut rs: Vec<Run>) -> Vec<Run> {
    rs.sort_by_key(|r| (r.a / 8, r.line, r.a));
    let mut out: Vec<Run> = Vec::new();
    for r in rs {
        if let Some(m) = out.iter_mut().rev().take(64).find(|m| {
            r.line >= m.line && r.line <= m.end + 2 && r.a.abs_diff(m.a) <= TOL && r.b.abs_diff(m.b) <= TOL
        }) {
            m.a = m.a.min(r.a);
            m.b = m.b.max(r.b);
            m.end = m.end.max(r.line);
            continue;
        }
        out.push(r);
    }
    out
}

/// Pieces of one line, on the same or the next row, overlapping or a GAP
/// apart (an edge that steps a row where the colour beside it changes)
/// become one: the longest piece's line
fn join(mut rs: Vec<Run>) -> Vec<Run> {
    rs.sort_by_key(|r| (r.line, r.a));
    let mut out: Vec<Run> = Vec::new();
    for r in rs {
        if let Some(m) = out.iter_mut().rev().take(64).find(|m| {
            r.line <= m.end + 1 && m.line <= r.end + 1 && r.a <= m.b + GAP && m.a <= r.b + GAP && (r.a < m.a || r.b > m.b)
        }) {
            if r.b - r.a > m.b - m.a {
                m.line = r.line;
            }
            m.a = m.a.min(r.a);
            m.b = m.b.max(r.b);
            m.end = m.end.max(r.end);
            continue;
        }
        out.push(r);
    }
    out
}

/// Rows (and columns) of pictures of one size at a regular pitch (covers,
/// thumbnails): a slot in the gaps or one pitch past either end that holds
/// something is a picture of the row's size too, even when its own edges
/// or texture are weak (a dark photo on a dark page, a flat drawing on
/// white with a dark shirt along its bottom). A slot counts when edges run
/// along 60 % of its outline, or what was found inside covers half of it;
/// smaller pictures in it are replaced, and a slot crossing any other
/// picture is left alone.
fn fill_rows(kept: &mut Vec<Rect>, pieces: &[Rect], (eh, ev): (&[bool], &[bool]), busy: &Sum, w: usize, h: usize, cols: bool) {
    // swap axes for columns: the row code then runs as is
    let t = |r: &Rect| if cols { Rect { x0: r.y0, y0: r.x0, x1: r.y1, y1: r.x1 } } else { *r };
    let (tw, th) = if cols { (h, w) } else { (w, h) };
    // an edge across the outline at (along, across) in the swapped frame
    let across = |a: usize, c: usize| if cols { ev[a * w + c] } else { eh[c * w + a] };
    let along = |a: usize, c: usize| if cols { eh[a * w + c] } else { ev[c * w + a] };
    let same = |a: &Rect, b: &Rect| a.w().abs_diff(b.w()) <= 4 && a.h().abs_diff(b.h()) <= 4;
    let mut done: Vec<Rect> = Vec::new();
    loop {
        let tk: Vec<Rect> = kept.iter().map(t).collect();
        let mut changed = false;
        for k in &tk {
            if done.iter().any(|d| d.near(k, 4)) {
                continue;
            }
            let mut row: Vec<Rect> = tk.iter().copied().filter(|o| o.y0.abs_diff(k.y0) <= 4 && same(o, k)).collect();
            done.extend(row.iter().copied());
            if row.len() < 3 {
                continue;
            }
            row.sort_by_key(|r| r.x0);
            let pitch = row.windows(2).map(|p| p[1].x0 - p[0].x0).min().unwrap_or(0);
            let (mut ws, mut hs, mut ys): (Vec<usize>, Vec<usize>, Vec<usize>) =
                (row.iter().map(Rect::w).collect(), row.iter().map(Rect::h).collect(), row.iter().map(|r| r.y0).collect());
            ws.sort_unstable();
            hs.sort_unstable();
            ys.sort_unstable();
            let (mw, mh, y0) = (ws[ws.len() / 2], hs[hs.len() / 2], ys[ys.len() / 2]);
            let regular = row.windows(2).all(|p| {
                let d = p[1].x0 - p[0].x0;
                pitch > 0 && (d % pitch <= 4 || pitch - d % pitch <= 4)
            });
            if pitch < mw || !regular {
                continue;
            }
            // the pitch over the whole row (the smallest gap can be a pixel
            // short, which adds up along a row)
            let x_first = row[0].x0;
            let n_last = (row[row.len() - 1].x0 - x_first + pitch / 2) / pitch;
            let fp = if n_last > 0 { (row[row.len() - 1].x0 - x_first) as f64 / n_last as f64 } else { pitch as f64 };
            for n in -1..=(n_last as isize + 1) {
                let x0 = (x_first as f64 + n as f64 * fp).round() as isize;
                if x0 < 0 || x0 as usize + mw > tw || y0 + mh > th {
                    continue;
                }
                let r = Rect { x0: x0 as usize, y0, x1: x0 as usize + mw, y1: y0 + mh };
                if row.iter().any(|m| m.x0.abs_diff(r.x0) <= 4) {
                    continue;
                }
                // what was taken there: pieces of it, or the slot with the
                // gaps round it (at most 32 px more each side)
                let wraps = |o: &Rect| o.holds(&r, 0) && r.x0 - o.x0 <= 32 && r.y0 - o.y0 <= 32 && o.x1 - r.x1 <= 32 && o.y1 - r.y1 <= 32;
                let inside: Vec<Rect> = tk.iter().copied().filter(|o| o.overlaps(&r) && (r.holds(o, 4) || wraps(o))).collect();
                if tk.iter().any(|o| o.overlaps(&r) && !r.holds(o, 4) && !wraps(o)) {
                    continue;
                }
                // edges along the outline (the middle 80 % of each side,
                // within 2 px of it: corners may be rounded)
                let (mut on, mut n_px) = (0, 0);
                for a in r.x0 + mw / 10..r.x1 - mw / 10 {
                    for c in [r.y0, r.y1] {
                        n_px += 1;
                        on += (c.saturating_sub(2)..(c + 2).min(th)).any(|c| across(a, c)) as usize;
                    }
                }
                for c in r.y0 + mh / 10..r.y1 - mh / 10 {
                    for a in [r.x0, r.x1] {
                        n_px += 1;
                        on += (a.saturating_sub(2)..(a + 2).min(tw)).any(|a| along(a, c)) as usize;
                    }
                }
                let cover = |v: &mut dyn Iterator<Item = Rect>| v.filter(|o| r.holds(o, 4)).map(|o| o.cut(&r).area()).sum::<usize>();
                let held = if inside.iter().any(wraps) { r.area() } else { cover(&mut pieces.iter().map(t)).max(cover(&mut inside.iter().copied())) };
                let real = t(&r);
                let drawn = busy.count(real) * 100 >= real.area() * 3;
                // (a full outline is enough: a smooth blurred picture has
                // hardly any steps inside)
                // a hole in a grid: row neighbours both sides, and pictures
                // of its size straight above and below it
                let inner = n > 0 && n < n_last as isize;
                let stacked = |up: bool| {
                    tk.iter().any(|o| same(o, &r) && o.x0.abs_diff(r.x0) <= 4 && if up { o.y1 <= r.y0 && r.y0 - o.y1 <= mh } else { o.y0 >= r.y1 && o.y0 - r.y1 <= mh })
                };
                let hole = inner && stacked(true) && stacked(false);
                if (drawn && (on * 10 >= n_px * 6 || held * 2 >= r.area() || hole)) || on * 10 >= n_px * 9 {
                    kept.retain(|k| !inside.contains(&t(k)));
                    kept.push(real);
                    done.push(r);
                    changed = true;
                }
            }
            if changed {
                break;
            }
        }
        if !changed {
            break;
        }
        done.clear();
    }
}

/// Boxes: a top and a bottom horizontal segment, and vertical segments
/// between them. Panes sharing a border (a grid) give one box per cell:
/// neighbouring sides pair up. At each corner either the two edges meet
/// or cross (a square corner, a T in a grid: whichever runs on past the
/// corner, the other must reach it) or both stop short by up to RADIUS (a
/// rounded corner).
fn boxes(hs: &[Run], vs: &[Run]) -> Vec<Rect> {
    let mut out = Vec::new();
    let mut hs: Vec<Run> = hs.to_vec();
    hs.sort_by_key(|r| r.line);
    let mut cols: Vec<Run> = Vec::new();
    // h: top or bottom at row y; v: side at column x
    // `inset`: how far a line that covers most of the box may stop short
    // of one that runs on (a divider drawn a few px in from the border)
    let corner = |h: &Run, v: &Run, left: bool, top: bool, inset: (usize, usize)| {
        let (y, x) = (h.line, v.line);
        // How far each edge runs on past the corner (0 if it stops short)
        // and how far it stops short of it
        let (h_past, h_short) = if left { (x.saturating_sub(h.a), h.a.saturating_sub(x)) } else { (h.b.saturating_sub(x + 1), (x + 1).saturating_sub(h.b)) };
        let (v_past, v_short) = if top { (y.saturating_sub(v.a), v.a.saturating_sub(y)) } else { (v.b.saturating_sub(y + 1), (y + 1).saturating_sub(v.b)) };
        if h_past > TOL || v_past > TOL {
            // A line runs on: the other one must reach it
            (h_past <= TOL || v_short <= inset.1) && (v_past <= TOL || h_short <= inset.0)
        } else {
            // A round corner cuts both edges back by about its radius
            h_short <= RADIUS + TOL && v_short <= RADIUS + TOL && h_short.abs_diff(v_short) <= TOL + 1 + h_short.max(v_short) / 3
        }
    };
    for (i, t) in hs.iter().enumerate() {
        for bm in &hs[i + 1..] {
            if bm.line < t.line + MIN_BOX {
                continue;
            }
            let (oa, ob) = (t.a.max(bm.a), t.b.min(bm.b));
            if ob < oa + MIN_RUN {
                continue;
            }
            // Sides: vertical segments covering the middle of the height,
            // standing within RADIUS outside the common span
            let (ya, yb) = (t.line + RADIUS + TOL, bm.line.saturating_sub(RADIUS + TOL));
            // (strictly; a side fading out at one end only needs the middle
            // third, see below)
            let (sa, sb) = (ya.min(t.line + (bm.line - t.line) / 3), yb.max(bm.line - (bm.line - t.line) / 3));
            let strict = |v: &Run| v.a <= sa && v.b >= sb;
            let (ya, yb) = (ya.max(t.line + (bm.line - t.line) / 3), yb.min(bm.line - (bm.line - t.line) / 3));
            cols.clear();
            // vs is sorted by column
            let lo = vs.partition_point(|v| v.line + RADIUS + TOL < oa);
            let hi = vs.partition_point(|v| v.line <= ob + RADIUS + TOL);
            cols.extend(vs[lo..hi].iter().filter(|v| v.a <= ya && v.b >= yb));
            if cols.len() < 2 {
                continue;
            }
            cols.sort_unstable_by_key(|v| v.line);
            // Neighbouring columns are one side (both edges of a 1 px line)
            let mut sides: Vec<Run> = Vec::new();
            for v in cols.iter() {
                match sides.last_mut() {
                    Some(s) if v.line <= s.end + 2 => {
                        s.a = s.a.min(v.a);
                        s.b = s.b.max(v.b);
                        s.end = s.end.max(v.end);
                    }
                    _ => sides.push(*v),
                }
            }
            // Each cell, and the whole: the sides nearest to where the top
            // and bottom end (a grid's border, a picture with lines in it)
            // (a round corner puts the real side up to RADIUS outside)
            let near_l = |v: &Run| v.line <= oa + TOL;
            let near_r = |v: &Run| v.end + 1 + TOL >= ob;
            let mut pairs: Vec<(Run, Run)> = sides.windows(2).map(|p| (p[0], p[1])).collect();
            for (i, l) in sides.iter().enumerate().filter(|(_, v)| near_l(v)) {
                for r in sides.iter().skip(i + 2).filter(|v| near_r(v)) {
                    pairs.push((*l, *r));
                }
            }
            for (l, r) in pairs {
                if r.line < l.line + MIN_BOX {
                    continue;
                }
                // Lines covering 85 % of the box may be inset by RADIUS
                let (bw, bh) = (r.line - l.line, bm.line - t.line);
                let long_h = |h: &Run| (h.b.min(r.line) - h.a.max(l.line).min(r.line)) * 100 >= bw * 85;
                let long_v = |v: &Run| (v.b.min(bm.line) - v.a.max(t.line).min(bm.line)) * 100 >= bh * 85;
                let ins = |h: &Run, v: &Run| (if long_h(h) { RADIUS } else { TOL + 1 }, if long_v(v) { RADIUS } else { TOL + 1 });
                let ok = [
                    corner(t, &l, true, true, ins(t, &l)),
                    corner(t, &r, false, true, ins(t, &r)),
                    corner(bm, &l, true, false, ins(bm, &l)),
                    corner(bm, &r, false, false, ins(bm, &r)),
                ];
                // One corner may fade into the background (a dark picture
                // on a dark page) when the top and bottom match end for end
                // and the side there still covers 70 % of the height
                let same_span = t.a.abs_diff(bm.a) <= TOL && t.b.abs_diff(bm.b) <= TOL;
                let tall = |v: &Run| (v.b.min(bm.line + 1) - v.a.max(t.line).min(bm.line + 1)) * 10 >= bh * 7;
                let fails: Vec<usize> = (0..4).filter(|&k| !ok[k]).collect();
                // (the side is what is missing there: the top or bottom
                // reaches it, round corner and all)
                let fades = |k: usize| {
                    let (h, v) = [(t, &l), (t, &r), (bm, &l), (bm, &r)][k];
                    let h_short = if k.is_multiple_of(2) { h.a.saturating_sub(v.line) } else { (v.line + 1).saturating_sub(h.b) };
                    let v_short = if k < 2 { v.a.saturating_sub(h.line) } else { (h.line + 1).saturating_sub(v.b) };
                    h_short <= RADIUS / 2 && v_short > RADIUS + TOL
                };
                let weak_ok = fails.len() == 1
                    && same_span
                    && fades(fails[0])
                    && if fails[0].is_multiple_of(2) { tall(&l) && strict(&r) } else { tall(&r) && strict(&l) };
                if (fails.is_empty() && strict(&l) && strict(&r)) || weak_ok {
                    out.push(Rect { x0: l.line + 1, y0: t.line + 1, x1: r.end + 1, y1: bm.end + 1 });
                }
            }
        }
    }
    out
}

/// Pills and short rounded boxes: the sides are all curve, so a top and a
/// bottom alone, ending at the same places (lines as found, before
/// joining: a pill's edge often runs on into something else's)
fn pills(hs: &[Run]) -> Vec<Rect> {
    let mut hs: Vec<Run> = hs.to_vec();
    hs.sort_by_key(|r| r.line);
    let mut out = Vec::new();
    for (i, t) in hs.iter().enumerate() {
        for bm in hs[i + 1..].iter().take_while(|b| b.line <= t.line + PILL) {
            if bm.line >= t.line + MIN_BOX && t.a.abs_diff(bm.a) <= TOL && t.b.abs_diff(bm.b) <= TOL {
                out.push(Rect { x0: t.a.min(bm.a), y0: t.line + 1, x1: t.b.max(bm.b), y1: bm.end + 1 });
            }
        }
    }
    out
}

/// A pill's straight top and bottom stop where its round ends start: find
/// the ends along the middle row, up to half its height further out
fn pill_ends(ev: &[bool], w: usize, r: Rect) -> Rect {
    let y = (r.y0 + r.y1) / 2;
    let reach = r.h() / 2 + 2;
    let left = (r.x0.saturating_sub(reach)..r.x0).find(|&x| ev[y * w + x]).map(|x| x + 1);
    let right = (r.x1..(r.x1 + reach).min(w - 1)).rev().find(|&x| ev[y * w + x]).map(|x| x + 1);
    Rect { x0: left.unwrap_or(r.x0), x1: right.unwrap_or(r.x1), ..r }
}

/// Picture blocks: BLOCK x BLOCK blocks with many middling colour steps
/// (photo texture; text and icons are plain background and hard steps)
/// and a wide brightness spread (a blurred background changes everywhere,
/// but only a little)
///
/// Also smooth blocks: a brightness spread with next to no hard edges and
/// small steps from pixel to pixel (a dark or blurred picture, a sky; text
/// has hard edges, grain steps as much as it spreads, a flat panel has no
/// spread). Only used to tell whether a found box is a picture.
fn picture_blocks(img: &Image, texture: &[bool]) -> (Vec<bool>, Vec<bool>, usize, usize) {
    let (bw, bh) = (img.w / BLOCK, img.h / BLOCK);
    let mut out = vec![false; bw * bh];
    let mut smooth = vec![false; bw * bh];
    for by in 0..bh {
        for bx in 0..bw {
            let mut n = 0usize;
            let (mut sum, mut sq, mut steps, mut hard) = (0f64, 0f64, 0f64, 0usize);
            let lum = |p: [u8; 3]| (p[0] as f64 * 0.299) + (p[1] as f64 * 0.587) + (p[2] as f64 * 0.114);
            for y in by * BLOCK..(by + 1) * BLOCK {
                for x in bx * BLOCK..(bx + 1) * BLOCK {
                    let p = img.at(x, y);
                    let l = lum(p);
                    sum += l;
                    sq += l * l;
                    n += texture[y * img.w + x] as usize;
                    if x + 1 < img.w {
                        let q = img.at(x + 1, y);
                        steps += (l - lum(q)).abs();
                        hard += (step(p, q) >= EDGE) as usize;
                    }
                    if y + 1 < img.h {
                        hard += (step(p, img.at(x, y + 1)) >= EDGE) as usize;
                    }
                }
            }
            let cnt = (BLOCK * BLOCK) as f64;
            let sd = (sq / cnt - (sum / cnt).powi(2)).max(0.0).sqrt();
            out[by * bw + bx] = n as f64 / cnt > MID_SHARE && sd > 8.0;
            smooth[by * bw + bx] = sd > 2.0 && hard <= 5 && steps / cnt < sd / 3.0;
        }
    }
    (out, smooth, bw, bh)
}

/// Bounding boxes (in blocks) of the connected picture block groups, after
/// filling single-block holes
fn picture_groups(mask: &[bool], bw: usize, bh: usize) -> Vec<Rect> {
    let mut m = mask.to_vec();
    // Close: a block with picture blocks on both sides (or above and below)
    // is picture too (a flat patch in a photo)
    for _ in 0..2 {
        let prev = m.clone();
        for y in 0..bh {
            for x in 0..bw {
                let i = y * bw + x;
                if prev[i] {
                    continue;
                }
                let lr = x > 0 && x + 1 < bw && prev[i - 1] && prev[i + 1];
                let ud = y > 0 && y + 1 < bh && prev[i - bw] && prev[i + bw];
                m[i] = lr || ud;
            }
        }
    }
    let mut seen = vec![false; bw * bh];
    let mut out = Vec::new();
    let mut stack = Vec::new();
    for s in 0..bw * bh {
        if !m[s] || seen[s] {
            continue;
        }
        let (mut x0, mut y0, mut x1, mut y1, mut n) = (usize::MAX, usize::MAX, 0, 0, 0);
        stack.push(s);
        seen[s] = true;
        while let Some(i) = stack.pop() {
            let (x, y) = (i % bw, i / bw);
            n += 1;
            x0 = x0.min(x);
            y0 = y0.min(y);
            x1 = x1.max(x + 1);
            y1 = y1.max(y + 1);
            let mut push = |j: usize| {
                if m[j] && !seen[j] {
                    seen[j] = true;
                    stack.push(j);
                }
            };
            if x > 0 {
                push(i - 1);
            }
            if x + 1 < bw {
                push(i + 1);
            }
            if y > 0 {
                push(i - bw);
            }
            if y + 1 < bh {
                push(i + bw);
            }
        }
        // Two blocks wide and tall at least, and mostly filled
        if x1 - x0 >= 2 && y1 - y0 >= 2 && n * 2 >= (x1 - x0) * (y1 - y0) {
            out.push(Rect { x0, y0, x1, y1 });
        }
    }
    out
}

/// Share of the picture blocks inside r (in pixels)
fn picture_share(mask: &[bool], bw: usize, bh: usize, r: &Rect) -> f64 {
    let (bx0, by0) = (r.x0.div_ceil(BLOCK), r.y0.div_ceil(BLOCK));
    let (bx1, by1) = ((r.x1 / BLOCK).min(bw), (r.y1 / BLOCK).min(bh));
    if bx1 <= bx0 || by1 <= by0 {
        return 0.0;
    }
    let mut n = 0;
    for y in by0..by1 {
        for x in bx0..bx1 {
            n += mask[y * bw + x] as usize;
        }
    }
    n as f64 / ((bx1 - bx0) * (by1 - by0)) as f64
}

/// Summed-area table of a mask: how many are set in any rectangle, at once
struct Sum {
    w: usize,
    v: Vec<u32>,
}

impl Sum {
    fn new(mask: &[bool], w: usize, h: usize) -> Sum {
        let mut v = vec![0u32; (w + 1) * (h + 1)];
        for y in 0..h {
            let mut row = 0;
            for x in 0..w {
                row += mask[y * w + x] as u32;
                v[(y + 1) * (w + 1) + x + 1] = v[y * (w + 1) + x + 1] + row;
            }
        }
        Sum { w, v }
    }

    fn count(&self, r: Rect) -> usize {
        let at = |x: usize, y: usize| self.v[y * (self.w + 1) + x] as usize;
        at(r.x1, r.y1) + at(r.x0, r.y0) - at(r.x0, r.y1) - at(r.x1, r.y0)
    }
}

/// Trim r to what is drawn in it, then cut it at the widest plain gap
/// (rows or columns with next to nothing drawn) that runs right across,
/// and do the same with each side; pieces without a gap are the result
fn xy_cut(busy: &Sum, r: Rect, out: &mut Vec<Rect>, depth: usize) {
    let col = |x: usize, r: &Rect| busy.count(Rect { x0: x, x1: x + 1, ..*r });
    let row = |y: usize, r: &Rect| busy.count(Rect { y0: y, y1: y + 1, ..*r });
    // A line is plain if at most 2 % of it is drawn (a stray pixel)
    let plain_c = |x: usize, r: &Rect| col(x, r) * 50 <= r.h();
    let plain_r = |y: usize, r: &Rect| row(y, r) * 50 <= r.w();
    let mut r = r;
    while r.x0 < r.x1 && plain_c(r.x0, &r) {
        r.x0 += 1;
    }
    while r.x1 > r.x0 && plain_c(r.x1 - 1, &r) {
        r.x1 -= 1;
    }
    while r.y0 < r.y1 && plain_r(r.y0, &r) {
        r.y0 += 1;
    }
    while r.y1 > r.y0 && plain_r(r.y1 - 1, &r) {
        r.y1 -= 1;
    }
    if r.w() < MIN_PICTURE || r.h() < MIN_PICTURE {
        return;
    }
    // Widest gap inside, at least GAP_MIN lines
    const GAP_MIN: usize = 2;
    let widest = |lo: usize, hi: usize, plain: &dyn Fn(usize) -> bool| {
        let (mut best, mut start) = ((0, 0), None);
        for i in lo..hi {
            if plain(i) {
                let s = *start.get_or_insert(i);
                if i + 1 - s > best.1 - best.0 {
                    best = (s, i + 1);
                }
            } else {
                start = None;
            }
        }
        best
    };
    let gx = widest(r.x0, r.x1, &|x| plain_c(x, &r));
    let gy = widest(r.y0, r.y1, &|y| plain_r(y, &r));
    let (wx, wy) = (gx.1 - gx.0, gy.1 - gy.0);
    if depth < 32 && wx.max(wy) >= GAP_MIN {
        if wx >= wy {
            xy_cut(busy, Rect { x1: gx.0, ..r }, out, depth + 1);
            xy_cut(busy, Rect { x0: gx.1, ..r }, out, depth + 1);
        } else {
            xy_cut(busy, Rect { y1: gy.0, ..r }, out, depth + 1);
            xy_cut(busy, Rect { y0: gy.1, ..r }, out, depth + 1);
        }
        return;
    }
    // No gap runs right across (something sits in the way, e.g. a
    // neighbour's corner): split into blobs of drawn pixels instead
    let blobs = blobs(busy, r);
    if depth < 32 && !(blobs.len() == 1 && blobs[0] == r) {
        for b in blobs {
            xy_cut(busy, b, out, depth + 1);
        }
        return;
    }
    out.push(r);
}

/// Groups of drawn pixels in r that touch (within a 4 px cell): bounding
/// boxes of the groups at least MIN_PICTURE / 2 each way
fn blobs(busy: &Sum, r: Rect) -> Vec<Rect> {
    const C: usize = 4;
    let (cw, ch) = (r.w().div_ceil(C), r.h().div_ceil(C));
    let mut on = vec![false; cw * ch];
    for cy in 0..ch {
        for cx in 0..cw {
            let (x0, y0) = (r.x0 + cx * C, r.y0 + cy * C);
            on[cy * cw + cx] = busy.count(Rect { x0, y0, x1: (x0 + C).min(r.x1), y1: (y0 + C).min(r.y1) }) >= 2;
        }
    }
    let mut seen = vec![false; cw * ch];
    let mut out = Vec::new();
    let mut stack = Vec::new();
    for s in 0..cw * ch {
        if !on[s] || seen[s] {
            continue;
        }
        let (mut x0, mut y0, mut x1, mut y1) = (usize::MAX, usize::MAX, 0, 0);
        seen[s] = true;
        stack.push(s);
        while let Some(i) = stack.pop() {
            let (x, y) = (i % cw, i / cw);
            x0 = x0.min(x);
            y0 = y0.min(y);
            x1 = x1.max(x + 1);
            y1 = y1.max(y + 1);
            for ny in y.saturating_sub(1)..(y + 2).min(ch) {
                for nx in x.saturating_sub(1)..(x + 2).min(cw) {
                    let j = ny * cw + nx;
                    if on[j] && !seen[j] {
                        seen[j] = true;
                        stack.push(j);
                    }
                }
            }
        }
        let b = Rect { x0: r.x0 + x0 * C, y0: r.y0 + y0 * C, x1: (r.x0 + x1 * C).min(r.x1), y1: (r.y0 + y1 * C).min(r.y1) };
        if b.w() >= MIN_PICTURE / 2 && b.h() >= MIN_PICTURE / 2 {
            out.push(b);
        }
    }
    out
}

struct Timings {
    edges: u128,
    boxes: u128,
    pictures: u128,
    counts: (usize, usize),
}

#[cfg(test)]
fn detect(img: &Image) -> (Vec<Area>, Timings) {
    detect_with(img, None)
}

/// Blocks that moved between an earlier still and this one (a video, an
/// animation): many pixels changed, by varied amounts (a hover ending
/// tints a flat area by one amount; the cursor is a block or two)
fn moving_blocks(img: &Image, earlier: &Image) -> Vec<bool> {
    let (bw, bh) = (img.w / BLOCK, img.h / BLOCK);
    let mut out = vec![false; bw * bh];
    let lum = |p: [u8; 3]| p[0] as f64 * 0.299 + p[1] as f64 * 0.587 + p[2] as f64 * 0.114;
    for by in 0..bh {
        for bx in 0..bw {
            let (mut n, mut sum, mut sq) = (0usize, 0f64, 0f64);
            for y in by * BLOCK..(by + 1) * BLOCK {
                for x in bx * BLOCK..(bx + 1) * BLOCK {
                    let (a, b) = (img.at(x, y), earlier.at(x, y));
                    n += (step(a, b) > GRAIN) as usize;
                    let d = lum(a) - lum(b);
                    sum += d;
                    sq += d * d;
                }
            }
            let cnt = (BLOCK * BLOCK) as f64;
            let sd = (sq / cnt - (sum / cnt).powi(2)).max(0.0).sqrt();
            out[by * bw + bx] = n * 10 >= BLOCK * BLOCK && sd > 6.0;
        }
    }
    out
}

/// `earlier`: a still of the same monitor taken a moment before (about a
/// second); what moved between them is a picture (a playing video)
fn detect_with(img: &Image, earlier: Option<&Image>) -> (Vec<Area>, Timings) {
    let t0 = Instant::now();
    let (w, h) = (img.w, img.h);
    // eh[y * w + x]: colour change between rows y and y + 1;
    // ev[y * w + x]: between columns x and x + 1; busy: a change above
    // background grain (finds plain gaps); texture: a middling change, 3 to
    // 40 (photos are full of them; text is plain background and hard
    // steps, with few in between)
    let mut eh = vec![false; w * h];
    let mut ev = vec![false; w * h];
    let mut busy = vec![false; w * h];
    let mut texture = vec![false; w * h];
    for y in 0..h {
        for x in 0..w {
            let p = img.at(x, y);
            let d = if y + 1 < h { step(p, img.at(x, y + 1)) } else { 0 };
            let r = if x + 1 < w { step(p, img.at(x + 1, y)) } else { 0 };
            let i = y * w + x;
            eh[i] = d >= EDGE;
            ev[i] = r >= EDGE;
            busy[i] = d.max(r) > GRAIN;
            let m = d.max(r);
            texture[i] = (GRAIN + 1..=40).contains(&m);
        }
    }
    let busy_sum = Sum::new(&busy, w, h);
    let t1 = Instant::now();

    // Pictures: groups of picture-like blocks, a block wider each way (a
    // picture rarely lines up with them), cut apart at plain gaps and
    // trimmed to what is drawn: covers in a row become one picture each
    let (pmask, smask, bw, bh) = picture_blocks(img, &texture);
    // Textured or smooth: for found boxes only
    let anymask: Vec<bool> = pmask.iter().zip(&smask).map(|(a, b)| *a || *b).collect();
    let mut images: Vec<Rect> = Vec::new();
    for g in picture_groups(&pmask, bw, bh) {
        let rough = Rect {
            x0: (g.x0 * BLOCK).saturating_sub(BLOCK),
            y0: (g.y0 * BLOCK).saturating_sub(BLOCK),
            x1: ((g.x1 + 1) * BLOCK).min(img.w),
            y1: ((g.y1 + 1) * BLOCK).min(img.h),
        };
        let mut pieces = Vec::new();
        xy_cut(&busy_sum, rough, &mut pieces, 0);
        for r in pieces {
            let thin = r.w().max(r.h()) > 10 * r.w().min(r.h());
            if r.w() < MIN_PICTURE || r.h() < MIN_PICTURE || thin || picture_share(&pmask, bw, bh, &r) < 0.5 {
                continue;
            }
            if !images.iter().any(|i| i.near(&r, 4)) {
                images.push(r);
            }
        }
    }
    let t2 = Instant::now();

    // Straight runs, leaving out those with picture texture on both sides
    // (edges in a photo's content, not a box): far fewer to pair up
    let pic = |bx: usize, by: usize| bx < bw && by < bh && pmask[by * bw + bx];
    let interior = |r: &Run, horiz: bool| {
        // The nearest blocks wholly on each side of the edge
        let (before, after) = ((r.line + 1).saturating_sub(BLOCK) / BLOCK, (r.line + BLOCK) / BLOCK);
        let n = (r.a / BLOCK..=(r.b - 1) / BLOCK)
            .filter(|&i| if horiz { pic(i, before) && pic(i, after) } else { pic(before, i) && pic(after, i) })
            .count();
        if n * 10 < ((r.b - 1) / BLOCK + 1 - r.a / BLOCK) * 7 {
            return false;
        }
        // Still kept beside a plain line (a gap or a thin line between
        // pictures packed close together): one within 3 px, plain along it
        let len = r.b - r.a;
        let plain_along = |l: usize| {
            let busy = if horiz {
                (r.a..r.b - 1).filter(|&x| step(img.at(x, l), img.at(x + 1, l)) > GRAIN).count()
            } else {
                (r.a..r.b - 1).filter(|&y| step(img.at(l, y), img.at(l, y + 1)) > GRAIN).count()
            };
            busy * 25 <= len
        };
        let lim = if horiz { h } else { w };
        !(r.line.saturating_sub(2)..(r.end + 4).min(lim)).any(plain_along)
    };
    let hs0: Vec<Run> = merge(runs(&eh, h, w, true, w)).into_iter().filter(|r| !interior(r, true)).collect();
    // The screen's edges are borders too: something cut off by them still
    // makes a box (a line at -1 can't be stored: the top and left ones say
    // 0 and the boxes they make are moved back a pixel below)
    let mut hs = join(hs0.clone());
    hs.push(Run { line: 0, end: 0, a: 0, b: w });
    hs.push(Run { line: h - 1, end: h - 1, a: 0, b: w });
    let mut vs: Vec<Run> = join(merge(runs(&ev, w, h, false, w))).into_iter().filter(|r| !interior(r, false)).collect();
    vs.push(Run { line: 0, end: 0, a: 0, b: h });
    vs.push(Run { line: w - 1, end: w - 1, a: 0, b: h });
    vs.sort_by_key(|v| v.line);
    let mut found = boxes(&hs, &vs);
    for r in found.iter_mut() {
        if r.x0 == 1 {
            r.x0 = 0;
        }
        if r.y0 == 1 {
            r.y0 = 0;
        }
    }
    // A side on the screen's edge needs something cut off there: drawn
    // pixels along it, not a plain gap, or the box's own sides running
    // into the edge (a flat panel)
    let cut_off = |strip: Rect| busy_sum.count(strip) * 5 >= strip.area();
    // an edge mark near (x, y): the side's line, within 3 px
    let mark = |m: &[bool], xs: std::ops::Range<usize>, ys: std::ops::Range<usize>| ys.clone().any(|y| xs.clone().any(|x| m[y * w + x]));
    let runs_in = |r: &Rect, side: u8| match side {
        // left/right: the top and bottom lines reach the edge column
        0 | 1 => {
            let xs = if side == 0 { 0..3 } else { w - 3..w };
            (r.y0 == 0 || mark(&eh, xs.clone(), r.y0.saturating_sub(3)..r.y0)) && (r.y1 == h || mark(&eh, xs, r.y1.saturating_sub(3)..r.y1))
        }
        // top/bottom: the sides reach the edge row
        _ => {
            let ys = if side == 2 { 0..3 } else { h - 3..h };
            (r.x0 == 0 || mark(&ev, r.x0.saturating_sub(3)..r.x0, ys.clone())) && (r.x1 == w || mark(&ev, r.x1.saturating_sub(3)..r.x1, ys))
        }
    };
    found.retain(|r| {
        // (two at most: one touching three is a band across the screen)
        [r.x0 == 0, r.y0 == 0, r.x1 == w, r.y1 == h].iter().filter(|e| **e).count() <= 2
            && (r.x0 > 0 || cut_off(Rect { x1: 2, ..*r }) || runs_in(r, 0))
            && (r.x1 < w || cut_off(Rect { x0: w - 2, ..*r }) || runs_in(r, 1))
            && (r.y0 > 0 || cut_off(Rect { y1: 2, ..*r }) || runs_in(r, 2))
            && (r.y1 < h || cut_off(Rect { y0: h - 2, ..*r }) || runs_in(r, 3))
    });
    let pills = pills(&hs0);
    // Text makes straight runs too (a line of letters' feet): a pill's top
    // and bottom have plain colour on both sides
    let plain = |y: usize, r: &Rect| {
        y < h && (r.x0..r.x1.min(w - 1)).filter(|&x| step(img.at(x, y), img.at(x + 1, y)) > 3).count() * 10 <= r.w()
    };
    found.extend(
        pills
            .into_iter()
            .filter(|r| r.y0 >= 2 && plain(r.y0 - 2, r) && plain(r.y0 + 1, r) && plain(r.y1 - 2, r) && plain(r.y1 + 1, r))
            .map(|r| pill_ends(&ev, w, r)),
    );
    // A framed box round another with only plain space between them is a
    // card or frame round the picture: the inner one is the picture
    let ring_plain = |o: &Rect, i: &Rect| {
        let a = Rect { x0: o.x0 + 4, y0: o.y0 + 4, x1: o.x1.saturating_sub(4), y1: o.y1.saturating_sub(4) };
        if a.x1 <= a.x0 || a.y1 <= a.y0 {
            return false;
        }
        let b = Rect { x0: i.x0.saturating_sub(2).max(a.x0), y0: i.y0.saturating_sub(2).max(a.y0), x1: (i.x1 + 2).min(a.x1), y1: (i.y1 + 2).min(a.y1) };
        if b.x1 <= b.x0 || b.y1 <= b.y0 || b.area() == a.area() {
            return false;
        }
        let ring = a.area() - b.area();
        (busy_sum.count(a) - busy_sum.count(b)) * 100 <= ring * 3
    };
    // A box just round another (within 16 px each side) with only plain
    // space between is the same thing: a card, a frame, a line further out
    let snug = |o: &Rect, i: &Rect| {
        i != o && o.holds(i, 0) && i.x0 - o.x0 <= 16 && i.y0 - o.y0 <= 16 && o.x1 - i.x1 <= 16 && o.y1 - i.y1 <= 16 && ring_plain(o, i)
    };
    let all_found = found.clone();
    let mut found: Vec<Rect> = found.iter().copied().filter(|o| !found.iter().any(|i| snug(o, i))).collect();
    // A cut piece is trimmed to what is drawn: a picture with a plain
    // margin inside its border (a sky, a dark corner) loses it. A side moves
    // out to a straight line within 32 px that runs along it (80 % of the
    // side, not much past it) when the strip up to the line is plain, the
    // 4 px beyond the line are plain too (the page; a neighbour across a gap
    // would be busy picture) and the two differ in colour
    let plain = |r: Rect| r.w() > 0 && r.h() > 0 && busy_sum.count(r) * 50 <= r.area();
    let mean = |r: Rect| {
        let mut c = [0usize; 3];
        for y in r.y0..r.y1 {
            for x in r.x0..r.x1 {
                let p = img.at(x, y);
                for k in 0..3 {
                    c[k] += p[k] as usize;
                }
            }
        }
        let n = r.area().max(1);
        [(c[0] / n) as u8, (c[1] / n) as u8, (c[2] / n) as u8]
    };
    let others: Vec<Rect> = all_found.iter().chain(images.iter()).copied().collect();
    for p in images.iter_mut() {
        let q = *p;
        // beyond the line: the page, not another box or picture (one round
        // this piece is fine: the panel it sits in)
        let own = |strip: Rect, beyond: Rect| {
            plain(strip)
                && plain(beyond)
                && step(mean(strip), mean(beyond)) >= EDGE
                && !others.iter().any(|o| *o != q && o.overlaps(&beyond) && !o.holds(&q, 2))
        };
        let (pw, ph) = (q.w(), q.h());
        let spans = |l: &Run, lo: usize, hi: usize, n: usize| l.a <= lo + n / 5 && l.b + n / 5 >= hi && l.b - l.a <= n + 32;
        if let Some(l) = hs.iter().filter(|l| l.line + 1 < q.y0 && l.line + 33 >= q.y0 && l.line >= 4 && spans(l, q.x0, q.x1, pw)).max_by_key(|l| l.line)
            && own(Rect { y0: l.end + 1, y1: q.y0, ..q }, Rect { y0: l.line - 4, y1: l.line, ..q })
        {
            p.y0 = l.line + 1;
        }
        if let Some(l) = hs.iter().filter(|l| l.line >= q.y1 && l.line < q.y1 + 32 && l.end + 5 < h && spans(l, q.x0, q.x1, pw)).min_by_key(|l| l.line)
            && own(Rect { y0: q.y1, y1: l.line + 1, ..q }, Rect { y0: l.end + 1, y1: l.end + 5, ..q })
        {
            p.y1 = l.line + 1;
        }
        if let Some(l) = vs.iter().filter(|l| l.line + 1 < q.x0 && l.line + 33 >= q.x0 && l.line >= 4 && spans(l, q.y0, q.y1, ph)).max_by_key(|l| l.line)
            && own(Rect { x0: l.end + 1, x1: q.x0, ..q }, Rect { x0: l.line - 4, x1: l.line, ..q })
        {
            p.x0 = l.line + 1;
        }
        if let Some(l) = vs.iter().filter(|l| l.line >= q.x1 && l.line < q.x1 + 32 && l.end + 5 < w && spans(l, q.y0, q.y1, ph)).min_by_key(|l| l.line)
            && own(Rect { x0: q.x1, x1: l.line + 1, ..q }, Rect { x0: l.end + 1, x1: l.end + 5, ..q })
        {
            p.x1 = l.line + 1;
        }
    }
    let t3 = Instant::now();
    // A box with enough picture in it is a picture found by its edges
    // (a thumbnail, a cover), unless what is drawn inside stops short of
    // its sides: then it holds pictures (a panel, a window with padding)
    // A divider: a line across the box, plain along its length, with an
    // edge on both sides within 4 px (a gap or a 1 px line between two
    // pictures; a sky has no edges beside it, a horizon is not plain).
    // A box with one is a group of pictures, not one
    let divided = |r: &Rect| {
        let line = |len: usize, along: &dyn Fn(usize) -> bool, sides: &dyn Fn(usize) -> bool| {
            // stop as soon as it can't be plain, or can't have its edges
            let (mut n, mut miss) = (0, 0);
            for i in 0..len.saturating_sub(1) {
                n += along(i) as usize;
                if n * 50 > len {
                    return false;
                }
            }
            for i in 0..len {
                miss += !sides(i) as usize;
                if miss * 10 > len * 2 {
                    return false;
                }
            }
            true
        };
        let (rw, rh) = (r.w(), r.h());
        let near = |m: &[bool], at: &dyn Fn(usize) -> usize, lo: usize, hi: usize| (lo..=hi).any(|d| m[at(d)]);
        (r.x0 + 12..r.x1.saturating_sub(12)).any(|x| {
            line(
                rh,
                &|i| step(img.at(x, r.y0 + i), img.at(x, r.y0 + i + 1)) > GRAIN,
                &|i| {
                    let y = r.y0 + i;
                    near(&ev, &|d| y * w + x - d, 1, 4) && near(&ev, &|d| y * w + x + d, 0, 3)
                },
            )
        }) || (r.y0 + 12..r.y1.saturating_sub(12)).any(|y| {
            line(
                rw,
                &|i| step(img.at(r.x0 + i, y), img.at(r.x0 + i + 1, y)) > GRAIN,
                &|i| {
                    let x = r.x0 + i;
                    near(&eh, &|d| (y - d) * w + x, 1, 4) && near(&eh, &|d| (y + d) * w + x, 0, 3)
                },
            )
        })
    };
    let pictury: Vec<Rect> =
        found.iter().copied().filter(|r| r.w() >= MIN_PICTURE && r.h() >= MIN_PICTURE && picture_share(&anymask, bw, bh, r) >= 0.25).collect();
    let holds_pictures = |r: &Rect| {
        let inner: Vec<&Rect> = images
            .iter()
            .chain(&pictury)
            .filter(|i| {
                // inside it, with a margin of 6 px or more on three sides at
                // least (a figure's photo can sit flush with its top)
                let m = [i.x0 >= r.x0 + 6, i.y0 >= r.y0 + 6, i.x1 + 6 <= r.x1, i.y1 + 6 <= r.y1];
                *i != r && i.area() >= 64 * 64 && r.holds(i, 0) && m.iter().filter(|&&v| v).count() >= 3
            })
            .collect();
        if inner.is_empty() {
            return false;
        }
        let (mut rest, mut pic) = (0, 0);
        for by in r.y0.div_ceil(BLOCK)..(r.y1 / BLOCK).min(bh) {
            for bx in r.x0.div_ceil(BLOCK)..(r.x1 / BLOCK).min(bw) {
                let (cx, cy) = (bx * BLOCK + BLOCK / 2, by * BLOCK + BLOCK / 2);
                if inner.iter().any(|i| cx >= i.x0 && cx < i.x1 && cy >= i.y0 && cy < i.y1) {
                    continue;
                }
                rest += 1;
                pic += anymask[by * bw + bx] as usize;
            }
        }
        rest == 0 || pic * 10 < rest * 3
    };
    let framed: Vec<Rect> = pictury
        .iter()
        .copied()
        .filter(|r| {
            // It holds pictures (a card, a panel, a window) when pictures of
            // 64 x 64 or more (cut pieces, or boxes that are pictures) sit
            // inside it with a margin all round and the rest of it is
            // mostly not picture (text, flat colour); a logo in a photo
            // has more photo round it
            !holds_pictures(r)
            // and it is not a shape in a bigger picture's content: inside a
            // cut piece, well in from both its sides one way (a picture's
            // piece runs on past it on one side at most, into text nearby),
            // or a small part of it
            && !images.iter().any(|i| {
                // (not a box running the piece's whole height or width with
                // straight sides: a column of a masonry grid whose gutters
                // were too busy to cut at, not a shape in a photo)
                let spans = (r.y0 <= i.y0 + 4 && r.y1 + 4 >= i.y1) || (r.x0 <= i.x0 + 4 && r.x1 + 4 >= i.x1);
                i.holds(r, 2)
                    && !spans
                    && ((r.x0 > i.x0 + 8 && r.x1 + 8 < i.x1) || (r.y0 > i.y0 + 8 && r.y1 + 8 < i.y1) || r.area() * 10 < i.area() * 6)
            })
            // and no cut piece of another picture pokes in across its side
            // (it would join two pictures): mostly outside, partly in
            && !images.iter().any(|i| i.overlaps(r) && !i.holds(r, 2) && !r.holds(i, 2) && i.cut(r).w() > 4 && i.cut(r).h() > 4 && i.cut(r).area() * 2 < i.area())
            && !divided(r)
        })
        .collect();
    // A picture is a leaf. Edge-found ones first (their sides are real),
    // biggest first; then the cut pieces that touch none of them (a piece
    // can run on past a picture when something links it to a neighbour)
    let images_all = images.clone();
    let mut kept: Vec<Rect> = Vec::new();

    // (a frame goes round: inset on three sides at least. A plain band
    // along one or two sides is a frame only in the page's colour, the gap
    // to a neighbour; in another colour it is part of the picture, a sky)
    let round = |o: &Rect, i: &Rect| [i.x0 >= o.x0 + 2, i.y0 >= o.y0 + 2, i.x1 + 2 <= o.x1, i.y1 + 2 <= o.y1].iter().filter(|&&v| v).count() >= 3;
    // The page round a box: the median of the 4 px band round it, where on
    // screen (neighbours' edges and text sit in that band too)
    let page_of = |o: &Rect| {
        let g = Rect { x0: o.x0.saturating_sub(4), y0: o.y0.saturating_sub(4), x1: (o.x1 + 4).min(w), y1: (o.y1 + 4).min(h) };
        let mut out: [Vec<u8>; 3] = Default::default();
        for y in g.y0..g.y1 {
            for x in g.x0..g.x1 {
                if x >= o.x0 && x < o.x1 && y >= o.y0 && y < o.y1 {
                    continue;
                }
                let p = img.at(x, y);
                (0..3).for_each(|k| out[k].push(p[k]));
            }
        }
        if out[0].is_empty() {
            return None;
        }
        Some(out.map(|mut v| {
            v.sort_unstable();
            v[v.len() / 2]
        }))
    };
    // Mean colour of o outside i
    let ring_mean = |o: &Rect, i: &Rect| {
        let (mut ring, mut n) = ([0usize; 3], 0usize);
        for y in o.y0..o.y1 {
            for x in o.x0..o.x1 {
                if x >= i.x0 && x < i.x1 && y >= i.y0 && y < i.y1 {
                    continue;
                }
                let p = img.at(x, y);
                (0..3).for_each(|k| ring[k] += p[k] as usize);
                n += 1;
            }
        }
        (n > 0).then(|| ring.map(|v| (v / n) as u8))
    };
    // (24: a page behind a see-through window varies; a sky is far off)
    let page_band = |o: &Rect, i: &Rect| match (ring_mean(o, i), page_of(o)) {
        (Some(r), Some(p)) => step(r, p) <= 24,
        _ => false,
    };
    // One side band alone, 8 px or wider beside the inner box, plain and in
    // the page's colour: the gutter to a neighbour column (the band on
    // another side may hold the pin's caption)
    let gutter_side = |o: &Rect, i: &Rect| {
        let bands = [
            Rect { x0: o.x0, x1: i.x0, ..*i },
            Rect { x0: i.x1, x1: o.x1, ..*i },
            Rect { y0: o.y0, y1: i.y0, ..*i },
            Rect { y0: i.y1, y1: o.y1, ..*i },
        ];
        let page = page_of(o);
        let empty = Rect { x0: 0, y0: 0, x1: 0, y1: 0 };
        bands.iter().any(|b| {
            // (2 px in from each side: the pictures' own edges border it)
            let core = Rect { x0: b.x0 + 2, y0: b.y0 + 2, x1: b.x1.saturating_sub(2), y1: b.y1.saturating_sub(2) };
            b.w() >= 8
                && b.h() >= 8
                && busy_sum.count(core) * 50 <= core.area()
                && matches!((ring_mean(b, &empty), page), (Some(m), Some(p)) if step(m, p) <= 24)
        })
    };
    let mut framed: Vec<Rect> = framed
        .iter()
        .copied()
        .filter(|o| !framed.iter().any(|i| i != o && o.holds(i, 0) && ((ring_plain(o, i) && (round(o, i) || page_band(o, i))) || gutter_side(o, i))))
        .collect();
    framed.sort_by_key(|r| std::cmp::Reverse(r.area()));
    images.sort_by_key(|r| std::cmp::Reverse(r.area()));
    let n_framed = framed.len();
    for (i, r) in framed.into_iter().chain(images).enumerate() {
        if kept.iter().any(|k| k.near(&r, 4) || k.overlaps(&r)) {
            continue;
        }
        // A cut piece running across the side of a bigger box (from the
        // picture into the page around it) is not a picture
        if i >= n_framed && found.iter().any(|b| b.area() > r.area() && b.overlaps(&r) && !b.holds(&r, 2) && !r.holds(b, 2)) {
            continue;
        }
        kept.push(r);
    }
    // Moving content is a picture: a box mostly moving becomes one, and a
    // moving area of 96 x 96 or more outside every picture is one, trimmed
    // to the pixels that changed
    if let Some(e) = earlier.filter(|e| e.w == w && e.h == h) {
        let mv = moving_blocks(img, e);
        let share = |r: &Rect| {
            let (bx0, by0, bx1, by1) = (r.x0.div_ceil(BLOCK), r.y0.div_ceil(BLOCK), (r.x1 / BLOCK).min(bw), (r.y1 / BLOCK).min(bh));
            let total = bx1.saturating_sub(bx0) * by1.saturating_sub(by0);
            let n = (by0..by1).flat_map(|y| (bx0..bx1).map(move |x| (x, y))).filter(|&(x, y)| mv[y * bw + x]).count();
            (n, total)
        };
        let inside = |k: &Rect, r: &Rect| k.cut(r).area() * 10 >= k.area() * 8;
        let mut found_by_size = found.clone();
        found_by_size.sort_by_key(|r| std::cmp::Reverse(r.area()));
        for r in found_by_size {
            let (n, total) = share(&r);
            if n >= 4 && n * 10 >= total * 3 && r.w() >= MIN_PICTURE && r.h() >= MIN_PICTURE && !kept.iter().any(|k| k.overlaps(&r) && !inside(k, &r)) {
                kept.retain(|k| !inside(k, &r));
                kept.push(r);
            }
        }
        let changed = |x: usize, y: usize| step(img.at(x, y), e.at(x, y)) > GRAIN;
        for g in picture_groups(&mv, bw, bh) {
            let rough = Rect {
                x0: (g.x0 * BLOCK).saturating_sub(BLOCK),
                y0: (g.y0 * BLOCK).saturating_sub(BLOCK),
                x1: ((g.x1 + 1) * BLOCK).min(w),
                y1: ((g.y1 + 1) * BLOCK).min(h),
            };
            let (mut x0, mut y0, mut x1, mut y1) = (usize::MAX, usize::MAX, 0, 0);
            for y in rough.y0..rough.y1 {
                for x in rough.x0..rough.x1 {
                    if changed(x, y) {
                        (x0, y0, x1, y1) = (x0.min(x), y0.min(y), x1.max(x + 1), y1.max(y + 1));
                    }
                }
            }
            let r = Rect { x0, y0, x1, y1 };
            if x1 > x0 && r.w() >= 96 && r.h() >= 96 && !kept.iter().any(|k| k.overlaps(&r)) {
                kept.push(r);
            }
        }
    }
    // A box lined up with pictures is one too (a thumbnail of plain
    // shapes, a dark one, a smooth sky). Either the same size as two or
    // more pictures in its row or column (boxes from before dropping
    // frames: a thumbnail's white border is a plain frame round what is
    // drawn in it), or in a column with the same left edge and width, or a
    // row with the same top and height, as two or more others of which one
    // at least is a picture already (boxes after dropping frames: a box
    // from a card's border to its picture's would join in). Repeated, so a
    // grid of them follows one picture. What was taken inside it is its
    // content.
    let same = |a: &Rect, b: &Rect| a.w().abs_diff(b.w()) <= 4 && a.h().abs_diff(b.h()) <= 4;
    let row_or_col = |a: &Rect, b: &Rect| a.y0.abs_diff(b.y0) <= 4 || a.x0.abs_diff(b.x0) <= 4;
    let lined = |a: &Rect, b: &Rect| {
        !a.overlaps(b)
            && ((a.x0.abs_diff(b.x0) <= 4 && a.w().abs_diff(b.w()) <= 4) || (a.y0.abs_diff(b.y0) <= 4 && a.h().abs_diff(b.h()) <= 4))
    };
    let mut cands: Vec<Rect> = all_found.iter().copied().filter(|r| r.w() >= MIN_PICTURE && r.h() >= MIN_PICTURE).collect();
    // divided() scans pixels: work it out once per candidate
    let loose: Vec<Rect> = cands.iter().copied().filter(|r| found.contains(r) && r.w() >= 96 && r.h() >= 96 && !divided(r)).collect();
    let loose_ok = |r: &Rect| loose.contains(r);
    loop {
        let mut added = false;
        for i in 0..cands.len() {
            let r = cands[i];
            let inside = |k: &Rect| r.area() > k.area() && k.cut(&r).area() * 10 >= k.area() * 8;
            if kept.iter().any(|k| k.near(&r, 4) || k.holds(&r, 2) || (k.overlaps(&r) && !inside(k))) {
                continue;
            }
            let strict = kept.iter().filter(|k| same(k, &r) && row_or_col(k, &r) && !k.overlaps(&r)).count() >= 2;
            let pics = kept.iter().filter(|k| lined(k, &r)).count();
            let others = cands.iter().filter(|c| **c != r && loose_ok(c) && lined(c, &r) && !kept.iter().any(|k| k.overlaps(c))).count();
            // (loose: nothing taken inside it)
            let clear = !kept.iter().any(|k| k.overlaps(&r));
            if strict || (loose_ok(&r) && clear && pics >= 1 && pics + others >= 2) {
                kept.retain(|k| !inside(k));
                kept.push(r);
                added = true;
            }
        }
        cands.retain(|c| !kept.contains(c));
        if !added {
            break;
        }
    }
    fill_rows(&mut kept, &images_all, (&eh, &ev), &busy_sum, w, h, false);
    fill_rows(&mut kept, &images_all, (&eh, &ev), &busy_sum, w, h, true);
    let mut areas: Vec<Area> = kept.iter().map(|&r| Area { kind: Kind::Image, r }).collect();
    // Boxes: none inside a picture or cutting across one (edges in the
    // picture's content); of near-duplicates (both sides of a 1 px border,
    // a shadow) keep the biggest, which takes the border in
    found.sort_by_key(|r| std::cmp::Reverse(r.area()));
    for r in found {
        if areas.iter().any(|a| a.r.near(&r, 4)) {
            continue;
        }
        if kept.iter().any(|k| k.holds(&r, 2) || (k.overlaps(&r) && !r.holds(k, 2))) {
            continue;
        }
        // The rest of a card round a picture: a box with one of the
        // picture's whole edges as a side, beside it or round it (spanning
        // it to within 16 px at both ends)
        let rest = |k: &Rect| {
            let across = k.x0 + 16 >= r.x0 && k.x0 <= r.x0 + 16 && k.x1 <= r.x1 + 16 && k.x1 + 16 >= r.x1;
            let along = k.y0 + 16 >= r.y0 && k.y0 <= r.y0 + 16 && k.y1 <= r.y1 + 16 && k.y1 + 16 >= r.y1;
            let on = |a: usize, b: usize| a.abs_diff(b) <= 2;
            (across && (on(r.y0, k.y1) || on(r.y1, k.y0) || on(r.y0, k.y0) || on(r.y1, k.y1)))
                || (along && (on(r.x0, k.x1) || on(r.x1, k.x0) || on(r.x0, k.x0) || on(r.x1, k.x1)))
        };
        if kept.iter().any(rest) {
            continue;
        }
        // A box round one picture with only a plain ring (up to 32 px) is
        // its card or the space between its neighbours, not an area of its
        // own
        let card = |k: &Rect| {
            r.holds(k, 0) && k.x0 - r.x0 <= 32 && k.y0 - r.y0 <= 32 && r.x1 - k.x1 <= 32 && r.y1 - k.y1 <= 32 && ring_plain(&r, k)
        };
        // (or with a plain gutter beside it in the page's colour: the rest
        // is a caption and the gap to the next column)
        if kept.iter().filter(|k| r.holds(k, 0)).count() == 1 && kept.iter().any(|k| card(k) || (r.holds(k, 0) && *k != r && gutter_side(&r, k))) {
            continue;
        }
        areas.push(Area { kind: Kind::Box, r });
    }
    // A box that is just pictures packed together (85 % of it, two or
    // more) is a group of them: only the outermost one is kept (the whole
    // grid, not a row or a column of it)
    let group = |r: &Rect| {
        let inside: Vec<&Rect> = kept.iter().filter(|k| r.holds(k, 2)).collect();
        inside.len() >= 2 && inside.iter().map(|k| k.cut(r).area()).sum::<usize>() * 100 >= r.area() * 85
    };
    let groups: Vec<Rect> = areas.iter().filter(|a| a.kind == Kind::Box && group(&a.r)).map(|a| a.r).collect();
    areas.retain(|a| a.kind != Kind::Box || !groups.iter().any(|g| *g != a.r && g.holds(&a.r, 2) && groups.contains(&a.r)));
    areas.sort_by_key(|a| a.r.area());
    // Boxes sharing three sides with the fourth a few pixels off (a pane's
    // own line and a scrollbar's or separator band's next to it) are one:
    // the smallest, whose line is the pane's
    let mut boxes_seen: Vec<Rect> = Vec::new();
    areas.retain(|a| {
        if a.kind != Kind::Box {
            return true;
        }
        let r = a.r;
        let twin = |k: &Rect| {
            let d = [k.x0.abs_diff(r.x0), k.y0.abs_diff(r.y0), k.x1.abs_diff(r.x1), k.y1.abs_diff(r.y1)];
            d.iter().filter(|&&v| v <= TOL).count() >= 3 && d.iter().all(|&v| v <= 8)
        };
        // (seen ones count, dropped or not: a chain of 6 px steps is one)
        let dup = boxes_seen.iter().any(twin);
        boxes_seen.push(r);
        !dup
    });
    let tm = Timings {
        edges: (t1 - t0).as_micros(),
        boxes: (t3 - t2).as_micros(),
        pictures: (t2 - t1).as_micros(),
        counts: (hs.len(), vs.len()),
    };
    (areas, tm)
}

fn read_still(path: &str) -> Result<Image, String> {
    let data = std::fs::read(path).map_err(|e| format!("cannot read {path}: {e}"))?;
    parse_ppm(&data).map_err(|e| format!("{path}: {e}"))
}

fn draw(img: &Image, areas: &[Area], out: &str) -> Result<(), String> {
    let mut px = img.px.clone();
    for a in areas {
        let c = match a.kind {
            Kind::Box => [255, 0, 255],
            Kind::Image => [0, 255, 0],
        };
        let r = a.r;
        let mut put = |x: usize, y: usize| {
            if x < img.w && y < img.h {
                let i = (y * img.w + x) * 3;
                px[i..i + 3].copy_from_slice(&c);
            }
        };
        for x in r.x0..r.x1 {
            put(x, r.y0);
            put(x, r.y1.saturating_sub(1));
        }
        for y in r.y0..r.y1 {
            put(r.x0, y);
            put(r.x1.saturating_sub(1), y);
        }
    }
    let mut data = format!("P6\n{} {}\n255\n", img.w, img.h).into_bytes();
    data.extend_from_slice(&px);
    std::fs::write(out, data).map_err(|e| format!("cannot write {out}: {e}"))
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().map(String::as_str) == Some("--draw") {
        let (out, still, earlier) = match args.as_slice() {
            [_, out, still] => (out, still, None),
            [_, out, still, earlier] => (out, still, Some(earlier)),
            _ => {
                eprintln!("{USAGE}");
                return ExitCode::from(2);
            }
        };
        let earlier = match earlier.map(|e| read_still(e)).transpose() {
            Ok(e) => e,
            Err(e) => {
                eprintln!("qss-detect: {e}");
                return ExitCode::from(1);
            }
        };
        let img = match read_still(still) {
            Ok(i) => i,
            Err(e) => {
                eprintln!("qss-detect: {e}");
                return ExitCode::from(1);
            }
        };
        let t = Instant::now();
        let (areas, tm) = detect_with(&img, earlier.as_ref());
        eprintln!(
            "{} areas in {} ms (edges {} ms, {} h / {} v segments; boxes {} ms; pictures {} ms)",
            areas.len(),
            t.elapsed().as_millis(),
            tm.edges / 1000,
            tm.counts.0,
            tm.counts.1,
            tm.boxes / 1000,
            tm.pictures / 1000
        );
        for a in &areas {
            println!("{} {} {} {} {}", a.kind.name(), a.r.x0, a.r.y0, a.r.w(), a.r.h());
        }
        return match draw(&img, &areas, out) {
            Ok(()) => ExitCode::SUCCESS,
            Err(e) => {
                eprintln!("qss-detect: {e}");
                ExitCode::from(1)
            }
        };
    }
    let (mut with_windows, mut motion, mut args) = (false, false, &args[..]);
    while let Some(flag) = args.first() {
        match flag.as_str() {
            "--windows" => with_windows = true,
            "--motion" => motion = true,
            _ => break,
        }
        args = &args[1..];
    }
    let group = if motion { 6 } else { 5 };
    if args.is_empty() || !args.len().is_multiple_of(group) {
        eprintln!("{USAGE}");
        return ExitCode::from(2);
    }
    let mut mons = Vec::new();
    for c in args.chunks(group) {
        let earlier = motion.then(|| c[1].clone());
        let nums: Result<Vec<f64>, _> = c[group - 4..].iter().map(|s| s.parse::<f64>()).collect();
        match nums {
            Ok(n) if n[2] > 0.0 && n[3] > 0.0 => mons.push((c[0].clone(), earlier, n[0], n[1], n[2], n[3])),
            _ => {
                eprintln!("{USAGE}");
                return ExitCode::from(2);
            }
        }
    }
    type Found = Vec<(&'static str, f64, f64, f64, f64)>;
    let results: Vec<Result<Found, String>> = std::thread::scope(|s| {
        let hs: Vec<_> = mons
            .iter()
            .map(|(path, earlier, x, y, w, h)| {
                s.spawn(move || {
                    let img = read_still(path)?;
                    // (an earlier still that can't be read just means no motion)
                    let earlier = earlier.as_ref().and_then(|e| read_still(e).ok());
                    let (areas, _) = detect_with(&img, earlier.as_ref());
                    let (sx, sy) = (w / img.w as f64, h / img.h as f64);
                    Ok(areas
                        .iter()
                        .map(|a| {
                            let r = a.r;
                            let gx = (x + r.x0 as f64 * sx).round();
                            let gy = (y + r.y0 as f64 * sy).round();
                            let gw = (x + r.x1 as f64 * sx).round() - gx;
                            let gh = (y + r.y1 as f64 * sy).round() - gy;
                            (a.kind.name(), gx, gy, gw, gh)
                        })
                        .collect())
                })
            })
            .collect();
        hs.into_iter().map(|h| h.join().unwrap_or_else(|_| Err("detection failed".into()))).collect()
    });
    let mut code = ExitCode::SUCCESS;
    let mut all: Found = Vec::new();
    for r in results {
        match r {
            Ok(found) => all.extend(found),
            Err(e) => {
                eprintln!("qss-detect: {e}");
                code = ExitCode::from(1);
            }
        }
    }
    if with_windows {
        // A window whose border was found already is that area
        let near = |a: &(&str, f64, f64, f64, f64), w: &(f64, f64, f64, f64)| {
            (a.1 - w.0).abs() <= 6.0 && (a.2 - w.1).abs() <= 6.0 && (a.1 + a.3 - w.0 - w.2).abs() <= 6.0 && (a.2 + a.4 - w.1 - w.3).abs() <= 6.0
        };
        let wins: Vec<_> = windows().into_iter().filter(|w| !all.iter().any(|a| near(a, w))).collect();
        all.extend(wins.into_iter().map(|(x, y, w, h)| ("window", x, y, w, h)));
    }
    for (k, x, y, w, h) in all {
        println!("{k} {x} {y} {w} {h}");
    }
    code
}

/// Hyprland's windows on show, in layout coordinates: mapped, not hidden,
/// not fullscreen (that is the monitor), on their monitor's active
/// workspace, or its special one while that is shown. Empty if hyprctl
/// can't be asked.
fn windows() -> Vec<(f64, f64, f64, f64)> {
    let ask = |what: &str| -> Option<serde_json::Value> {
        let out = std::process::Command::new("hyprctl").args(["-j", what]).stderr(std::process::Stdio::null()).output().ok()?;
        serde_json::from_slice(&out.stdout).ok()
    };
    let (Some(mons), Some(clients)) = (ask("monitors"), ask("clients")) else {
        return Vec::new();
    };
    let num = |v: &serde_json::Value, k: &str| v.get(k).and_then(serde_json::Value::as_i64);
    // (by name: special workspaces have no id in hyprctl -j; no special
    // one shown = an empty name)
    let ws = |v: &serde_json::Value, k: &str| v.get(k)?.get("name")?.as_str().filter(|n| !n.is_empty()).map(str::to_owned);
    // monitor id -> the workspace shown on it
    let shown: Vec<(i64, String)> = mons
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|m| Some((num(m, "id")?, ws(m, "specialWorkspace").or(ws(m, "activeWorkspace"))?)))
        .collect();
    let pair = |v: &serde_json::Value, k: &str| {
        let a = v.get(k)?.as_array()?;
        Some((a.first()?.as_f64()?, a.get(1)?.as_f64()?))
    };
    clients
        .as_array()
        .into_iter()
        .flatten()
        .filter(|c| c.get("mapped").and_then(serde_json::Value::as_bool) == Some(true))
        .filter(|c| c.get("hidden").and_then(serde_json::Value::as_bool) != Some(true))
        .filter(|c| num(c, "fullscreen").unwrap_or(0) == 0)
        .filter(|c| matches!((num(c, "monitor"), ws(c, "workspace")), (Some(m), Some(w)) if shown.iter().any(|s| s.0 == m && s.1 == w)))
        .filter_map(|c| {
            let ((x, y), (w, h)) = (pair(c, "at")?, pair(c, "size")?);
            (w >= MIN_BOX as f64 && h >= MIN_BOX as f64).then_some((x, y, w, h))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The third run sorts after the second (another a / 8 bucket) but lies
    /// inside the segment the first two made
    #[test]
    fn merge_takes_a_run_inside_a_segment() {
        let run = |line, a| Run { line, end: line, a, b: 100 };
        let out = merge(vec![run(10, 7), run(12, 7), run(11, 8)]);
        assert_eq!(out.len(), 1);
        assert_eq!((out[0].line, out[0].end, out[0].a, out[0].b), (10, 12, 7, 100));
    }

    fn canvas(w: usize, h: usize, c: [u8; 3]) -> Image {
        Image { w, h, px: c.iter().copied().cycle().take(w * h * 3).collect() }
    }

    fn put(img: &mut Image, x: usize, y: usize, c: [u8; 3]) {
        let i = (y * img.w + x) * 3;
        img.px[i..i + 3].copy_from_slice(&c);
    }

    /// Filled box with corner radius r (outline: a 1 px border in `line`)
    fn rounded(img: &mut Image, r: Rect, rad: f64, fill: [u8; 3], line: Option<[u8; 3]>) {
        for y in r.y0..r.y1 {
            for x in r.x0..r.x1 {
                // Distance outside the rounded shape, from the nearest
                // corner circle's centre
                let (cx, cy) = (x as f64 + 0.5, y as f64 + 0.5);
                let ix = cx.clamp(r.x0 as f64 + rad, r.x1 as f64 - rad);
                let iy = cy.clamp(r.y0 as f64 + rad, r.y1 as f64 - rad);
                let d = ((cx - ix).powi(2) + (cy - iy).powi(2)).sqrt();
                if d <= rad {
                    let edge = (rad > 0.0 && rad - d < 1.0) || x == r.x0 || y == r.y0 || x + 1 == r.x1 || y + 1 == r.y1;
                    put(img, x, y, if edge { line.unwrap_or(fill) } else { fill });
                }
            }
        }
    }

    /// Photo-like texture: noise around a slowly changing colour
    fn photo(img: &mut Image, r: Rect, seed: u32) {
        let mut s = seed.wrapping_mul(2654435761).max(1);
        for y in r.y0..r.y1 {
            for x in r.x0..r.x1 {
                s ^= s << 13;
                s ^= s >> 17;
                s ^= s << 5;
                let n = (s % 60) as i32 - 30;
                let base = [80 + (x - r.x0) as i32, 120 + (y - r.y0) as i32 / 2, 140];
                put(img, x, y, base.map(|v| (v + n).clamp(0, 255) as u8));
            }
        }
    }

    fn find(areas: &[Area], kind: Kind, r: Rect, d: usize) -> bool {
        areas.iter().any(|a| a.kind == kind && a.r.near(&r, d))
    }

    const BG: [u8; 3] = [18, 18, 20];

    #[test]
    fn reads_ppm() {
        let mut data = b"P6\n# comment\n3 2\n255\n".to_vec();
        data.extend((0..18).map(|i| i as u8));
        let img = parse_ppm(&data).unwrap();
        assert_eq!((img.w, img.h), (3, 2));
        assert_eq!(img.at(1, 1), [12, 13, 14]);
        assert!(parse_ppm(b"P6\n3 2\n255\n\x00").is_err());
        assert!(parse_ppm(b"P3\n1 1\n255\n0 0 0").is_err());
    }

    #[test]
    fn finds_a_rounded_panel_one_shade_off() {
        let mut img = canvas(400, 300, BG);
        let r = Rect { x0: 50, y0: 40, x1: 330, y1: 250 };
        rounded(&mut img, r, 14.0, [28, 28, 31], None);
        let (areas, _) = detect(&img);
        assert!(find(&areas, Kind::Box, r, 2), "{areas:?}");
    }

    #[test]
    fn finds_each_pane_of_a_grid_and_the_whole() {
        let mut img = canvas(500, 300, BG);
        let line = [70, 70, 75];
        let outer = Rect { x0: 20, y0: 20, x1: 480, y1: 280 };
        rounded(&mut img, outer, 0.0, BG, Some(line));
        // A divider from top to bottom, inset 6 px (drawn a little in)
        for y in 26..274 {
            put(&mut img, 250, y, line);
        }
        let (areas, _) = detect(&img);
        assert!(find(&areas, Kind::Box, outer, 2), "{areas:?}");
        assert!(find(&areas, Kind::Box, Rect { x0: 20, y0: 20, x1: 251, y1: 280 }, 2), "{areas:?}");
        assert!(find(&areas, Kind::Box, Rect { x0: 250, y0: 20, x1: 480, y1: 280 }, 2), "{areas:?}");
    }

    #[test]
    fn finds_a_pill() {
        let mut img = canvas(300, 120, BG);
        let r = Rect { x0: 40, y0: 40, x1: 240, y1: 76 };
        rounded(&mut img, r, 18.0, [45, 45, 50], None);
        let (areas, _) = detect(&img);
        assert!(find(&areas, Kind::Box, r, 2), "{areas:?}");
    }

    #[test]
    fn photos_in_a_row_are_one_each() {
        let mut img = canvas(700, 260, BG);
        let mut want = Vec::new();
        for i in 0..4 {
            let r = Rect { x0: 20 + i * 165, y0: 40, x1: 20 + i * 165 + 150, y1: 190 };
            photo(&mut img, r, i as u32 + 1);
            want.push(r);
        }
        let (areas, _) = detect(&img);
        for r in want {
            assert!(find(&areas, Kind::Image, r, 2), "{r:?} in {areas:?}");
        }
        assert!(!areas.iter().any(|a| a.r.w() > 200), "{areas:?}");
    }

    #[test]
    fn photos_on_a_grainy_background() {
        // A translucent window over a blurred wallpaper: every pixel steps
        // by 1-3 from the next, so the gaps are not perfectly plain
        let mut img = canvas(760, 300, BG);
        let mut s = 7u32;
        for y in 0..300 {
            for x in 0..760 {
                s ^= s << 13;
                s ^= s >> 17;
                s ^= s << 5;
                let g = (s % 4) as u8;
                put(&mut img, x, y, [40 + g, 30 + g, 44 + g + (x / 60) as u8]);
            }
        }
        let mut want = Vec::new();
        for i in 0..3 {
            let r = Rect { x0: 20 + i * 246, y0: 50, x1: 20 + i * 246 + 230, y1: 180 };
            photo(&mut img, r, i as u32 + 9);
            want.push(r);
        }
        let (areas, _) = detect(&img);
        for r in want {
            assert!(find(&areas, Kind::Image, r, 2), "{r:?} in {areas:?}");
        }
        assert!(!areas.iter().any(|a| a.r.w() > 260 && a.r.w() < 700), "{areas:?}");
    }

    #[test]
    fn the_screen_edge_closes_what_it_cuts_off() {
        let mut img = canvas(800, 400, BG);
        // A window with a gap round it: no box from its border to the edge
        rounded(&mut img, Rect { x0: 20, y0: 20, x1: 780, y1: 200 }, 0.0, [40, 44, 52], Some([90, 96, 110]));
        // A flat panel and a photo running off the bottom
        rounded(&mut img, Rect { x0: 60, y0: 260, x1: 360, y1: 400 }, 0.0, [52, 58, 70], Some([110, 116, 130]));
        for x in 61..359 {
            put(&mut img, x, 399, [52, 58, 70]);
        }
        let ph = Rect { x0: 440, y0: 250, x1: 720, y1: 400 };
        photo(&mut img, ph, 3);
        let (areas, _) = detect(&img);
        assert!(find(&areas, Kind::Box, Rect { x0: 60, y0: 260, x1: 360, y1: 400 }, 2), "{areas:?}");
        assert!(find(&areas, Kind::Image, ph, 2), "{areas:?}");
        assert!(find(&areas, Kind::Box, Rect { x0: 20, y0: 20, x1: 780, y1: 200 }, 2), "{areas:?}");
        let edge = |a: &Area| a.r.x0 == 0 || a.r.y0 == 0 || a.r.x1 == 800;
        assert!(!areas.iter().any(edge), "{areas:?}");
    }

    #[test]
    fn a_row_of_thumbnails_with_a_card_and_a_collage() {
        let mut img = canvas(1300, 320, BG);
        // A hover card round the second one
        rounded(&mut img, Rect { x0: 332, y0: 52, x1: 648, y1: 300 }, 10.0, [34, 36, 42], None);
        let thumbs: Vec<Rect> = (0..4).map(|i| Rect { x0: 20 + i * 320, y0: 60, x1: 320 + i * 320, y1: 230 }).collect();
        for (i, r) in thumbs.iter().take(3).enumerate() {
            photo(&mut img, *r, i as u32 + 21);
        }
        // The first one's top edge steps down a row halfway along
        for x in 20..170 {
            put(&mut img, x, 60, BG);
        }
        // The last is white with four black squares in it
        rounded(&mut img, thumbs[3], 0.0, [255, 255, 255], None);
        for k in 0..4 {
            let x0 = thumbs[3].x0 + 10 + k * 72;
            rounded(&mut img, Rect { x0, y0: 70, x1: x0 + 62, y1: 220 }, 0.0, [0, 0, 0], None);
        }
        let (areas, _) = detect(&img);
        for r in &thumbs {
            assert!(find(&areas, Kind::Image, *r, 2), "{r:?} in {areas:?}");
        }
        // Nothing in the collage, no card
        assert!(!areas.iter().any(|a| thumbs[3].holds(&a.r, 0) && a.r != thumbs[3] && !a.r.near(&thumbs[3], 2)), "{areas:?}");
        // (the card itself is fine; the part of it under the picture is not)
        assert!(!areas.iter().any(|a| a.r.x0 < 336 && a.r.x1 > 644 && a.r.y0 > 200), "{areas:?}");
    }

    #[test]
    fn moving_content_is_a_picture_hover_and_cursor_are_not() {
        // A cartoon: flat discs drifting on a flat background (no texture,
        // nothing smooth, no straight lines: not a picture on one still)
        let frame = |img: &mut Image, r: Rect, t: f64| {
            let shift = t * 8.0;
            for y in r.y0..r.y1 {
                for x in r.x0..r.x1 {
                    let (fx, fy) = ((x - r.x0) as f64 + shift, (y - r.y0) as f64);
                    let (cx, cy) = ((fx / 50.0).floor() * 50.0 + 25.0, (fy / 50.0).floor() * 50.0 + 25.0);
                    let disc = (fx - cx).powi(2) + (fy - cy).powi(2) <= 18.0 * 18.0;
                    put(img, x, y, if disc { [200, 120, 60] } else { [30, 40, 70] });
                }
            }
        };
        let scene = |t: f64, hover: bool, cursor: bool| {
            let mut img = canvas(900, 400, BG);
            // A player with a border, a bare moving area, a card
            rounded(&mut img, Rect { x0: 30, y0: 30, x1: 350, y1: 220 }, 0.0, [0, 0, 0], Some([90, 90, 100]));
            frame(&mut img, Rect { x0: 31, y0: 31, x1: 349, y1: 219 }, t);
            frame(&mut img, Rect { x0: 420, y0: 40, x1: 640, y1: 200 }, t);
            let card = if hover { [60, 64, 76] } else { [44, 48, 58] };
            rounded(&mut img, Rect { x0: 680, y0: 40, x1: 880, y1: 260 }, 12.0, card, Some([100, 104, 116]));
            if cursor {
                for y in 300..322 {
                    for x in 100..(100 + (y - 300) * 2 / 3).max(101) {
                        put(&mut img, x, y, [250, 250, 250]);
                    }
                }
            }
            img
        };
        let (before, now) = (scene(0.0, true, true), scene(1.5, false, false));
        let still = detect(&now).0;
        assert!(!still.iter().any(|a| a.kind == Kind::Image), "no motion, no pictures: {still:?}");
        let (areas, _) = detect_with(&now, Some(&before));
        assert!(find(&areas, Kind::Image, Rect { x0: 30, y0: 30, x1: 350, y1: 220 }, 2), "{areas:?}");
        assert!(find(&areas, Kind::Image, Rect { x0: 420, y0: 40, x1: 640, y1: 200 }, 3), "{areas:?}");
        assert!(!areas.iter().any(|a| a.kind == Kind::Image && (a.r.x0 >= 660 || a.r.y0 >= 280)), "{areas:?}");
    }

    #[test]
    fn text_and_gradients_are_not_areas() {
        let mut img = canvas(640, 400, BG);
        // Text: rows of short strokes, letter-sized, on the background
        for line in 0..8 {
            let y = 30 + line * 22;
            for x in (20..600).step_by(9) {
                if (x / 9 + line) % 7 == 0 {
                    continue;
                }
                for dy in 0..12 {
                    put(&mut img, x + (dy % 3), y + dy, [220, 220, 220]);
                }
                for dx in 0..6 {
                    put(&mut img, x + dx, y + 11, [220, 220, 220]);
                }
            }
        }
        // A smooth blurred-looking gradient below
        for y in 220..400 {
            for x in 0..640 {
                let v = 30 + (x / 16) as u8 + (y / 30) as u8;
                put(&mut img, x, y, [v, v / 2 + 10, v + 5]);
            }
        }
        let (areas, _) = detect(&img);
        assert!(areas.is_empty(), "{areas:?}");
    }

    #[test]
    fn a_weak_cover_in_a_row_is_one_picture() {
        // A dark photo on a dark page, split by a plain column (two photos
        // in one cover): in a row of covers of its size, it is one picture
        let mut img = canvas(1000, 260, BG);
        let mut s = 99u32;
        for i in 0..5 {
            let r = Rect { x0: 20 + i * 190, y0: 40, x1: 190 + i * 190, y1: 210 };
            if i != 2 {
                photo(&mut img, r, i as u32 + 1);
                continue;
            }
            for y in r.y0..r.y1 {
                for x in r.x0..r.x1 {
                    if (x - r.x0).abs_diff(85) < 6 {
                        continue;
                    }
                    s ^= s << 13;
                    s ^= s >> 17;
                    s ^= s << 5;
                    let n = (s % 14) as u8;
                    put(&mut img, x, y, [BG[0] + n, BG[1] + n / 2, BG[2] + n]);
                }
            }
        }
        let (areas, _) = detect(&img);
        let slot = Rect { x0: 400, y0: 40, x1: 570, y1: 210 };
        assert!(find(&areas, Kind::Image, slot, 4), "{areas:?}");
        assert!(!areas.iter().any(|a| a.kind == Kind::Image && slot.holds(&a.r, 0) && !a.r.near(&slot, 4)), "{areas:?}");
    }

    #[test]
    fn a_flat_drawing_in_a_grid_hole_is_a_picture() {
        // 4 x 3 photos, one inside three flat bars with page between them:
        // its outline is mostly page, but the grid says it's one
        let mut img = canvas(650, 400, BG);
        for row in 0..3 {
            for col in 0..4 {
                let r = Rect { x0: 30 + col * 150, y0: 30 + row * 120, x1: 150 + col * 150, y1: 120 + row * 120 };
                if (row, col) != (1, 1) {
                    photo(&mut img, r, (row * 4 + col) as u32 + 1);
                    continue;
                }
                for (k, c) in [[200, 60, 60], [60, 200, 60], [60, 60, 200]].iter().enumerate() {
                    for y in r.y0..r.y1 {
                        for x in r.x0 + 10 + k * 40..r.x0 + 30 + k * 40 {
                            put(&mut img, x, y, *c);
                        }
                    }
                }
            }
        }
        let (areas, _) = detect(&img);
        assert!(find(&areas, Kind::Image, Rect { x0: 180, y0: 150, x1: 300, y1: 240 }, 4), "{areas:?}");
    }

    #[test]
    fn a_scrollbar_line_beside_a_side_makes_no_second_box() {
        // A pane with a line 6 px in from its right side (a scrollbar's
        // track): one box, not one per line
        let mut img = canvas(400, 300, BG);
        let pane = Rect { x0: 40, y0: 40, x1: 360, y1: 260 };
        rounded(&mut img, pane, 0.0, [30, 30, 34], Some([90, 90, 96]));
        for y in pane.y0..pane.y1 {
            put(&mut img, 353, y, [90, 90, 96]);
        }
        let (areas, _) = detect(&img);
        let n = areas.iter().filter(|a| a.kind == Kind::Box && a.r.x0.abs_diff(40) <= 2 && a.r.y0.abs_diff(40) <= 2 && a.r.y1.abs_diff(260) <= 2).count();
        assert_eq!(n, 1, "{areas:?}");
    }

    #[test]
    fn a_photo_keeps_its_plain_sky() {
        // The top of the photo is plain sky: the picture still runs to its
        // own top edge, not to where the detail starts
        let mut img = canvas(500, 300, BG);
        let r = Rect { x0: 100, y0: 60, x1: 400, y1: 210 };
        photo(&mut img, r, 5);
        for y in r.y0..r.y0 + 30 {
            for x in r.x0..r.x1 {
                put(&mut img, x, y, [150, 170, 200]);
            }
        }
        let (areas, _) = detect(&img);
        assert!(find(&areas, Kind::Image, r, 2), "{areas:?}");
    }
}
