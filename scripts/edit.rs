//! qss-edit: draw the overlay's annotations (arrows, boxes) into a screenshot.
//!
//! The overlay lets the user draw on the selected area before the capture.
//! It keeps the list of shapes (and undo/redo); after the capture (and the
//! upscale step) the pipeline runs this once to burn them into the PNG, so
//! they come out sharp at the image's own size.
//!
//! Usage: qss-edit IMAGE.png JSON
//!   JSON: {"w": W, "h": H, "ops": [OP, ...]}  ("-" = read it from stdin)
//!     w, h   size of the selected area in overlay (logical) pixels; the
//!            image may be bigger (scaled monitor, upscale), so every
//!            coordinate and width is scaled by image size / (w, h)
//!     OP     {"t": "arrow", "x1", "y1", "x2", "y2", "c": "#rrggbb[aa]", "s": width,
//!             "r": rounded head (bool), "o": open head, two lines (bool)}
//!            {"t": "rect",  "x", "y", "w", "h", "c", "s",
//!             "r": corner radius, "f": "fill" | "blur" (absent = outline),
//!             "b": blur strength in pixels}
//!            {"t": "line", "x1", "y1", "x2", "y2", "c", "s", "r": round ends (bool)}
//!             flat ends unless r
//!            {"t": "text", "x", "y", "w", "h", "text", "c", "size", "bl", "lh",
//!             "px", "py", "bc", "r"}
//!             text (lines split by \n) in the bold face of the document's
//!             "font" family (fontconfig name), `size`
//!             px per em (default family: Atkinson Hyperlegible Next). x, y, w, h is its box as the overlay measured it;
//!             the first line's baseline is bl below the box's top + py,
//!             lines are lh apart and start px in from the left. "bc": a
//!             background box colour (left out = none), r its corner radius
//!            {"t": "brush", "p": [x0, y0, x1, y1, ...], "c", "s", "r"?}
//!             a freehand stroke through the points (smoothed, see brush_path);
//!             round ends and joins with r, else flat ends and bevel joins
//!            {"t": "erase", "p": [x0, y0, ...], "s": size, "shape": "circle" | "box"}
//!             pixel eraser: clears the shapes before it (not the
//!             screenshot) along the points, round tip s across or a square
//!             one s wide (see square_sweep)
//!            coordinates relative to the area's top-left corner; r, o, f
//!            and b may be left out
//! A blur box blurs the screenshot itself (not the shapes under it, which it
//! covers), like the overlay's preview.
//! The image is replaced in place (written to a temp file, then renamed).
//!
//! Usage: qss-edit --corners IMAGE.png RADIUS
//!   Cut the image's corners to a transparent rounded shape. RADIUS is in
//!   image pixels, or "N%" of the short side; at most half the short side.
//!   Prints the fill that contrasts with the image next to the corners,
//!   #000000 or #ffffff, for file types without transparency.
//!
//! Exit codes: 0 ok, 1 cannot read/draw/write, 2 bad arguments or JSON.
//!
//! The shapes must look like the overlay's preview (components/EditLayer.qml):
//! keep `arrow_geometry` in step with `arrowGeometry` there.

use ab_glyph::{Font, FontVec, PxScale, ScaleFont, VariableFont, point};
use serde_json::Value;
use std::process::ExitCode;
use tiny_skia::{
    BlendMode, Color, FillRule, IntRect, LineCap, LineJoin, Mask, Paint, Path, PathBuilder, Pixmap,
    PixmapPaint, PremultipliedColorU8, Stroke, Transform,
};

/// Same default as [edit] font in config.toml
const DEFAULT_FONT: &str = "Atkinson Hyperlegible Next";

const USAGE: &str = "usage: qss-edit IMAGE.png JSON  (JSON or - for stdin)\n       qss-edit --corners IMAGE.png RADIUS  (pixels or N%)";

#[derive(Debug, Clone, Copy, PartialEq)]
enum BoxStyle {
    Outline,
    Fill,
    Blur,
}

#[derive(Debug, Clone, PartialEq)]
enum Op {
    Arrow { x1: f32, y1: f32, x2: f32, y2: f32, color: Color, width: f32, round: bool, open: bool },
    Rect { x: f32, y: f32, w: f32, h: f32, color: Color, width: f32, radius: f32, style: BoxStyle, blur: f32 },
    /// Ellipse in the box x, y, w, h (any corner order), outline or filled
    Ellipse { x: f32, y: f32, w: f32, h: f32, color: Color, width: f32, fill: bool },
    Line { x1: f32, y1: f32, x2: f32, y2: f32, color: Color, width: f32, round: bool },
    Brush { pts: Vec<Pt>, color: Color, width: f32, round: bool },
    Text(TextOp),
    /// Numbered marker: a filled circle (centre x, y, diameter d) with
    /// `n` in `text_color`, `size` px per em, centred by the digits' ink
    Marker { x: f32, y: f32, d: f32, n: u32, color: Color, text_color: Color, size: f32 },
    /// Pixel eraser: clears the shapes drawn before it (never the
    /// screenshot) along the points, with a round tip `size` across or a
    /// square one `size` wide
    Erase { pts: Vec<Pt>, size: f32, square: bool },
}

#[derive(Debug, Clone, PartialEq)]
struct TextOp {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    text: String,
    color: Color,
    size: f32,
    baseline: f32,
    line_height: f32,
    pad_x: f32,
    pad_y: f32,
    background: Option<Color>,
    radius: f32,
}

#[derive(Debug)]
struct Doc {
    w: f32,
    h: f32,
    // fontconfig family for text (DEFAULT_FONT when left out)
    font: String,
    ops: Vec<Op>,
}

/// "#rrggbb" or "#rrggbbaa" (alpha last, like config.toml).
fn parse_color(s: &str) -> Option<Color> {
    let hex = s.strip_prefix('#')?;
    if !(hex.len() == 6 || hex.len() == 8) || !hex.is_ascii() {
        return None;
    }
    let byte = |i: usize| u8::from_str_radix(&hex[i..i + 2], 16).ok();
    let a = if hex.len() == 8 { byte(6)? } else { 255 };
    Some(Color::from_rgba8(byte(0)?, byte(2)?, byte(4)?, a))
}

fn num(v: &Value, key: &str) -> Result<f32, String> {
    v.get(key)
        .and_then(Value::as_f64)
        .filter(|n| n.is_finite())
        .map(|n| n as f32)
        .ok_or_else(|| format!("missing or bad number \"{key}\""))
}

/// An optional number (0 when left out).
fn opt_num(v: &Value, key: &str) -> Result<f32, String> {
    match v.get(key) {
        None | Some(Value::Null) => Ok(0.0),
        Some(_) => num(v, key),
    }
}

/// An optional flag: true, or a number other than 0.
fn opt_bool(v: &Value, key: &str) -> bool {
    match v.get(key) {
        Some(Value::Bool(b)) => *b,
        Some(Value::Number(n)) => n.as_f64().is_some_and(|n| n != 0.0),
        _ => false,
    }
}

fn parse_doc(text: &str) -> Result<Doc, String> {
    let v: Value = serde_json::from_str(text).map_err(|e| format!("bad JSON: {e}"))?;
    let w = num(&v, "w")?;
    let h = num(&v, "h")?;
    if w <= 0.0 || h <= 0.0 {
        return Err("w and h must be above 0".into());
    }
    let mut ops = Vec::new();
    for op in v.get("ops").and_then(Value::as_array).ok_or("missing \"ops\" array")? {
        if op.get("t").and_then(Value::as_str) == Some("erase") {
            let nums = points(op)?;
            if nums.is_empty() {
                return Err("\"p\" needs an x, y pair".into());
            }
            ops.push(Op::Erase {
                pts: nums.chunks(2).map(|c| (c[0], c[1])).collect(),
                size: num(op, "s")?.max(1.0),
                square: op.get("shape").and_then(Value::as_str) == Some("box"),
            });
            continue;
        }
        let color = op
            .get("c")
            .and_then(Value::as_str)
            .and_then(parse_color)
            .ok_or("missing or bad colour \"c\"")?;
        // Text has no line width
        let width = if matches!(op.get("t").and_then(Value::as_str), Some("text" | "marker" | "highlight")) { 1.0 } else { num(op, "s")?.max(0.5) };
        ops.push(match op.get("t").and_then(Value::as_str) {
            Some("arrow") => Op::Arrow {
                x1: num(op, "x1")?,
                y1: num(op, "y1")?,
                x2: num(op, "x2")?,
                y2: num(op, "y2")?,
                color,
                width,
                round: opt_bool(op, "r"),
                open: opt_bool(op, "o"),
            },
            Some("rect") => Op::Rect {
                x: num(op, "x")?,
                y: num(op, "y")?,
                w: num(op, "w")?,
                h: num(op, "h")?,
                color,
                width,
                radius: opt_num(op, "r")?.max(0.0),
                style: match op.get("f").and_then(Value::as_str).unwrap_or("") {
                    "" | "outline" => BoxStyle::Outline,
                    "fill" => BoxStyle::Fill,
                    "blur" => BoxStyle::Blur,
                    other => return Err(format!("unknown box style {other:?}")),
                },
                blur: opt_num(op, "b")?.max(0.0),
            },
            // A highlight is a filled box in a translucent colour
            Some("highlight") => Op::Rect {
                x: num(op, "x")?,
                y: num(op, "y")?,
                w: num(op, "w")?,
                h: num(op, "h")?,
                color,
                width,
                radius: opt_num(op, "r")?.max(0.0),
                style: BoxStyle::Fill,
                blur: 0.0,
            },
            Some("ellipse") => Op::Ellipse {
                x: num(op, "x")?,
                y: num(op, "y")?,
                w: num(op, "w")?,
                h: num(op, "h")?,
                color,
                width,
                fill: match op.get("f").and_then(Value::as_str).unwrap_or("") {
                    "" | "outline" => false,
                    "fill" => true,
                    other => return Err(format!("unknown circle style {other:?}")),
                },
            },
            Some("line") => Op::Line {
                x1: num(op, "x1")?,
                y1: num(op, "y1")?,
                x2: num(op, "x2")?,
                y2: num(op, "y2")?,
                color,
                width,
                round: opt_bool(op, "r"),
            },
            Some("text") => Op::Text(TextOp {
                x: num(op, "x")?,
                y: num(op, "y")?,
                w: num(op, "w")?,
                h: num(op, "h")?,
                text: op.get("text").and_then(Value::as_str).ok_or("missing text")?.to_string(),
                color,
                size: num(op, "size")?.max(1.0),
                baseline: num(op, "bl")?,
                line_height: num(op, "lh")?,
                pad_x: opt_num(op, "px")?,
                pad_y: opt_num(op, "py")?,
                background: match op.get("bc") {
                    None | Some(Value::Null) => None,
                    Some(v) => Some(v.as_str().and_then(parse_color).ok_or("bad colour \"bc\"")?),
                },
                radius: opt_num(op, "r")?.max(0.0),
            }),
            Some("marker") => Op::Marker {
                x: num(op, "x")?,
                y: num(op, "y")?,
                d: num(op, "d")?.max(1.0),
                n: op.get("n").and_then(Value::as_u64).and_then(|n| u32::try_from(n).ok()).ok_or("missing or bad number \"n\"")?,
                color,
                text_color: op.get("tc").and_then(Value::as_str).and_then(parse_color).ok_or("missing or bad colour \"tc\"")?,
                size: num(op, "size")?.max(1.0),
            },
            Some("brush") => {
                let nums = points(op)?;
                if nums.len() < 4 {
                    return Err("\"p\" needs two or more x, y pairs".into());
                }
                Op::Brush { pts: nums.chunks(2).map(|c| (c[0], c[1])).collect(), color, width, round: opt_bool(op, "r") }
            }
            other => return Err(format!("unknown shape {other:?}")),
        });
    }
    let font = v.get("font").and_then(Value::as_str).filter(|f| !f.is_empty()).unwrap_or(DEFAULT_FONT).to_string();
    Ok(Doc { w, h, font, ops })
}

/// A shape's "p" array: x, y pairs, flattened
fn points(op: &Value) -> Result<Vec<f32>, String> {
    let nums = op
        .get("p")
        .and_then(Value::as_array)
        .ok_or("missing \"p\" array")?
        .iter()
        .map(|n| n.as_f64().filter(|n| n.is_finite()).map(|n| n as f32))
        .collect::<Option<Vec<f32>>>()
        .ok_or("bad number in \"p\"")?;
    if nums.len() % 2 != 0 {
        return Err("\"p\" needs x, y pairs".into());
    }
    Ok(nums)
}

/// Convex hull (counter-clockwise, monotone chain)
fn hull(mut pts: Vec<Pt>) -> Vec<Pt> {
    pts.sort_by(|a, b| a.0.total_cmp(&b.0).then(a.1.total_cmp(&b.1)));
    pts.dedup();
    if pts.len() < 3 {
        return pts;
    }
    let cross = |o: Pt, a: Pt, b: Pt| (a.0 - o.0) * (b.1 - o.1) - (a.1 - o.1) * (b.0 - o.0);
    let mut out: Vec<Pt> = Vec::new();
    for pass in 0..2 {
        let start = out.len();
        let it: Box<dyn Iterator<Item = &Pt>> = if pass == 0 { Box::new(pts.iter()) } else { Box::new(pts.iter().rev()) };
        for &p in it {
            while out.len() >= start + 2 && cross(out[out.len() - 2], out[out.len() - 1], p) <= 0.0 {
                out.pop();
            }
            out.push(p);
        }
        out.pop();
    }
    out
}

/// A square eraser's sweep: for each step between points, the hull of the
/// square (half side `h`, upright) at both ends; one square for one point.
/// Same as `squareSweep` in EditLayer.qml.
fn square_sweep(pts: &[Pt], h: f32) -> Option<Path> {
    let corners = |p: Pt| [(p.0 - h, p.1 - h), (p.0 + h, p.1 - h), (p.0 + h, p.1 + h), (p.0 - h, p.1 + h)];
    let mut pb = PathBuilder::new();
    let mut add = |poly: Vec<Pt>| {
        if let Some((first, rest)) = poly.split_first() {
            pb.move_to(first.0, first.1);
            for p in rest {
                pb.line_to(p.0, p.1);
            }
            pb.close();
        }
    };
    if pts.len() == 1 {
        add(corners(pts[0]).to_vec());
    }
    for w in pts.windows(2) {
        let mut v = corners(w[0]).to_vec();
        v.extend(corners(w[1]));
        add(hull(v));
    }
    pb.finish()
}

/// Arrow parts: the shaft (start, end) and the head triangle (tip, left,
/// right). The head is 4 x width + 8 long, at most 60 % of the arrow, and as
/// wide as it is long. The shaft stops inside the head, so its flat end
/// never shows past the head's sides.
type Pt = (f32, f32);
fn arrow_geometry(x1: f32, y1: f32, x2: f32, y2: f32, width: f32) -> Option<([Pt; 2], [Pt; 3])> {
    let (dx, dy) = (x2 - x1, y2 - y1);
    let len = dx.hypot(dy);
    if len < 1.0 {
        return None;
    }
    let (ux, uy) = (dx / len, dy / len);
    let head = (width * 4.0 + 8.0).min(len * 0.6);
    let half = head * 0.5;
    let (bx, by) = (x2 - ux * head, y2 - uy * head);
    let (nx, ny) = (-uy, ux);
    let shaft_end = (x2 - ux * head * 0.7, y2 - uy * head * 0.7);
    Some((
        [(x1, y1), shaft_end],
        [(x2, y2), (bx + nx * half, by + ny * half), (bx - nx * half, by - ny * half)],
    ))
}

/// An open arrow head: two arms from the tip, 3 x width + 8 long along
/// the arrow (at most half of it), at 37 degrees either side (tan = 0.75).
/// The tip is set back so the stroke's outer edge ends at (x2, y2), like a
/// filled head's point. Rounded, the tip is a curve cut a fifth of an arm
/// along each one. Returns the arms' ends and the tip (left, tip, right),
/// the cut (0 = sharp) and where the shaft stops (the curve's middle).
/// Same as `openHead` in EditLayer.qml.
fn open_head(x1: f32, y1: f32, x2: f32, y2: f32, width: f32, round: bool) -> Option<([Pt; 3], f32, Pt)> {
    let (dx, dy) = (x2 - x1, y2 - y1);
    let len = dx.hypot(dy);
    if len < 1.0 {
        return None;
    }
    let (ux, uy) = (dx / len, dy / len);
    let (nx, ny) = (-uy, ux);
    let (cos, sin) = (0.8, 0.6);
    let head = (width * 3.0 + 8.0).min(len * 0.5);
    let arm = head / cos;
    let cut = if round { arm * 0.2 } else { 0.0 };
    // Round: the curve's middle sits w/2 behind the end (the round cap
    // reaches it), and the curve's middle is cut * cos / 2 behind the tip.
    // Sharp: a miter reaches w / (2 sin) past the tip.
    let back = if round { width / 2.0 - cut * cos / 2.0 } else { width / (2.0 * sin) };
    let tip = (x2 - ux * back, y2 - uy * back);
    let side = |s: f32| (tip.0 - ux * head + nx * s * head * 0.75, tip.1 - uy * head + ny * s * head * 0.75);
    let mid = cut * cos / 2.0;
    Some(([side(1.0), tip, side(-1.0)], cut, (tip.0 - ux * mid, tip.1 - uy * mid)))
}

/// The open head's path: left arm, the tip (a quadratic curve when cut),
/// right arm.
fn open_head_path(pts: &[Pt; 3], cut: f32) -> Option<Path> {
    let [l, v, r] = *pts;
    let mut pb = PathBuilder::new();
    pb.move_to(l.0, l.1);
    if cut > 0.0 {
        let toward = |o: Pt| {
            let d = (o.0 - v.0).hypot(o.1 - v.1);
            if d > 0.0 { (v.0 + (o.0 - v.0) * cut / d, v.1 + (o.1 - v.1) * cut / d) } else { v }
        };
        let (a, b) = (toward(l), toward(r));
        pb.line_to(a.0, a.1);
        pb.quad_to(v.0, v.1, b.0, b.1);
    } else {
        pb.line_to(v.0, v.1);
    }
    pb.line_to(r.0, r.1);
    pb.finish()
}

/// A polygon with its corners rounded off: each corner is cut `cut` along
/// both of its edges (at most half of either edge) and joined with a
/// quadratic curve through the corner. Same as `roundedPath` in
/// EditLayer.qml, which draws the preview with it.
fn rounded_polygon(pts: &[Pt], cut: f32) -> Option<Path> {
    let n = pts.len();
    let corner = |i: usize| {
        let v = pts[i];
        let (p, q) = (pts[(i + n - 1) % n], pts[(i + 1) % n]);
        let toward = |o: Pt| {
            let len = (o.0 - v.0).hypot(o.1 - v.1);
            let c = cut.min(len / 2.0);
            if len > 0.0 { (v.0 + (o.0 - v.0) * c / len, v.1 + (o.1 - v.1) * c / len) } else { v }
        };
        (toward(p), v, toward(q))
    };
    let mut pb = PathBuilder::new();
    let (_, _, start) = corner(0);
    pb.move_to(start.0, start.1);
    for i in (1..n).chain([0]) {
        let (a, v, b) = corner(i);
        pb.line_to(a.0, a.1);
        pb.quad_to(v.0, v.1, b.0, b.1);
    }
    pb.close();
    pb.finish()
}

/// A freehand stroke: straight to the first midpoint, then a quadratic
/// curve through each point to the next midpoint, straight to the last
/// point. Same as `brushPath` in EditLayer.qml.
fn brush_path(pts: &[Pt]) -> Option<Path> {
    let n = pts.len();
    if n < 2 {
        return None;
    }
    let mid = |a: Pt, b: Pt| ((a.0 + b.0) / 2.0, (a.1 + b.1) / 2.0);
    let mut pb = PathBuilder::new();
    pb.move_to(pts[0].0, pts[0].1);
    for i in 1..n - 1 {
        let m = mid(pts[i], pts[i + 1]);
        pb.quad_to(pts[i].0, pts[i].1, m.0, m.1);
    }
    pb.line_to(pts[n - 1].0, pts[n - 1].1);
    pb.finish()
}

fn polygon(pts: &[Pt]) -> Option<Path> {
    let mut pb = PathBuilder::new();
    pb.move_to(pts[0].0, pts[0].1);
    for p in &pts[1..] {
        pb.line_to(p.0, p.1);
    }
    pb.close();
    pb.finish()
}

/// How far a rounded arrow head's corners are cut: a fifth of its length.
fn head_cut(tip: Pt, left: Pt, right: Pt) -> f32 {
    let base = ((left.0 + right.0) / 2.0, (left.1 + right.1) / 2.0);
    (tip.0 - base.0).hypot(tip.1 - base.1) * 0.2
}

/// Box blur of `p` with radius `r`, three passes each way (close to a
/// Gaussian). Works on premultiplied pixels; edges repeat the last pixel.
fn box_blur(p: &mut Pixmap, r: usize) {
    if r == 0 {
        return;
    }
    let (w, h) = (p.width() as usize, p.height() as usize);
    let data = p.data_mut();
    let mut line = Vec::new();
    for _ in 0..3 {
        for (len, count, step, stride) in [(w, h, 4, w * 4), (h, w, w * 4, 4)] {
            for k in 0..count {
                let base = k * stride;
                for c in 0..4 {
                    line.clear();
                    line.extend((0..len).map(|i| data[base + i * step + c] as u32));
                    let at = |i: isize| line[i.clamp(0, len as isize - 1) as usize];
                    let mut sum: u32 = (-(r as isize)..=r as isize).map(at).sum();
                    let div = (2 * r + 1) as u32;
                    for i in 0..len {
                        data[base + i * step + c] = ((sum + div / 2) / div) as u8;
                        sum += at(i as isize + r as isize + 1);
                        sum -= at(i as isize - r as isize);
                    }
                }
            }
        }
    }
}

fn paint(color: Color) -> Paint<'static> {
    let mut p = Paint::default();
    p.set_color(color);
    p.anti_alias = true;
    p
}

/// The bold face fontconfig picks for `family`, as Qt does for the
/// overlay's preview.
fn find_font(family: &str) -> Result<FontVec, String> {
    let out = std::process::Command::new("fc-match")
        .args(["-f", "%{file}\n%{index}", &format!("{family}:weight=bold")])
        .output()
        .map_err(|e| format!("cannot run fc-match: {e}"))?;
    let text = String::from_utf8_lossy(&out.stdout);
    let mut lines = text.lines();
    let file = lines.next().filter(|f| !f.is_empty()).ok_or_else(|| format!("no font for {family:?}"))?;
    // fontconfig puts a variable font's named instance in the high bits
    let index: u32 = lines.next().and_then(|i| i.trim().parse().ok()).unwrap_or(0);
    let data = std::fs::read(file).map_err(|e| format!("cannot read {file}: {e}"))?;
    let mut font = FontVec::try_from_vec_and_index(data, index & 0xffff).map_err(|e| format!("bad font {file}: {e}"))?;
    // A variable font: its bold, like Qt asks for (no-op on static fonts)
    font.set_variation(b"wght", 700.0);
    Ok(font)
}

/// Draw one text op (already scaled to the image). `size` is pixels per
/// em, like Qt's pixelSize.
fn draw_text(pixmap: &mut Pixmap, font: &FontVec, op: &TextOp) {
    let t = Transform::identity();
    if let Some(bg) = op.background {
        let corners = [(op.x, op.y), (op.x + op.w, op.y), (op.x + op.w, op.y + op.h), (op.x, op.y + op.h)];
        let cut = op.radius.min(op.w / 2.0).min(op.h / 2.0);
        if let Some(path) = rounded_polygon(&corners, cut) {
            pixmap.fill_path(&path, &paint(bg), FillRule::Winding, t, None);
        }
    }
    let em = font.units_per_em().unwrap_or(1000.0);
    let scale = PxScale::from(op.size * font.height_unscaled() / em);
    let scaled = font.as_scaled(scale);
    let (pw, ph) = (pixmap.width() as usize, pixmap.height() as usize);
    let Some(mut mask) = Mask::new(pw as u32, ph as u32) else { return };
    let data = mask.data_mut();
    for (i, line) in op.text.split('\n').enumerate() {
        let baseline = op.y + op.pad_y + op.baseline + i as f32 * op.line_height;
        let mut caret = op.x + op.pad_x;
        let mut prev = None;
        for c in line.chars() {
            let id = font.glyph_id(c);
            if let Some(p) = prev {
                caret += scaled.kern(p, id);
            }
            let glyph = id.with_scale_and_position(scale, point(caret, baseline));
            caret += scaled.h_advance(id);
            prev = Some(id);
            let Some(outlined) = font.outline_glyph(glyph) else { continue };
            let b = outlined.px_bounds();
            outlined.draw(|gx, gy, cov| {
                let (x, y) = (b.min.x as i64 + gx as i64, b.min.y as i64 + gy as i64);
                if x >= 0 && y >= 0 && (x as usize) < pw && (y as usize) < ph {
                    let k = y as usize * pw + x as usize;
                    data[k] = data[k].max((cov.clamp(0.0, 1.0) * 255.0).round() as u8);
                }
            });
        }
    }
    if let Some(rect) = tiny_skia::Rect::from_xywh(0.0, 0.0, pw as f32, ph as f32) {
        pixmap.fill_rect(rect, &paint(op.color), t, Some(&mask));
    }
}

/// Draw a numbered marker (already scaled to the image): the circle, then
/// the number with its ink box centred on the circle's centre, as the
/// overlay does with tightBoundingRect.
fn draw_marker(pixmap: &mut Pixmap, font: &FontVec, (x, y): Pt, d: f32, n: u32, (color, text_color): (Color, Color), size: f32) {
    let t = Transform::identity();
    if let Some(path) = PathBuilder::from_circle(x, y, d / 2.0) {
        pixmap.fill_path(&path, &paint(color), FillRule::Winding, t, None);
    }
    let em = font.units_per_em().unwrap_or(1000.0);
    let scale = PxScale::from(size * font.height_unscaled() / em);
    let scaled = font.as_scaled(scale);
    // Lay the digits out at the origin, find their ink box, then shift
    let mut placed = Vec::new();
    let (mut caret, mut prev) = (0.0, None);
    for c in n.to_string().chars() {
        let id = font.glyph_id(c);
        if let Some(p) = prev {
            caret += scaled.kern(p, id);
        }
        placed.push((id, caret));
        caret += scaled.h_advance(id);
        prev = Some(id);
    }
    let ink = placed
        .iter()
        .filter_map(|&(id, cx)| font.outline(id).map(|o| (o.bounds, cx)))
        .map(|(b, cx)| {
            // Unscaled outline bounds, y up; to pixels, y down
            let k = scaled.scale().y / font.height_unscaled();
            let kx = scaled.scale().x / font.height_unscaled();
            (cx + b.min.x * kx, -b.max.y * k, cx + b.max.x * kx, -b.min.y * k)
        })
        .reduce(|a, b| (a.0.min(b.0), a.1.min(b.1), a.2.max(b.2), a.3.max(b.3)));
    let Some((l, tp, r, b)) = ink else { return };
    let (dx, dy) = (x - (l + r) / 2.0, y - (tp + b) / 2.0);
    let (pw, ph) = (pixmap.width() as usize, pixmap.height() as usize);
    let Some(mut mask) = Mask::new(pw as u32, ph as u32) else { return };
    let data = mask.data_mut();
    for (id, cx) in placed {
        let Some(outlined) = font.outline_glyph(id.with_scale_and_position(scale, point(cx + dx, dy))) else { continue };
        let bb = outlined.px_bounds();
        outlined.draw(|gx, gy, cov| {
            let (px, py) = (bb.min.x as i64 + gx as i64, bb.min.y as i64 + gy as i64);
            if px >= 0 && py >= 0 && (px as usize) < pw && (py as usize) < ph {
                let k = py as usize * pw + px as usize;
                data[k] = data[k].max((cov.clamp(0.0, 1.0) * 255.0).round() as u8);
            }
        });
    }
    if let Some(rect) = tiny_skia::Rect::from_xywh(0.0, 0.0, pw as f32, ph as f32) {
        pixmap.fill_rect(rect, &paint(text_color), t, Some(&mask));
    }
}

/// Draws the shapes on a clear layer laid over the image afterwards, so a
/// pixel eraser clears shapes and never the screenshot.
fn draw(image: &mut Pixmap, doc: &Doc) -> Result<(), String> {
    let sx = image.width() as f32 / doc.w;
    let sy = image.height() as f32 / doc.h;
    // Stroke widths follow the mean scale (equal unless the area was stretched)
    let sw = (sx + sy) / 2.0;
    let t = Transform::identity();
    // Blur boxes blur the screenshot as captured, not the shapes
    let font = if doc.ops.iter().any(|op| matches!(op, Op::Text(_) | Op::Marker { .. })) { Some(find_font(&doc.font)?) } else { None };
    let original = doc
        .ops
        .iter()
        .any(|op| matches!(op, Op::Rect { style: BoxStyle::Blur, .. }))
        .then(|| image.clone());
    let mut layer = Pixmap::new(image.width(), image.height()).ok_or("image too big")?;
    let pixmap = &mut layer;
    for op in &doc.ops {
        match *op {
            Op::Arrow { x1, y1, x2, y2, color, width, round, open } => {
                let w = width * sw;
                let (ax1, ay1, ax2, ay2) = (x1 * sx, y1 * sy, x2 * sx, y2 * sy);
                let Some((shaft, head)) = arrow_geometry(ax1, ay1, ax2, ay2, w) else {
                    continue;
                };
                let [tip, left, right] = head;
                // An open head is two lines: the shaft runs to its tip
                let open_geo = if open { open_head(ax1, ay1, ax2, ay2, w, round) } else { None };
                let end = open_geo.map_or(shaft[1], |g| g.2);
                let mut pb = PathBuilder::new();
                pb.move_to(shaft[0].0, shaft[0].1);
                pb.line_to(end.0, end.1);
                let stroke = Stroke { width: w, line_cap: LineCap::Round, ..Stroke::default() };
                if let Some(path) = pb.finish() {
                    pixmap.stroke_path(&path, &paint(color), &stroke, t, None);
                }
                if let Some((pts, cut, _)) = open_geo {
                    let stroke = if round {
                        Stroke { width: w, line_cap: LineCap::Round, line_join: LineJoin::Round, ..Stroke::default() }
                    } else {
                        Stroke { width: w, line_cap: LineCap::Butt, line_join: LineJoin::Miter, ..Stroke::default() }
                    };
                    if let Some(path) = open_head_path(&pts, cut) {
                        pixmap.stroke_path(&path, &paint(color), &stroke, t, None);
                    }
                } else {
                    let path = if round { rounded_polygon(&head, head_cut(tip, left, right)) } else { polygon(&head) };
                    if let Some(path) = path {
                        pixmap.fill_path(&path, &paint(color), FillRule::Winding, t, None);
                    }
                }
            }
            Op::Ellipse { x, y, w, h, color, width, fill } => {
                let (l, r) = (x.min(x + w) * sx, x.max(x + w) * sx);
                let (tp, b) = (y.min(y + h) * sy, y.max(y + h) * sy);
                let Some(path) = tiny_skia::Rect::from_ltrb(l, tp, r, b).and_then(PathBuilder::from_oval) else {
                    continue;
                };
                if fill {
                    pixmap.fill_path(&path, &paint(color), FillRule::Winding, t, None);
                } else {
                    pixmap.stroke_path(&path, &paint(color), &Stroke { width: width * sw, ..Stroke::default() }, t, None);
                }
            }
            Op::Line { x1, y1, x2, y2, color, width, round } => {
                let mut pb = PathBuilder::new();
                pb.move_to(x1 * sx, y1 * sy);
                pb.line_to(x2 * sx, y2 * sy);
                let cap = if round { LineCap::Round } else { LineCap::Butt };
                let stroke = Stroke { width: width * sw, line_cap: cap, ..Stroke::default() };
                if let Some(path) = pb.finish() {
                    pixmap.stroke_path(&path, &paint(color), &stroke, t, None);
                }
            }
            Op::Text(ref op) => {
                if let Some(font) = &font {
                    let scaled = TextOp {
                        x: op.x * sx,
                        y: op.y * sy,
                        w: op.w * sx,
                        h: op.h * sy,
                        size: op.size * sw,
                        baseline: op.baseline * sy,
                        line_height: op.line_height * sy,
                        pad_x: op.pad_x * sx,
                        pad_y: op.pad_y * sy,
                        radius: op.radius * sw,
                        ..op.clone()
                    };
                    draw_text(pixmap, font, &scaled);
                }
            }
            Op::Marker { x, y, d, n, color, text_color, size } => {
                if let Some(font) = &font {
                    draw_marker(pixmap, font, (x * sx, y * sy), d * sw, n, (color, text_color), size * sw);
                }
            }
            Op::Erase { ref pts, size, square } => {
                let scaled: Vec<Pt> = pts.iter().map(|&(x, y)| (x * sx, y * sy)).collect();
                let size = size * sw;
                // Opaque paint, destination-out: clears what it covers
                let mut clear = Paint { blend_mode: BlendMode::DestinationOut, anti_alias: true, ..Paint::default() };
                clear.set_color(Color::BLACK);
                if square {
                    if let Some(path) = square_sweep(&scaled, size / 2.0) {
                        pixmap.fill_path(&path, &clear, FillRule::Winding, t, None);
                    }
                } else {
                    let mut pb = PathBuilder::new();
                    pb.move_to(scaled[0].0, scaled[0].1);
                    for p in &scaled[1..] {
                        pb.line_to(p.0, p.1);
                    }
                    if scaled.len() == 1 {
                        // A dot: a zero-length line keeps its round caps
                        pb.line_to(scaled[0].0 + 0.01, scaled[0].1);
                    }
                    let stroke = Stroke { width: size, line_cap: LineCap::Round, line_join: LineJoin::Round, ..Stroke::default() };
                    if let Some(path) = pb.finish() {
                        pixmap.stroke_path(&path, &clear, &stroke, t, None);
                    }
                }
            }
            Op::Brush { ref pts, color, width, round } => {
                let scaled: Vec<Pt> = pts.iter().map(|&(x, y)| (x * sx, y * sy)).collect();
                // Bevel, not miter, when flat: Qt and tiny-skia cut miters at different limits
                let (line_cap, line_join) = if round { (LineCap::Round, LineJoin::Round) } else { (LineCap::Butt, LineJoin::Bevel) };
                let stroke = Stroke { width: width * sw, line_cap, line_join, ..Stroke::default() };
                if let Some(path) = brush_path(&scaled) {
                    pixmap.stroke_path(&path, &paint(color), &stroke, t, None);
                }
            }
            Op::Rect { x, y, w, h, color, width, radius, style, blur } => {
                // Any corner order: a box dragged up or left has negative w/h
                let (l, r) = (x.min(x + w) * sx, x.max(x + w) * sx);
                let (tp, b) = (y.min(y + h) * sy, y.max(y + h) * sy);
                if r - l <= 0.0 || b - tp <= 0.0 {
                    continue;
                }
                let corners = [(l, tp), (r, tp), (r, b), (l, b)];
                let Some(path) = rounded_polygon(&corners, radius * sw) else { continue };
                match style {
                    BoxStyle::Outline => {
                        let join = if radius > 0.0 { LineJoin::Round } else { LineJoin::Miter };
                        let stroke = Stroke { width: width * sw, line_join: join, ..Stroke::default() };
                        pixmap.stroke_path(&path, &paint(color), &stroke, t, None);
                    }
                    BoxStyle::Fill => pixmap.fill_path(&path, &paint(color), FillRule::Winding, t, None),
                    BoxStyle::Blur => {
                        let Some(src) = &original else { continue };
                        blur_into(pixmap, src, &path, (l, tp, r, b), blur * sw);
                    }
                }
            }
        }
    }
    image.draw_pixmap(0, 0, layer.as_ref(), &PixmapPaint::default(), t, None);
    Ok(())
}

/// Draw `src` blurred by `strength` pixels into `dst`, inside `path`
/// (whose bounds are `ltrb`). The blur reads pixels around the box too, so
/// its edges don't fade.
fn blur_into(dst: &mut Pixmap, src: &Pixmap, path: &Path, ltrb: (f32, f32, f32, f32), strength: f32) {
    let r = strength.round().max(0.0) as usize;
    let pad = 3 * r as i32 + 1;
    let (l, t, rr, b) = ltrb;
    let Some(rect) = IntRect::from_ltrb(l.floor() as i32 - pad, t.floor() as i32 - pad, rr.ceil() as i32 + pad, b.ceil() as i32 + pad) else {
        return;
    };
    // clone_rect cuts the rectangle to the image
    let Some(mut part) = src.clone_rect(rect) else { return };
    let (px, py) = (rect.x().max(0), rect.y().max(0));
    box_blur(&mut part, r);
    let Some(mut mask) = Mask::new(dst.width(), dst.height()) else { return };
    mask.fill_path(path, FillRule::Winding, true, Transform::identity());
    dst.draw_pixmap(px, py, part.as_ref(), &PixmapPaint::default(), Transform::identity(), Some(&mask));
}

/// "24" (pixels) or "50%" (of the short side), at most half the short side.
fn corner_radius(s: &str, w: u32, h: u32) -> Option<f32> {
    let short = w.min(h) as f32;
    let r = match s.strip_suffix('%') {
        Some(p) => p.parse::<f32>().ok()? * short / 100.0,
        None => s.parse::<f32>().ok()?,
    };
    (r.is_finite() && r >= 0.0).then(|| r.min(short / 2.0))
}

/// Width of the band along the corners' edge that picks the fill
const CORNER_BAND: f32 = 16.0;

/// Make everything outside the rounded corners transparent (anti-aliased).
/// Returns true if black contrasts more than white with what is left next
/// to the corners, all four together.
fn round_corners(p: &mut Pixmap, r: f32) -> bool {
    let (w, h) = (p.width() as usize, p.height() as usize);
    let linear = |c: u8| {
        let c = c as f32 / 255.0;
        if c <= 0.04045 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) }
    };
    let side = r.max(CORNER_BAND).ceil() as usize;
    let (mut sum, mut n) = (0.0f64, 0u32);
    let px = p.pixels_mut();
    for y in 0..side.min(h.div_ceil(2)) {
        for x in 0..side.min(w.div_ceil(2)) {
            let (fx, fy) = (x as f32 + 0.5, y as f32 + 0.5);
            // How far inside the rounded edge the pixel's centre is
            let inside = if fx < r && fy < r { r - (r - fx).hypot(r - fy) } else { fx.min(fy) };
            let cover = (inside + 0.5).clamp(0.0, 1.0);
            // The middle row and column of an odd size mirror onto
            // themselves; they are never partly covered, so that is harmless
            for i in [y * w + x, y * w + w - 1 - x, (h - 1 - y) * w + x, (h - 1 - y) * w + w - 1 - x] {
                let c = px[i];
                if cover >= 1.0 {
                    if inside <= CORNER_BAND && c.alpha() == 255 {
                        sum += (0.2126 * linear(c.red()) + 0.7152 * linear(c.green()) + 0.0722 * linear(c.blue())) as f64;
                        n += 1;
                    }
                    continue;
                }
                let k = |v: u8| (v as f32 * cover).round() as u8;
                px[i] = PremultipliedColorU8::from_rgba(k(c.red()), k(c.green()), k(c.blue()), k(c.alpha())).unwrap();
            }
        }
    }
    // Equal WCAG contrast with black and white: (L + 0.05)^2 = 1.05 * 0.05
    n == 0 || sum / n as f64 > 0.179
}

fn run_corners(image: &str, radius: &str) -> Result<&'static str, (u8, String)> {
    let mut pixmap = load(image)?;
    let r = corner_radius(radius, pixmap.width(), pixmap.height()).ok_or((2, format!("bad radius {radius}")))?;
    let black = round_corners(&mut pixmap, r);
    save(&pixmap, image)?;
    Ok(if black { "#000000" } else { "#ffffff" })
}

fn load(image: &str) -> Result<Pixmap, (u8, String)> {
    Pixmap::load_png(image).map_err(|e| (1, format!("cannot read {image}: {e}")))
}

fn run(image: &str, json: &str) -> Result<(), (u8, String)> {
    let doc = parse_doc(json).map_err(|e| (2, e))?;
    let mut pixmap = load(image)?;
    draw(&mut pixmap, &doc).map_err(|e| (1, e))?;
    save(&pixmap, image)
}

fn save(pixmap: &Pixmap, image: &str) -> Result<(), (u8, String)> {
    let tmp = format!("{image}.edit.tmp");
    pixmap.save_png(&tmp).map_err(|e| (1, format!("cannot write {tmp}: {e}")))?;
    std::fs::rename(&tmp, image).map_err(|e| {
        let _ = std::fs::remove_file(&tmp);
        (1, format!("cannot replace {image}: {e}"))
    })
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if let [flag, image, radius] = args.as_slice()
        && flag == "--corners"
    {
        return match run_corners(image, radius) {
            Ok(fill) => {
                println!("{fill}");
                ExitCode::SUCCESS
            }
            Err((code, msg)) => {
                eprintln!("qss-edit: {msg}");
                ExitCode::from(code)
            }
        };
    }
    let [image, json] = args.as_slice() else {
        eprintln!("{USAGE}");
        return ExitCode::from(2);
    };
    let json = if json == "-" {
        let mut s = String::new();
        if let Err(e) = std::io::Read::read_to_string(&mut std::io::stdin(), &mut s) {
            eprintln!("qss-edit: cannot read stdin: {e}");
            return ExitCode::from(2);
        }
        s
    } else {
        json.clone()
    };
    match run(image, &json) {
        Ok(()) => ExitCode::SUCCESS,
        Err((code, msg)) => {
            eprintln!("qss-edit: {msg}");
            ExitCode::from(code)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn blank(w: u32, h: u32) -> Pixmap {
        let mut p = Pixmap::new(w, h).unwrap();
        p.fill(Color::WHITE);
        p
    }

    fn rgb(p: &Pixmap, x: u32, y: u32) -> (u8, u8, u8) {
        let c = p.pixel(x, y).unwrap().demultiply();
        (c.red(), c.green(), c.blue())
    }

    const RED: (u8, u8, u8) = (255, 0, 0);
    const WHITE: (u8, u8, u8) = (255, 255, 255);

    #[test]
    fn colours() {
        assert_eq!(parse_color("#ff0000"), Some(Color::from_rgba8(255, 0, 0, 255)));
        assert_eq!(parse_color("#00ff0080"), Some(Color::from_rgba8(0, 255, 0, 128)));
        assert_eq!(parse_color("ff0000"), None);
        assert_eq!(parse_color("#ff00"), None);
        assert_eq!(parse_color("#gg0000"), None);
    }

    #[test]
    fn bad_docs() {
        assert!(parse_doc("{").is_err());
        assert!(parse_doc(r#"{"w":0,"h":10,"ops":[]}"#).is_err());
        assert!(parse_doc(r#"{"w":10,"h":10}"#).is_err());
        assert!(parse_doc(r##"{"w":10,"h":10,"ops":[{"t":"blob","c":"#fff000","s":1}]}"##).is_err());
        assert!(parse_doc(r#"{"w":10,"h":10,"ops":[{"t":"rect","x":0,"y":0,"w":1,"h":1,"s":1}]}"#).is_err());
        assert_eq!(parse_doc(r#"{"w":10,"h":10,"ops":[]}"#).unwrap().ops.len(), 0);
    }

    #[test]
    fn open_head_ends_at_the_arrow_end() {
        // Rightward arrow, width 10: head 3 x 10 + 8 = 38 long
        let (pts, cut, shaft) = open_head(0.0, 50.0, 200.0, 50.0, 10.0, true).unwrap();
        // Round: the curve's middle (the shaft's end) is half a width short
        assert!((shaft.0 + 5.0 - 200.0).abs() < 1e-3 && (shaft.1 - 50.0).abs() < 1e-3);
        assert!((cut - 38.0 / 0.8 * 0.2).abs() < 1e-3);
        // Arms 38 back along the arrow, 0.75 x 38 out either side
        assert!((pts[1].0 - pts[0].0 - 38.0).abs() < 1e-3 && (pts[0].1 - 50.0 - 28.5).abs() < 1e-3);
        assert!((pts[2].1 - 50.0 + 28.5).abs() < 1e-3);
        // Sharp: the miter point (w / (2 sin) past the tip) is the end
        let (pts, cut, shaft) = open_head(0.0, 50.0, 200.0, 50.0, 10.0, false).unwrap();
        assert!(cut == 0.0 && (pts[1].0 + 10.0 / 1.2 - 200.0).abs() < 1e-3 && shaft == pts[1]);
        // Short arrow: the head is at most half of it
        let (pts, _, _) = open_head(0.0, 0.0, 20.0, 0.0, 10.0, false).unwrap();
        assert!((pts[1].0 - pts[0].0 - 10.0).abs() < 1e-3);
        assert!(open_head(0.0, 0.0, 0.5, 0.0, 4.0, true).is_none());
    }

    #[test]
    fn rect_outline_only() {
        let mut p = blank(100, 100);
        let doc = parse_doc(r##"{"w":100,"h":100,"ops":[{"t":"rect","x":20,"y":20,"w":60,"h":40,"c":"#ff0000","s":4}]}"##).unwrap();
        draw(&mut p, &doc).unwrap();
        assert_eq!(rgb(&p, 50, 20), RED); // top edge
        assert_eq!(rgb(&p, 20, 40), RED); // left edge
        assert_eq!(rgb(&p, 79, 59), RED); // bottom-right corner
        assert_eq!(rgb(&p, 50, 40), WHITE); // inside stays
        assert_eq!(rgb(&p, 5, 5), WHITE); // outside stays
    }

    #[test]
    fn rect_dragged_backwards() {
        let mut p = blank(100, 100);
        let doc = parse_doc(r##"{"w":100,"h":100,"ops":[{"t":"rect","x":80,"y":60,"w":-60,"h":-40,"c":"#ff0000","s":4}]}"##).unwrap();
        draw(&mut p, &doc).unwrap();
        assert_eq!(rgb(&p, 50, 20), RED);
        assert_eq!(rgb(&p, 50, 40), WHITE);
    }

    #[test]
    fn scaled_to_image() {
        // Area 100x100 on screen, image 200x200 (scaled monitor or upscale)
        let mut p = blank(200, 200);
        let doc = parse_doc(r##"{"w":100,"h":100,"ops":[{"t":"rect","x":20,"y":20,"w":60,"h":40,"c":"#ff0000","s":4}]}"##).unwrap();
        draw(&mut p, &doc).unwrap();
        assert_eq!(rgb(&p, 100, 40), RED);
        assert_eq!(rgb(&p, 100, 37), RED); // width scaled too: 8 px wide
        assert_eq!(rgb(&p, 100, 80), WHITE);
    }

    #[test]
    fn arrow_shaft_and_head() {
        let mut p = blank(200, 100);
        let doc = parse_doc(r##"{"w":200,"h":100,"ops":[{"t":"arrow","x1":20,"y1":50,"x2":180,"y2":50,"c":"#ff0000","s":4}]}"##).unwrap();
        draw(&mut p, &doc).unwrap();
        assert_eq!(rgb(&p, 20, 50), RED); // start (round cap)
        assert_eq!(rgb(&p, 100, 50), RED); // shaft
        assert_eq!(rgb(&p, 100, 45), WHITE); // shaft is thin
        assert_eq!(rgb(&p, 160, 43), RED); // head is wide: 24 long, 24 across
        assert_eq!(rgb(&p, 174, 50), RED); // near the tip
        assert_eq!(rgb(&p, 185, 50), WHITE); // nothing past the tip
    }

    #[test]
    fn tiny_arrow_skipped() {
        assert!(arrow_geometry(5.0, 5.0, 5.2, 5.2, 4.0).is_none());
        let mut p = blank(10, 10);
        let doc = parse_doc(r##"{"w":10,"h":10,"ops":[{"t":"arrow","x1":5,"y1":5,"x2":5.2,"y2":5.2,"c":"#ff0000","s":4}]}"##).unwrap();
        draw(&mut p, &doc).unwrap();
        assert_eq!(rgb(&p, 5, 5), WHITE);
    }

    #[test]
    fn erase_clears_earlier_shapes_only() {
        // A filled red box, a round erase across its middle, then a blue
        // box drawn after it over the same spot
        let doc = r##"{"w":100,"h":100,"ops":[
            {"t":"rect","x":10,"y":10,"w":80,"h":80,"c":"#ff0000","s":2,"f":"fill"},
            {"t":"erase","p":[0,50,100,50],"s":10},
            {"t":"rect","x":70,"y":40,"w":20,"h":20,"c":"#0000ff","s":2,"f":"fill"}]}"##;
        let p = drawn(100, 100, doc);
        assert_eq!(rgb(&p, 30, 50), WHITE); // erased down to the screenshot
        assert_eq!(rgb(&p, 30, 40), RED); // outside the eraser's 10 px
        assert_eq!(rgb(&p, 80, 50), (0, 0, 255)); // drawn after: untouched
        // The screenshot itself is never erased
        let mut img = blank(100, 100);
        img.fill(Color::from_rgba8(0, 255, 0, 255));
        draw(&mut img, &parse_doc(r##"{"w":100,"h":100,"ops":[{"t":"erase","p":[50,50],"s":20}]}"##).unwrap()).unwrap();
        assert_eq!(rgb(&img, 50, 50), (0, 255, 0));
    }

    #[test]
    fn erase_square_tip() {
        let fill = r##"{"t":"rect","x":0,"y":0,"w":100,"h":100,"c":"#ff0000","s":2,"f":"fill"}"##;
        let round = drawn(100, 100, &format!(r#"{{"w":100,"h":100,"ops":[{fill},{{"t":"erase","p":[50,50],"s":20}}]}}"#));
        let square = drawn(100, 100, &format!(r#"{{"w":100,"h":100,"ops":[{fill},{{"t":"erase","p":[50,50],"s":20,"shape":"box"}}]}}"#));
        // The corner of a 20 px square is outside a 20 px circle
        assert_eq!(rgb(&round, 58, 58), RED);
        assert_eq!(rgb(&square, 58, 58), WHITE);
        assert_eq!(rgb(&square, 62, 50), RED);
        // A diagonal sweep of a square covers the hull, not just the ends
        let swept = drawn(100, 100, &format!(r#"{{"w":100,"h":100,"ops":[{fill},{{"t":"erase","p":[20,20,80,80],"s":10,"shape":"box"}}]}}"#));
        assert_eq!(rgb(&swept, 50, 50), WHITE);
        assert_eq!(rgb(&swept, 54, 46), WHITE); // the swept side, past a circle's reach
        assert_eq!(rgb(&swept, 60, 40), RED);
    }

    fn drawn(w: u32, h: u32, json: &str) -> Pixmap {
        let mut p = blank(w, h);
        draw(&mut p, &parse_doc(json).unwrap()).unwrap();
        p
    }

    #[test]
    fn optional_fields() {
        let doc = parse_doc(r##"{"w":10,"h":10,"ops":[{"t":"rect","x":0,"y":0,"w":5,"h":5,"c":"#ff0000","s":1}]}"##).unwrap();
        assert!(matches!(doc.ops[0], Op::Rect { radius: 0.0, style: BoxStyle::Outline, .. }));
        assert!(parse_doc(r##"{"w":10,"h":10,"ops":[{"t":"rect","x":0,"y":0,"w":5,"h":5,"c":"#ff0000","s":1,"f":"glow"}]}"##).is_err());
        let doc = parse_doc(r##"{"w":10,"h":10,"ops":[{"t":"arrow","x1":0,"y1":0,"x2":5,"y2":5,"c":"#ff0000","s":1,"r":true,"o":1}]}"##).unwrap();
        assert!(matches!(doc.ops[0], Op::Arrow { round: true, open: true, .. }));
    }

    #[test]
    fn rect_rounded_corners() {
        let p = drawn(100, 100, r##"{"w":100,"h":100,"ops":[{"t":"rect","x":20,"y":20,"w":60,"h":40,"c":"#ff0000","s":4,"r":12}]}"##);
        assert_eq!(rgb(&p, 20, 20), WHITE); // the corner is cut off
        assert_eq!(rgb(&p, 50, 20), RED); // the edges stay
        assert_eq!(rgb(&p, 20, 40), RED);
        assert_eq!(rgb(&p, 50, 40), WHITE);
    }

    #[test]
    fn rect_filled() {
        let p = drawn(100, 100, r##"{"w":100,"h":100,"ops":[{"t":"rect","x":20,"y":20,"w":60,"h":40,"c":"#ff0000","s":4,"f":"fill"}]}"##);
        assert_eq!(rgb(&p, 50, 40), RED);
        assert_eq!(rgb(&p, 21, 21), RED);
        assert_eq!(rgb(&p, 85, 40), WHITE); // no stroke past the edge
    }

    #[test]
    fn rect_blurred() {
        // Left half black, right half white; blur a box across the edge
        let mut p = blank(100, 40);
        let mut black = Paint::default();
        black.set_color(Color::BLACK);
        p.fill_rect(tiny_skia::Rect::from_xywh(0.0, 0.0, 50.0, 40.0).unwrap(), &black, Transform::identity(), None);
        // A red line the blur must cover (it blurs the screenshot, not shapes)
        let doc = parse_doc(r##"{"w":100,"h":40,"ops":[
            {"t":"arrow","x1":30,"y1":20,"x2":45,"y2":20,"c":"#ff0000","s":2},
            {"t":"rect","x":30,"y":5,"w":40,"h":30,"c":"#ff0000","s":4,"f":"blur","b":4}]}"##)
        .unwrap();
        draw(&mut p, &doc).unwrap();
        let (r, g, _) = rgb(&p, 50, 20);
        assert!(r > 40 && r < 215 && r == g, "edge is grey, got {r}");
        assert_eq!(rgb(&p, 35, 20), (0, 0, 0)); // the line is gone, far side stays black
        assert_eq!(rgb(&p, 50, 2), (255, 255, 255)); // outside the box: sharp
        assert_eq!(rgb(&p, 49, 2), (0, 0, 0));
    }

    #[test]
    fn arrow_open_head() {
        let p = drawn(200, 100, r##"{"w":200,"h":100,"ops":[{"t":"arrow","x1":20,"y1":50,"x2":180,"y2":50,"c":"#ff0000","s":4,"o":true}]}"##);
        assert_eq!(rgb(&p, 100, 50), RED); // shaft
        assert_eq!(rgb(&p, 177, 50), RED); // runs to the tip
        assert_eq!(rgb(&p, 181, 50), WHITE); // the miter point stops at the end
        assert_eq!(rgb(&p, 165, 46), WHITE); // inside the V: no fill
        assert_eq!(rgb(&p, 158, 36), RED); // the upper line, near its end
    }

    #[test]
    fn arrow_round_head() {
        let sharp = drawn(200, 100, r##"{"w":200,"h":100,"ops":[{"t":"arrow","x1":20,"y1":50,"x2":180,"y2":50,"c":"#ff0000","s":4}]}"##);
        let round = drawn(200, 100, r##"{"w":200,"h":100,"ops":[{"t":"arrow","x1":20,"y1":50,"x2":180,"y2":50,"c":"#ff0000","s":4,"r":true}]}"##);
        assert_eq!(rgb(&sharp, 177, 50), RED);
        assert_eq!(rgb(&round, 178, 50), WHITE); // the tip is rounded off
        assert_eq!(rgb(&round, 165, 50), RED); // the head is still there
    }

    #[test]
    fn text_and_background() {
        // Needs a real font (fc-match); the Nix build sandbox has none
        if let Err(e) = find_font(DEFAULT_FONT) {
            eprintln!("skipped: {e}");
            return;
        }
        let doc = r##"{"w":200,"h":60,"ops":[{"t":"text","x":10,"y":10,"w":120,"h":36,"text":"Hi\nHo","c":"#ff0000","size":14,"bl":13,"lh":16,"px":6,"py":3,"bc":"#000000ff","r":6}]}"##;
        let p = drawn(200, 60, doc);
        assert_eq!(rgb(&p, 5, 5), WHITE); // outside the box
        assert_eq!(rgb(&p, 125, 40), (0, 0, 0)); // background, away from the text
        assert_eq!(rgb(&p, 10, 10), WHITE); // rounded corner
        // Some red on each line: first baseline at y 26, second at 42
        let red_in = |y0: u32, y1: u32| (16..60).any(|x| (y0..y1).any(|y| { let (r, g, _) = rgb(&p, x, y); r > 200 && g < 80 }));
        assert!(red_in(16, 27));
        assert!(red_in(32, 43));
        assert!(!red_in(46, 60));
        assert!(parse_doc(r##"{"w":1,"h":1,"ops":[{"t":"text","x":0,"y":0,"w":1,"h":1,"c":"#fff000","size":3,"bl":2,"lh":3}]}"##).is_err());
    }

    #[test]
    fn marker_circle_and_number() {
        if let Err(e) = find_font(DEFAULT_FONT) {
            eprintln!("skipped: {e}");
            return;
        }
        let doc = r##"{"w":100,"h":100,"ops":[{"t":"marker","x":50,"y":50,"d":40,"n":7,"c":"#ff0000","tc":"#ffffff","size":22}]}"##;
        let p = drawn(100, 100, doc);
        assert_eq!(rgb(&p, 50, 33), RED); // inside the circle, above the digit
        assert_eq!(rgb(&p, 50, 75), WHITE); // outside it
        assert_eq!(rgb(&p, 25, 25), WHITE); // the circle's corner is cut
        // The digit is white ink near the centre
        assert!((40..60).any(|x| (40..60).any(|y| rgb(&p, x, y) == WHITE)));
        assert!(parse_doc(r##"{"w":1,"h":1,"ops":[{"t":"marker","x":0,"y":0,"d":4,"c":"#ff0000","tc":"#fff","size":3}]}"##).is_err());
    }

    #[test]
    fn highlight_is_translucent() {
        let p = drawn(40, 40, r##"{"w":40,"h":40,"ops":[{"t":"highlight","x":10,"y":10,"w":20,"h":10,"c":"#ff000066"}]}"##);
        let (r, g, b) = rgb(&p, 20, 15);
        // 40 % red over white
        assert!(r == 255 && (150..=156).contains(&g) && g == b, "{:?}", (r, g, b));
        assert_eq!(rgb(&p, 20, 25), WHITE);
    }

    #[test]
    fn ellipse_outline_and_fill() {
        let p = drawn(100, 60, r##"{"w":100,"h":60,"ops":[{"t":"ellipse","x":90,"y":50,"w":-80,"h":-40,"c":"#ff0000","s":4}]}"##);
        assert_eq!(rgb(&p, 10, 30), RED); // left edge, dragged backwards
        assert_eq!(rgb(&p, 50, 30), WHITE); // hollow
        assert_eq!(rgb(&p, 12, 12), WHITE); // the box's corner is outside
        let p = drawn(100, 60, r##"{"w":100,"h":60,"ops":[{"t":"ellipse","x":10,"y":10,"w":80,"h":40,"c":"#ff0000","s":4,"f":"fill"}]}"##);
        assert_eq!(rgb(&p, 50, 30), RED);
        assert!(parse_doc(r##"{"w":1,"h":1,"ops":[{"t":"ellipse","x":0,"y":0,"w":1,"h":1,"c":"#ff0000","s":1,"f":"blur"}]}"##).is_err());
    }

    #[test]
    fn line_ends() {
        let flat = drawn(100, 40, r##"{"w":100,"h":40,"ops":[{"t":"line","x1":20,"y1":20,"x2":80,"y2":20,"c":"#ff0000","s":8}]}"##);
        let round = drawn(100, 40, r##"{"w":100,"h":40,"ops":[{"t":"line","x1":20,"y1":20,"x2":80,"y2":20,"c":"#ff0000","s":8,"r":true}]}"##);
        assert_eq!(rgb(&flat, 50, 20), RED);
        assert_eq!(rgb(&flat, 50, 17), RED); // 8 px wide
        assert_eq!(rgb(&flat, 50, 12), WHITE);
        assert_eq!(rgb(&flat, 17, 20), WHITE); // flat: stops at the end
        assert_eq!(rgb(&flat, 82, 20), WHITE);
        assert_eq!(rgb(&round, 17, 20), RED); // round: a cap past the end
        assert_eq!(rgb(&round, 82, 20), RED);
        assert_eq!(rgb(&round, 16, 16), WHITE); // but not square
    }

    #[test]
    fn brush_stroke() {
        assert!(parse_doc(r##"{"w":10,"h":10,"ops":[{"t":"brush","p":[1,2],"c":"#ff0000","s":2}]}"##).is_err());
        assert!(parse_doc(r##"{"w":10,"h":10,"ops":[{"t":"brush","p":[1,2,3],"c":"#ff0000","s":2}]}"##).is_err());
        assert!(parse_doc(r##"{"w":10,"h":10,"ops":[{"t":"brush","p":[1,2,"x",4],"c":"#ff0000","s":2}]}"##).is_err());
        // An L: along the top, then down the right side
        let p = drawn(100, 100, r##"{"w":100,"h":100,"ops":[{"t":"brush","p":[10,20,50,20,90,20,90,50,90,80],"c":"#ff0000","s":4,"r":true}]}"##);
        assert_eq!(rgb(&p, 10, 20), RED); // starts at the first point
        assert_eq!(rgb(&p, 30, 20), RED);
        assert_eq!(rgb(&p, 90, 80), RED); // ends at the last point
        assert_eq!(rgb(&p, 90, 60), RED);
        assert_eq!(rgb(&p, 90, 21), WHITE); // the corner is cut by the curve
        assert_eq!(rgb(&p, 50, 50), WHITE);
        assert_eq!(rgb(&p, 9, 20), RED); // round cap past the first point
        // Flat ends without r: nothing past the first or last point
        let flat = drawn(100, 100, r##"{"w":100,"h":100,"ops":[{"t":"brush","p":[10,20,50,20,90,20],"c":"#ff0000","s":4}]}"##);
        assert_eq!(rgb(&flat, 30, 20), RED);
        assert_eq!(rgb(&flat, 9, 20), WHITE);
        assert_eq!(rgb(&flat, 90, 20), WHITE);
    }

    #[test]
    fn corners_cut_to_shape() {
        assert_eq!(corner_radius("24", 100, 60), Some(24.0));
        assert_eq!(corner_radius("50%", 100, 60), Some(30.0));
        assert_eq!(corner_radius("900", 100, 60), Some(30.0)); // capped
        for bad in ["", "%", "-1", "nan", "inf", "a"] {
            assert_eq!(corner_radius(bad, 100, 60), None, "{bad}");
        }
        let alpha = |p: &Pixmap, x, y| p.pixel(x, y).unwrap().alpha();
        for (w, h) in [(100, 60), (101, 101), (1, 1), (3, 50)] {
            let mut p = blank(w, h);
            round_corners(&mut p, w.min(h) as f32 / 2.0);
            assert_eq!(alpha(&p, w / 2, 0), 255, "{w}x{h}");
            assert_eq!(alpha(&p, w / 2, h / 2), 255, "{w}x{h}");
            for (x, y) in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)] {
                assert_eq!(alpha(&p, x, y), alpha(&p, 0, 0), "{w}x{h}");
            }
        }
        // A full circle covers pi/4 of its square
        let mut p = blank(200, 200);
        round_corners(&mut p, 100.0);
        let area: f32 = p.pixels().iter().map(|c| c.alpha() as f32 / 255.0).sum();
        assert!((area / 40000.0 - std::f32::consts::FRAC_PI_4).abs() < 0.001);
        assert_eq!(alpha(&p, 0, 0), 0);
    }

    #[test]
    fn corners_fill_contrasts() {
        let fill = |outer: Color, inner: Color| {
            let mut p = Pixmap::new(200, 200).unwrap();
            p.fill(outer);
            let rect = tiny_skia::Rect::from_xywh(30.0, 30.0, 140.0, 140.0).unwrap();
            p.fill_rect(rect, &paint(inner), Transform::identity(), None);
            round_corners(&mut p, 10.0)
        };
        assert!(fill(Color::WHITE, Color::WHITE)); // black behind white
        assert!(!fill(Color::BLACK, Color::BLACK));
        // Only what is near the corners counts, not the middle
        assert!(fill(Color::WHITE, Color::BLACK));
        assert!(!fill(Color::BLACK, Color::WHITE));
    }

    #[test]
    fn file_round_trip() {
        let dir = std::env::temp_dir().join(format!("qss-edit-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("a.png");
        let path = path.to_str().unwrap();
        blank(50, 50).save_png(path).unwrap();
        run(path, r##"{"w":50,"h":50,"ops":[{"t":"rect","x":10,"y":10,"w":30,"h":30,"c":"#ff0000","s":2}]}"##).unwrap();
        let p = Pixmap::load_png(path).unwrap();
        assert_eq!(rgb(&p, 25, 10), RED);
        assert!(!std::path::Path::new(&format!("{path}.edit.tmp")).exists());
        assert_eq!(run(path, "nope").unwrap_err().0, 2);
        assert_eq!(run(&format!("{path}.missing"), r#"{"w":1,"h":1,"ops":[]}"#).unwrap_err().0, 1);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
