//! qss-copy: put one screenshot on the Wayland clipboard in several forms at
//! once, so every app finds one it can paste.
//!
//! `wl-copy` offers a single MIME type. An app asks the clipboard for the
//! types it knows, and most only know `image/png` (Chromium, Electron apps
//! such as Discord, GTK and Qt apps all read pasted images as PNG). So a
//! JPEG or WebP on its own pastes nowhere. qss-copy offers, in one go:
//!
//! - the image in the chosen type (`image/jpeg`, `image/webp`, ...), for apps
//!   that take it;
//! - a PNG of the same image, for apps that only take PNG;
//! - the file itself (`text/uri-list`, `x-special/gnome-copied-files`), so
//!   apps that accept files (chat apps, upload fields, file managers)
//!   attach the real file, in the chosen type.
//!
//! Usage: qss-copy [--foreground] [--paste-once] ITEM...
//!   MIME=FILE    offer FILE's bytes as MIME (the first offer is the main one)
//!   --uri PATH   offer PATH as a file
//!   --foreground stay in the foreground until the clipboard is taken over
//!                (default: fork, like wl-copy, and exit at once)
//!   --paste-once serve one paste, then clear (implies --foreground)
//!
//! Exit codes: 0 ok, 1 clipboard error, 2 bad arguments or unreadable file.

use std::process::ExitCode;
use wl_clipboard_rs::copy::{MimeSource, MimeType, Options, ServeRequests, Source};

const USAGE: &str = "usage: qss-copy [--foreground] [--paste-once] (MIME=FILE | --uri PATH)...";

/// Percent-encode a path for a file:// URI (RFC 3986: unreserved and '/' stay).
fn file_uri(path: &str) -> String {
    let mut out = String::from("file://");
    for &b in path.as_bytes() {
        if b.is_ascii_alphanumeric() || b"-._~/".contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

struct Args {
    foreground: bool,
    paste_once: bool,
    sources: Vec<MimeSource>,
}

fn offer(mime: &str, bytes: Vec<u8>) -> MimeSource {
    MimeSource {
        source: Source::Bytes(bytes.into_boxed_slice()),
        mime_type: MimeType::Specific(mime.to_owned()),
    }
}

fn parse(args: impl Iterator<Item = String>) -> Result<Args, String> {
    let mut a = Args { foreground: false, paste_once: false, sources: Vec::new() };
    let mut uris: Vec<String> = Vec::new();
    let mut args = args.peekable();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--foreground" => a.foreground = true,
            "--paste-once" => a.paste_once = true,
            "--uri" => {
                let p = args.next().ok_or("--uri needs a path")?;
                let p = std::fs::canonicalize(&p).map_err(|e| format!("{p}: {e}"))?;
                uris.push(file_uri(&p.to_string_lossy()));
            }
            "-h" | "--help" => return Err(String::new()),
            _ => {
                let (mime, file) = arg
                    .split_once('=')
                    .filter(|(m, f)| m.contains('/') && !f.is_empty())
                    .ok_or_else(|| format!("bad item '{arg}'"))?;
                let bytes = std::fs::read(file).map_err(|e| format!("{file}: {e}"))?;
                if bytes.is_empty() {
                    return Err(format!("{file}: empty file"));
                }
                a.sources.push(offer(mime, bytes));
            }
        }
    }
    if !uris.is_empty() {
        // text/uri-list lines end in CRLF (RFC 2483); GNOME's list is "copy" + URIs
        let list: String = uris.iter().map(|u| format!("{u}\r\n")).collect();
        let gnome = format!("copy\n{}", uris.join("\n"));
        a.sources.push(offer("text/uri-list", list.into_bytes()));
        a.sources.push(offer("x-special/gnome-copied-files", gnome.into_bytes()));
    }
    if a.sources.is_empty() {
        return Err("nothing to copy".into());
    }
    Ok(a)
}

fn main() -> ExitCode {
    let a = match parse(std::env::args().skip(1)) {
        Ok(a) => a,
        Err(e) => {
            if !e.is_empty() {
                eprintln!("qss-copy: {e}");
            }
            eprintln!("{USAGE}");
            return ExitCode::from(2);
        }
    };
    let mut opts = Options::new();
    // Serving is done in this thread: in the background case after a fork,
    // so the parent can exit while the child keeps the clipboard.
    opts.foreground(true);
    // text/uri-list counts as text, and the crate would add text/plain for
    // it: then a text box pastes "file:///...". Only the real types.
    opts.omit_additional_text_mime_types(true);
    if a.paste_once {
        opts.serve_requests(ServeRequests::Only(1));
    }
    // Connect and create the offers first, so errors reach the caller.
    let prepared = match opts.prepare_copy_multi(a.sources) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("qss-copy: {e}");
            return ExitCode::from(1);
        }
    };
    if !(a.foreground || a.paste_once) {
        // SAFETY: single-threaded at this point; the child only serves the
        // clipboard (as wl-copy does after its fork).
        match unsafe { libc::fork() } {
            -1 => {
                eprintln!("qss-copy: fork failed");
                return ExitCode::from(1);
            }
            0 => unsafe {
                // Detach from the pipeline: own session, no stdio held open,
                // so "$(...)" and pipes in the caller don't wait for us.
                libc::setsid();
                let null = libc::open(c"/dev/null".as_ptr(), libc::O_RDWR);
                if null >= 0 {
                    libc::dup2(null, 0);
                    libc::dup2(null, 1);
                    libc::dup2(null, 2);
                }
                let _ = std::env::set_current_dir("/");
            },
            _ => return ExitCode::SUCCESS,
        }
    }
    match prepared.serve() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("qss-copy: {e}");
            ExitCode::from(1)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn uri_escapes() {
        assert_eq!(file_uri("/a b/ü#%.png"), "file:///a%20b/%C3%BC%23%25.png");
        assert_eq!(file_uri("/tmp/x-1_2~.jpg"), "file:///tmp/x-1_2~.jpg");
    }

    #[test]
    fn args() {
        let dir = std::env::temp_dir().join(format!("qss-copy-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let f = dir.join("a.jpg");
        std::fs::write(&f, b"jpg").unwrap();
        let fs = f.to_string_lossy().to_string();
        let a = parse(["--paste-once".into(), format!("image/jpeg={fs}"), "--uri".into(), fs.clone()].into_iter()).unwrap();
        assert!(a.paste_once && !a.foreground);
        assert_eq!(a.sources.len(), 3);
        assert_eq!(a.sources[1].mime_type, MimeType::Specific("text/uri-list".into()));
        assert!(parse(["image/png".to_string()].into_iter()).is_err());
        assert!(parse([format!("image/png={}", dir.join("missing").display())].into_iter()).is_err());
        assert!(parse(std::iter::empty()).is_err());
        std::fs::remove_file(&f).unwrap();
        std::fs::remove_dir(&dir).unwrap();
    }
}
