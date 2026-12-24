//! qss-qr: find QR codes in a screenshot and print what they say.
//!
//! The overlay runs it on every region and window capture. Codes are read
//! locally (rqrr); nothing is opened or sent anywhere.
//!
//! Usage: qss-qr IMAGE.png
//!   Prints one line of JSON: [{"text", "x", "y", "w", "h"}, ...], the box
//!   in image pixels with the code's quiet zone round it, top to bottom and
//!   then left to right. The same text twice counts once. No code: [].
//!
//! Exit codes: 0 ok (also without a code), 1 unreadable image, 2 bad arguments.

use serde_json::json;
use std::process::ExitCode;

#[derive(Debug, PartialEq)]
struct Code {
    text: String,
    x: i32,
    y: i32,
    w: i32,
    h: i32,
}

/// Every readable code in a greyscale image, in reading order.
fn find(w: usize, h: usize, luma: &[u8]) -> Vec<Code> {
    let mut found: Vec<Code> = Vec::new();
    // Second pass: light codes on a dark background
    for flip in [0u8, 255] {
        let mut img = rqrr::PreparedImage::prepare_from_greyscale(w, h, |x, y| luma[y * w + x] ^ flip);
        for grid in img.detect_grids() {
            let mut bytes = Vec::new();
            if grid.decode_to(&mut bytes).is_err() {
                continue;
            }
            // A NUL can't be passed to the shell or pasted
            let text = String::from_utf8_lossy(&bytes).replace('\0', "");
            if text.is_empty() || found.iter().any(|c| c.text == text) {
                continue;
            }
            let xs = grid.bounds.map(|p| p.x);
            let ys = grid.bounds.map(|p| p.y);
            let (l, r) = (*xs.iter().min().unwrap(), *xs.iter().max().unwrap());
            let (t, b) = (*ys.iter().min().unwrap(), *ys.iter().max().unwrap());
            let pad = (r - l).max(b - t) / 12;
            let (x, y) = ((l - pad).max(0), (t - pad).max(0));
            found.push(Code { text, x, y, w: (r + pad).min(w as i32) - x, h: (b + pad).min(h as i32) - y });
        }
    }
    found.sort_by_key(|c| (c.y, c.x));
    found
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [path] = args.as_slice() else {
        eprintln!("usage: qss-qr IMAGE.png");
        return ExitCode::from(2);
    };
    let image = match tiny_skia::Pixmap::load_png(path) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("{path}: {e}");
            return ExitCode::from(1);
        }
    };
    let luma: Vec<u8> = image
        .data()
        .as_chunks::<4>()
        .0
        .iter()
        .map(|p| ((p[0] as u32 * 77 + p[1] as u32 * 150 + p[2] as u32 * 29) >> 8) as u8)
        .collect();
    let codes = find(image.width() as usize, image.height() as usize, &luma);
    let out: Vec<_> = codes.iter().map(|c| json!({"text": c.text, "x": c.x, "y": c.y, "w": c.w, "h": c.h})).collect();
    println!("{}", json!(out));
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;

    /// "hello", from qrencode -t ASCII -m 0 -l L ('#' = dark)
    const HELLO: [&str; 21] = [
        "#######..#.##.#######",
        "#.....#.##.#..#.....#",
        "#.###.#.##..#.#.###.#",
        "#.###.#..#.#..#.###.#",
        "#.###.#.#...#.#.###.#",
        "#.....#.#..##.#.....#",
        "#######.#.#.#.#######",
        "........#####........",
        "##.#..##.##...###.##.",
        ".#####.###....#....##",
        "..##.####.#.##...##.#",
        "...#.#..#..#.....#.##",
        "....#.##.##.#.#.#....",
        "........####...##.#.#",
        "#######.###..#.#.###.",
        "#.....#..#####.##....",
        "#.###.#..#.#..###...#",
        "#.###.#.#.##...#.####",
        "#.###.#..##.#...#.#.#",
        "#.....#.###..##......",
        "#######.#.###..#.#.#.",
    ];

    /// Draw HELLO at (x, y), `s` pixels a module, on a canvas w wide
    fn draw(img: &mut [u8], w: usize, x: usize, y: usize, s: usize, dark: u8) {
        for (r, row) in HELLO.iter().enumerate() {
            for (c, _) in row.bytes().enumerate().filter(|(_, ch)| *ch == b'#') {
                for py in 0..s {
                    let at = (y + r * s + py) * w + x + c * s;
                    img[at..at + s].fill(dark);
                }
            }
        }
    }

    #[test]
    fn reads_dark_and_light_codes_with_their_box() {
        for (paper, ink) in [(255, 0), (20, 240)] {
            let mut img = vec![paper; 300 * 200];
            draw(&mut img, 300, 100, 60, 4, ink);
            let found = find(300, 200, &img);
            assert_eq!(found.len(), 1);
            let c = &found[0];
            assert_eq!(c.text, "hello");
            assert!(c.x <= 100 && c.y <= 60 && c.x + c.w >= 184 && c.y + c.h >= 144, "{c:?}");
            assert!(c.w < 110 && c.h < 110, "{c:?}");
        }
    }

    #[test]
    fn same_text_counts_once_and_nothing_is_nothing() {
        let mut img = vec![255; 300 * 200];
        assert_eq!(find(300, 200, &img), []);
        draw(&mut img, 300, 20, 40, 4, 0);
        draw(&mut img, 300, 180, 40, 4, 0);
        assert_eq!(find(300, 200, &img).len(), 1);
    }
}
