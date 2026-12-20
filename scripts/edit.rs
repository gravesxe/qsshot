//! hqf-edit: draw the overlay's annotations (arrows, boxes) into a screenshot.
//!
//! The overlay lets the user draw on the selected area before the capture.
//! It keeps the list of shapes (and undo/redo); after the capture (and the
//! upscale step) the pipeline runs this once to burn them into the PNG, so
//! they come out sharp at the image's own size.
//!
//! Usage: hqf-edit IMAGE.png JSON
//!   JSON: {"w": W, "h": H, "ops": [OP, ...]}  ("-" = read it from stdin)
//!     w, h   size of the selected area in overlay (logical) pixels; the
//!            image may be bigger (scaled monitor, upscale), so every
//!            coordinate and width is scaled by image size / (w, h)
//!     OP     {"t": "arrow", "x1", "y1", "x2", "y2", "c": "#rrggbb[aa]", "s": width}
//!            {"t": "rect",  "x", "y", "w", "h", "c", "s"}
//!            coordinates relative to the area's top-left corner
//! The image is replaced in place (written to a temp file, then renamed).
//!
//! Exit codes: 0 ok, 1 cannot read/draw/write, 2 bad arguments or JSON.
//!
//! The shapes must look like the overlay's preview (components/EditLayer.qml):
//! keep `arrow_geometry` in step with `arrowGeometry` there.

use serde_json::Value;
use std::process::ExitCode;
use tiny_skia::{
    Color, FillRule, LineCap, LineJoin, Paint, PathBuilder, Pixmap, Rect, Stroke, Transform,
};

const USAGE: &str = "usage: hqf-edit IMAGE.png JSON  (JSON or - for stdin)";

#[derive(Debug, Clone, PartialEq)]
enum Op {
    Arrow { x1: f32, y1: f32, x2: f32, y2: f32, color: Color, width: f32 },
    Rect { x: f32, y: f32, w: f32, h: f32, color: Color, width: f32 },
}

#[derive(Debug)]
struct Doc {
    w: f32,
    h: f32,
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

fn parse_doc(text: &str) -> Result<Doc, String> {
    let v: Value = serde_json::from_str(text).map_err(|e| format!("bad JSON: {e}"))?;
    let w = num(&v, "w")?;
    let h = num(&v, "h")?;
    if w <= 0.0 || h <= 0.0 {
        return Err("w and h must be above 0".into());
    }
    let mut ops = Vec::new();
    for op in v.get("ops").and_then(Value::as_array).ok_or("missing \"ops\" array")? {
        let color = op
            .get("c")
            .and_then(Value::as_str)
            .and_then(parse_color)
            .ok_or("missing or bad colour \"c\"")?;
        let width = num(op, "s")?.max(0.5);
        ops.push(match op.get("t").and_then(Value::as_str) {
            Some("arrow") => Op::Arrow {
                x1: num(op, "x1")?,
                y1: num(op, "y1")?,
                x2: num(op, "x2")?,
                y2: num(op, "y2")?,
                color,
                width,
            },
            Some("rect") => Op::Rect {
                x: num(op, "x")?,
                y: num(op, "y")?,
                w: num(op, "w")?,
                h: num(op, "h")?,
                color,
                width,
            },
            other => return Err(format!("unknown shape {other:?}")),
        });
    }
    Ok(Doc { w, h, ops })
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

fn paint(color: Color) -> Paint<'static> {
    let mut p = Paint::default();
    p.set_color(color);
    p.anti_alias = true;
    p
}

fn draw(pixmap: &mut Pixmap, doc: &Doc) -> Result<(), String> {
    let sx = pixmap.width() as f32 / doc.w;
    let sy = pixmap.height() as f32 / doc.h;
    // Stroke widths follow the mean scale (equal unless the area was stretched)
    let sw = (sx + sy) / 2.0;
    let t = Transform::identity();
    for op in &doc.ops {
        match *op {
            Op::Arrow { x1, y1, x2, y2, color, width } => {
                let w = width * sw;
                let Some((shaft, head)) = arrow_geometry(x1 * sx, y1 * sy, x2 * sx, y2 * sy, w) else {
                    continue;
                };
                let mut pb = PathBuilder::new();
                pb.move_to(shaft[0].0, shaft[0].1);
                pb.line_to(shaft[1].0, shaft[1].1);
                let stroke = Stroke { width: w, line_cap: LineCap::Round, ..Stroke::default() };
                if let Some(path) = pb.finish() {
                    pixmap.stroke_path(&path, &paint(color), &stroke, t, None);
                }
                let mut pb = PathBuilder::new();
                pb.move_to(head[0].0, head[0].1);
                pb.line_to(head[1].0, head[1].1);
                pb.line_to(head[2].0, head[2].1);
                pb.close();
                if let Some(path) = pb.finish() {
                    pixmap.fill_path(&path, &paint(color), FillRule::Winding, t, None);
                }
            }
            Op::Rect { x, y, w, h, color, width } => {
                // Any corner order: a box dragged up or left has negative w/h
                let (l, r) = (x.min(x + w) * sx, x.max(x + w) * sx);
                let (tp, b) = (y.min(y + h) * sy, y.max(y + h) * sy);
                let Some(rect) = Rect::from_ltrb(l, tp, r, b) else { continue };
                let path = PathBuilder::from_rect(rect);
                let stroke = Stroke { width: width * sw, line_join: LineJoin::Miter, ..Stroke::default() };
                pixmap.stroke_path(&path, &paint(color), &stroke, t, None);
            }
        }
    }
    Ok(())
}

fn run(image: &str, json: &str) -> Result<(), (u8, String)> {
    let doc = parse_doc(json).map_err(|e| (2, e))?;
    let mut pixmap = Pixmap::load_png(image).map_err(|e| (1, format!("cannot read {image}: {e}")))?;
    draw(&mut pixmap, &doc).map_err(|e| (1, e))?;
    let tmp = format!("{image}.edit.tmp");
    pixmap.save_png(&tmp).map_err(|e| (1, format!("cannot write {tmp}: {e}")))?;
    std::fs::rename(&tmp, image).map_err(|e| {
        let _ = std::fs::remove_file(&tmp);
        (1, format!("cannot replace {image}: {e}"))
    })
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [image, json] = args.as_slice() else {
        eprintln!("{USAGE}");
        return ExitCode::from(2);
    };
    let json = if json == "-" {
        let mut s = String::new();
        if let Err(e) = std::io::Read::read_to_string(&mut std::io::stdin(), &mut s) {
            eprintln!("hqf-edit: cannot read stdin: {e}");
            return ExitCode::from(2);
        }
        s
    } else {
        json.clone()
    };
    match run(image, &json) {
        Ok(()) => ExitCode::SUCCESS,
        Err((code, msg)) => {
            eprintln!("hqf-edit: {msg}");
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
    fn file_round_trip() {
        let dir = std::env::temp_dir().join(format!("hqf-edit-test-{}", std::process::id()));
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
