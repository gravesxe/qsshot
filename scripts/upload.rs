// Copyright (c) 2026 gravesxe
//
// This source code is licensed under the MIT license found in the
// LICENSE file in the root directory of this source tree.

//! qss-upload: upload a screenshot to a temporary image host and print its
//! public link.
//!
//! Usage: qss-upload FILE
//!
//! Config comes from env vars (shell.qml fills them from config.toml [upload]):
//!   QSS_UPLOAD_EXPIRY   1h, 12h, 24h (default) or 72h
//!   QSS_UPLOAD_URL      endpoint of the service. Empty (default): Litterbox
//!                       (litterbox.catbox.moe), and the four below are ignored
//!   QSS_UPLOAD_FILE_FIELD  form field that carries the file (default "file")
//!   QSS_UPLOAD_FIELDS   extra form fields, one "name=value" per line
//!   QSS_UPLOAD_HEADERS  extra headers, one "Name: value" per line
//!   QSS_UPLOAD_RESPONSE where the link is in the reply: empty = the reply is
//!                       the link as plain text; otherwise a JSON path such
//!                       as "data.link" or "files.0.url"
//!   QSS_UPLOAD_TIMEOUT  seconds per network operation, default 120
//!
//! Fields and headers can use placeholders: {expiry} (e.g. "24h"), {hours}
//! (24), {seconds} (86400) and {env:NAME} (the env var NAME, for tokens that
//! must not be written in config.toml).
//!
//! The upload is a multipart/form-data POST, which is what Litterbox, Catbox,
//! 0x0-style hosts, Zipline, XBackBone, Chibisafe and most ShareX-compatible
//! servers take. http_proxy / https_proxy / no_proxy are honoured.
//! Prints the link on stdout. Exit 1 + message on stderr on failure.

#[path = "net.rs"]
mod net;

use std::env;
use std::io::Read;
use std::path::Path;
use std::process::ExitCode;

use serde_json::Value;

const LITTERBOX: &str = "https://litterbox.catbox.moe/resources/internals/api.php";
const DEFAULT_TIMEOUT: f64 = 120.0;
const MAX_REPLY: u64 = 1024 * 1024;
const EXPIRIES: [(&str, u64); 4] = [("1h", 1), ("12h", 12), ("24h", 24), ("72h", 72)];

struct Service {
    url: String,
    file_field: String,
    fields: Vec<(String, String)>,
    headers: Vec<(String, String)>,
    response: String,
}

fn env_or(name: &str, default: &str) -> String {
    match net::qss_env(name) {
        Some(v) => v.trim().to_string(),
        None => default.to_string(),
    }
}

/// Hours for an expiry name; unknown names are an error, not a silent default.
fn expiry_hours(e: &str) -> Result<u64, String> {
    EXPIRIES
        .iter()
        .find(|(n, _)| *n == e)
        .map(|(_, h)| *h)
        .ok_or_else(|| format!("bad expiry '{e}' (use 1h, 12h, 24h or 72h)"))
}

/// Fill {expiry}, {hours}, {seconds} and {env:NAME} in `s`.
fn expand(
    s: &str,
    expiry: &str,
    hours: u64,
    getenv: &dyn Fn(&str) -> Option<String>,
) -> Result<String, String> {
    let mut out = String::new();
    let mut rest = s;
    while let Some(i) = rest.find('{') {
        out.push_str(&rest[..i]);
        let tail = &rest[i..];
        let Some(j) = tail.find('}') else {
            out.push_str(tail);
            return Ok(out);
        };
        let key = &tail[1..j];
        match key {
            "expiry" => out.push_str(expiry),
            "hours" => out.push_str(&hours.to_string()),
            "seconds" => out.push_str(&(hours * 3600).to_string()),
            _ if key.starts_with("env:") => {
                let name = &key[4..];
                let v = getenv(name)
                    .filter(|v| !v.is_empty())
                    .ok_or_else(|| format!("env var {name} is not set"))?;
                out.push_str(&v);
            }
            // Not ours (JSON in a field, say): keep it as written
            _ => out.push_str(&tail[..=j]),
        }
        rest = &tail[j + 1..];
    }
    out.push_str(rest);
    Ok(out)
}

/// "a=b" / "A: b" lines into pairs, skipping blank lines.
fn pairs(lines: &str, sep: char, what: &str) -> Result<Vec<(String, String)>, String> {
    lines
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .map(|l| {
            l.split_once(sep)
                .map(|(k, v)| (k.trim().to_string(), v.trim().to_string()))
                .filter(|(k, _)| !k.is_empty())
                .ok_or_else(|| format!("bad {what} '{l}' (want name{sep}value)"))
        })
        .collect()
}

fn service(expiry: &str, getenv: &dyn Fn(&str) -> Option<String>) -> Result<Service, String> {
    let hours = expiry_hours(expiry)?;
    let url = getenv("QSS_UPLOAD_URL")
        .map(|v| v.trim().to_string())
        .unwrap_or_default();
    if url.is_empty() {
        return Ok(Service {
            url: LITTERBOX.into(),
            file_field: "fileToUpload".into(),
            fields: vec![
                ("reqtype".into(), "fileupload".into()),
                ("time".into(), expiry.into()),
            ],
            headers: vec![],
            response: String::new(),
        });
    }
    if !(url.starts_with("https://") || url.starts_with("http://")) {
        return Err(format!(
            "upload url must start with https:// or http://: {url}"
        ));
    }
    let exp = |v: String| expand(&v, expiry, hours, getenv);
    let fields = pairs(
        &getenv("QSS_UPLOAD_FIELDS").unwrap_or_default(),
        '=',
        "field",
    )?
    .into_iter()
    .map(|(k, v)| Ok((k, exp(v)?)))
    .collect::<Result<_, String>>()?;
    let headers = pairs(
        &getenv("QSS_UPLOAD_HEADERS").unwrap_or_default(),
        ':',
        "header",
    )?
    .into_iter()
    .map(|(k, v)| Ok((k, exp(v)?)))
    .collect::<Result<_, String>>()?;
    let file_field = getenv("QSS_UPLOAD_FILE_FIELD")
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty());
    Ok(Service {
        url,
        file_field: file_field.unwrap_or_else(|| "file".into()),
        fields,
        headers,
        response: getenv("QSS_UPLOAD_RESPONSE")
            .map(|v| v.trim().to_string())
            .unwrap_or_default(),
    })
}

fn mime_for(name: &str) -> &'static str {
    let ext = name
        .rsplit_once('.')
        .map(|(_, e)| e.to_ascii_lowercase())
        .unwrap_or_default();
    match ext.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "webp" => "image/webp",
        "avif" => "image/avif",
        "jxl" => "image/jxl",
        "heic" => "image/heic",
        "gif" => "image/gif",
        "bmp" => "image/bmp",
        "tif" | "tiff" => "image/tiff",
        _ => "application/octet-stream",
    }
}

/// Form-field and file-name text can't hold a quote or line break in a
/// multipart header; replace them rather than break the request.
fn header_safe(s: &str) -> String {
    s.chars()
        .map(|c| {
            if c == '"' || c == '\r' || c == '\n' {
                '_'
            } else {
                c
            }
        })
        .collect()
}

fn multipart(
    boundary: &str,
    fields: &[(String, String)],
    file_field: &str,
    file_name: &str,
    data: &[u8],
) -> Vec<u8> {
    let mut b = Vec::with_capacity(data.len() + 1024);
    for (k, v) in fields {
        b.extend_from_slice(
            format!(
                "--{boundary}\r\nContent-Disposition: form-data; name=\"{}\"\r\n\r\n{v}\r\n",
                header_safe(k)
            )
            .as_bytes(),
        );
    }
    b.extend_from_slice(
        format!(
            "--{boundary}\r\nContent-Disposition: form-data; name=\"{}\"; filename=\"{}\"\r\nContent-Type: {}\r\n\r\n",
            header_safe(file_field),
            header_safe(file_name),
            mime_for(file_name)
        )
        .as_bytes(),
    );
    b.extend_from_slice(data);
    b.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
    b
}

/// The link in a reply: plain text (first non-empty line), or a JSON path.
fn link_from(body: &str, path: &str) -> Result<String, String> {
    let link = if path.is_empty() {
        body.lines()
            .map(str::trim)
            .find(|l| !l.is_empty())
            .unwrap_or("")
            .to_string()
    } else {
        let mut v: Value = serde_json::from_str(body)
            .map_err(|_| format!("reply is not JSON: {}", excerpt(body)))?;
        for key in path.split('.') {
            v = match (key.parse::<usize>(), &v) {
                (Ok(i), Value::Array(a)) => a.get(i).cloned(),
                _ => v.get(key).cloned(),
            }
            .ok_or_else(|| format!("no '{path}' in the reply: {}", excerpt(body)))?;
        }
        v.as_str()
            .ok_or_else(|| format!("'{path}' in the reply is not text"))?
            .trim()
            .to_string()
    };
    if link.starts_with("https://") || link.starts_with("http://") {
        Ok(link)
    } else {
        Err(format!(
            "the service did not return a link: {}",
            excerpt(body)
        ))
    }
}

fn excerpt(s: &str) -> String {
    let s = s.trim();
    let mut out: String = s.chars().take(200).collect();
    if s.chars().count() > 200 {
        out.push('…');
    }
    out
}

fn run() -> Result<String, String> {
    let file = env::args().nth(1).ok_or("usage: qss-upload FILE")?;
    let data = std::fs::read(&file).map_err(|e| format!("{file}: {e}"))?;
    let name = Path::new(&file)
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "screenshot.png".into());
    let expiry = env_or("QSS_UPLOAD_EXPIRY", "24h");
    let svc = service(&expiry, &net::qss_env)?;
    let timeout = env_or("QSS_UPLOAD_TIMEOUT", "")
        .parse::<f64>()
        .ok()
        .filter(|t| t.is_finite() && *t > 0.0)
        .map_or(DEFAULT_TIMEOUT, |t| t.min(1e9));

    let boundary = format!(
        "qss{:x}{:x}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_nanos())
    );
    let body = multipart(&boundary, &svc.fields, &svc.file_field, &name, &data);
    let mut req = net::agent(&svc.url, timeout)?.post(&svc.url).set(
        "Content-Type",
        &format!("multipart/form-data; boundary={boundary}"),
    );
    for (k, v) in &svc.headers {
        req = req.set(k, v);
    }
    let read = |resp: ureq::Response| {
        let mut b = Vec::new();
        let _ = resp.into_reader().take(MAX_REPLY).read_to_end(&mut b);
        String::from_utf8_lossy(&b).into_owned()
    };
    match req.send_bytes(&body) {
        Ok(resp) => link_from(&read(resp), &svc.response),
        Err(ureq::Error::Status(code, resp)) => {
            Err(format!("HTTP {code}: {}", excerpt(&read(resp))))
        }
        Err(ureq::Error::Transport(t)) => Err(t.to_string()),
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(link) => {
            println!("{link}");
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn env_of(pairs: &'static [(&'static str, &'static str)]) -> impl Fn(&str) -> Option<String> {
        move |k| {
            pairs
                .iter()
                .find(|(n, _)| *n == k)
                .map(|(_, v)| v.to_string())
        }
    }

    #[test]
    fn placeholders() {
        let e = env_of(&[("TOK", "abc")]);
        assert_eq!(
            expand("t={expiry} h={hours} s={seconds}", "12h", 12, &e).unwrap(),
            "t=12h h=12 s=43200"
        );
        assert_eq!(
            expand("Bearer {env:TOK}", "24h", 24, &e).unwrap(),
            "Bearer abc"
        );
        assert_eq!(
            expand("{\"a\":1} {other} {", "1h", 1, &e).unwrap(),
            "{\"a\":1} {other} {"
        );
        assert!(expand("{env:MISSING}", "1h", 1, &e).is_err());
    }

    #[test]
    fn services() {
        let lb = service("72h", &env_of(&[])).unwrap();
        assert_eq!(lb.url, LITTERBOX);
        assert_eq!(lb.file_field, "fileToUpload");
        assert!(lb.fields.contains(&("time".into(), "72h".into())));
        assert!(service("2h", &env_of(&[])).is_err());

        let c = service(
            "24h",
            &env_of(&[
                ("QSS_UPLOAD_URL", "https://x.example/api/upload"),
                ("QSS_UPLOAD_FIELDS", "expires = {hours}\n\nkind=img"),
                ("QSS_UPLOAD_HEADERS", "Authorization: Bearer {env:T}"),
                ("T", "s3cret"),
                ("QSS_UPLOAD_RESPONSE", "files.0.url"),
            ]),
        )
        .unwrap();
        assert_eq!(c.file_field, "file");
        assert_eq!(
            c.fields,
            vec![
                ("expires".into(), "24".into()),
                ("kind".into(), "img".into())
            ]
        );
        assert_eq!(
            c.headers,
            vec![("Authorization".into(), "Bearer s3cret".into())]
        );
        assert!(service("24h", &env_of(&[("QSS_UPLOAD_URL", "ftp://x")])).is_err());
        assert!(
            service(
                "24h",
                &env_of(&[
                    ("QSS_UPLOAD_URL", "https://x"),
                    ("QSS_UPLOAD_FIELDS", "novalue")
                ])
            )
            .is_err()
        );
    }

    #[test]
    fn replies() {
        assert_eq!(
            link_from("\nhttps://litter.catbox.moe/abc.png\n", "").unwrap(),
            "https://litter.catbox.moe/abc.png"
        );
        assert!(link_from("File too large", "").is_err());
        let j = r#"{"files":[{"url":"https://z.example/u/a.jpg"}],"data":{"link":"http://i.example/b"}}"#;
        assert_eq!(
            link_from(j, "files.0.url").unwrap(),
            "https://z.example/u/a.jpg"
        );
        assert_eq!(link_from(j, "data.link").unwrap(), "http://i.example/b");
        assert!(link_from(j, "files.1.url").is_err());
        assert!(link_from("nope", "data.link").is_err());
    }

    #[test]
    fn body() {
        let b = multipart(
            "B",
            &[("reqtype".into(), "fileupload".into())],
            "fileToUpload",
            "a\"b.jpg",
            b"DATA",
        );
        let s = String::from_utf8(b).unwrap();
        assert!(s.starts_with(
            "--B\r\nContent-Disposition: form-data; name=\"reqtype\"\r\n\r\nfileupload\r\n"
        ));
        assert!(s.contains("name=\"fileToUpload\"; filename=\"a_b.jpg\"\r\nContent-Type: image/jpeg\r\n\r\nDATA\r\n--B--\r\n"));
    }
}
