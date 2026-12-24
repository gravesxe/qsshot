// Copyright (c) 2026 Ronin-CK
//
// This source code is licensed under the MIT license found in the
// LICENSE file in the root directory of this source tree.

//! OCR a screenshot with a local or remote vision model and print the text.
//!
//! Usage: qss-ocr IMAGE
//!
//! Config comes from env vars (shell.qml fills them from config.toml [ocr]):
//!   QSS_OCR_PROVIDER  "ollama" (default) or "openai" (any OpenAI-compatible
//!                     server: llama.cpp, LM Studio, vLLM, OpenRouter, OpenAI...)
//!   QSS_OCR_ENDPOINT  default http://localhost:11434 (ollama) /
//!                     http://localhost:8080/v1 (openai)
//!   QSS_OCR_MODEL     default deepseek-ocr:3b
//!   QSS_OCR_PROMPT    "auto" (default) picks the right prompt for the model
//!   QSS_OCR_API_KEY_ENV  name of the env var holding an API key (openai only)
//!   QSS_OCR_TIMEOUT   seconds, default 120 (per network operation)
//!   QSS_OCR_TIDY      "true" (default): tidy spaces and drop heading marks;
//!                     "false" keeps the model's text as it is
//!
//! http_proxy / https_proxy / no_proxy are honoured.
//! Prints the text on stdout. Exit 1 + message on stderr on failure.

use std::env;
use std::fs;
use std::io::{self, Read, Write};
use std::path::Path;
use std::process::ExitCode;
use std::sync::LazyLock;

#[path = "net.rs"]
mod net;

use base64::Engine;
use regex::{Captures, Regex};
use serde_json::{Value, json};

// Vision LLMs follow instructions, so tell them exactly what "good OCR" means.
const GENERAL_PROMPT: &str = r#"Transcribe all text in this image. Output ONLY the transcribed text: no preamble, no explanation, no description of the image.

Rules:
- Keep the original reading order, line breaks, paragraphs, lists and indentation.
- Text in a monospaced font (source code, terminal output, shell sessions, config files, logs) goes in a fenced code block. Add a language tag when it is clear (python, bash, json, ...; use console for a terminal session that shows prompts). Copy whitespace, indentation and symbols exactly.
- Mathematics (formulas, equations, Greek letters, math-font symbols, sub/superscripts) is written as LaTeX: inline $...$ and display $$...$$, using proper commands such as \frac, \sum, \int, \sqrt, \mathbb{R}, \mathbf, \mathcal.
- Tables become Markdown tables.
- Do not use Markdown headings (no # lines): write a heading as a plain line. Use bold and italics only where the text is clearly styled that way.
- Do not translate, fix spelling, summarise or add anything. Write [illegible] for unreadable parts.
- If there is no text in the image, output nothing."#;

// DeepSeek-OCR is trained on fixed task prompts and ignores free-form
// instructions (and is sensitive to exact punctuation). Its markdown mode
// already emits LaTeX for maths and fenced blocks for code.
const OCR_MODEL_PROMPTS: &[(&str, &str)] = &[("deepseek-ocr", "Convert the document to markdown.")];

const DEFAULT_TIMEOUT: f64 = 120.0;
// Cap on how much of a reply we read, so a broken server cannot eat memory.
const MAX_REPLY: u64 = 64 * 1024 * 1024;

fn default_endpoint(provider: &str) -> Option<&'static str> {
    match provider {
        "ollama" => Some("http://localhost:11434"),
        "openai" => Some("http://localhost:8080/v1"),
        _ => None,
    }
}

/// Whitespace as Python's str.isspace() sees it: Unicode White_Space plus
/// the ASCII separators U+001C..U+001F. Used so trimming matches the old tool.
fn is_space(c: char) -> bool {
    c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c)
}

fn strip(s: &str) -> &str {
    s.trim_matches(is_space)
}

/// Env var, trimmed; empty or unset (or not UTF-8) gives the default.
fn env_or(name: &str, default: &str) -> String {
    match net::qss_env(name) {
        Some(v) if !strip(&v).is_empty() => strip(&v).to_string(),
        _ => default.to_string(),
    }
}

/// The fixed prompt, if the model is a dedicated OCR model.
fn ocr_prompt(model: &str) -> Option<&'static str> {
    let base = model.rsplit('/').next().unwrap_or("").to_lowercase();
    OCR_MODEL_PROMPTS
        .iter()
        .find(|(family, _)| base.starts_with(family))
        .map(|(_, prompt)| *prompt)
}

fn pick_prompt(model: &str, configured: &str) -> String {
    if !configured.is_empty() && configured.to_lowercase() != "auto" {
        return configured.replace("\\n", "\n");
    }
    ocr_prompt(model).unwrap_or(GENERAL_PROMPT).to_string()
}

/// The Ollama API path and request. A dedicated OCR model gets a raw prompt:
/// deepseek-ocr ships no chat template, so /api/chat wraps it in a generic one
/// it was never trained on, and it answers with junk or loops.
fn ollama_request(model: &str, prompt: &str, image_b64: &str) -> (&'static str, Value) {
    let (path, mut payload) = if ocr_prompt(model).is_some() {
        let prompt = format!("[img-0]\n{prompt}");
        (
            "api/generate",
            json!({"prompt": prompt, "images": [image_b64], "raw": true}),
        )
    } else {
        (
            "api/chat",
            json!({
                "messages": [{"role": "user", "content": prompt, "images": [image_b64]}],
                "think": false, // skip reasoning on thinking models
            }),
        )
    };
    payload["model"] = json!(model);
    payload["stream"] = json!(false);
    payload["keep_alive"] = json!("1m");
    // Deterministic transcription; cap output so a looping model ends.
    payload["options"] =
        json!({"temperature": 0, "top_p": 1, "num_predict": 4096, "num_ctx": 8192});
    (path, payload)
}

fn parse_timeout(s: &str) -> f64 {
    match s.parse::<f64>() {
        // Upper bound keeps Duration::from_secs_f64 from panicking.
        Ok(t) if t.is_finite() && t > 0.0 => t.min(1e9),
        _ => DEFAULT_TIMEOUT,
    }
}

// ---- HTTP ----

enum Fail {
    /// Server answered with an error status: code and the start of the body.
    Http(u16, String),
    /// Could not connect, timed out, connection dropped.
    Net(String),
    /// Answer was not what we expected.
    Reply(String),
}

struct Client {
    agent: ureq::Agent,
}

impl Client {
    fn new(url: &str, timeout: f64) -> Result<Self, Fail> {
        Ok(Client {
            agent: net::agent(url, timeout).map_err(Fail::Net)?,
        })
    }

    fn post(&self, url: &str, payload: &Value, headers: &[(&str, String)]) -> Result<Value, Fail> {
        let mut req = self.agent.post(url).set("Content-Type", "application/json");
        for (k, v) in headers {
            req = req.set(k, v);
        }
        match req.send_string(&payload.to_string()) {
            Ok(resp) => {
                let mut body = Vec::new();
                resp.into_reader()
                    .take(MAX_REPLY)
                    .read_to_end(&mut body)
                    .map_err(|e| Fail::Net(e.to_string()))?;
                serde_json::from_slice(&body).map_err(|e| Fail::Reply(e.to_string()))
            }
            Err(ureq::Error::Status(code, resp)) => {
                let mut body = Vec::new();
                let _ = resp.into_reader().take(64 * 1024).read_to_end(&mut body);
                let detail: String = String::from_utf8_lossy(&body).chars().take(300).collect();
                Err(Fail::Http(code, detail))
            }
            Err(ureq::Error::Transport(t)) => Err(Fail::Net(t.to_string())),
        }
    }
}

/// A JSON string, or "" for null/missing; anything else is an error.
fn text_of(v: Option<&Value>, what: &str) -> Result<String, Fail> {
    match v {
        None | Some(Value::Null) => Ok(String::new()),
        Some(Value::String(s)) => Ok(s.clone()),
        Some(other) => Err(Fail::Reply(format!("{what} is not text: {other}"))),
    }
}

/// Ollama's error when the image encoder fails, mostly for lack of VRAM: it
/// fits the model's layers to the GPU without leaving room for that step.
fn image_step_failed(detail: &str) -> bool {
    detail.contains("failed to process mtmd chunk")
}

/// The same failure from /api/generate (seen on Ollama 0.40): HTTP 200, an
/// empty answer and done: false.
fn unfinished(reply: &Value) -> bool {
    reply.get("done") == Some(&Value::Bool(false))
}

fn ask_ollama(
    c: &Client,
    endpoint: &str,
    model: &str,
    prompt: &str,
    image_b64: &str,
) -> Result<String, Fail> {
    let (path, mut payload) = ollama_request(model, prompt, image_b64);
    let url = format!("{}/{path}", endpoint.trim_end_matches('/'));
    let reply = match c.post(&url, &payload, &[]) {
        // Older ollama or a model without thinking support may reject "think".
        Err(Fail::Http(400, _)) if payload.get("think").is_some() => {
            payload.as_object_mut().unwrap().remove("think");
            c.post(&url, &payload, &[])
        }
        r => r,
    };
    let failed = match &reply {
        Err(Fail::Http(500, detail)) => image_step_failed(detail),
        Ok(data) => unfinished(data),
        _ => false,
    };
    let data = if failed {
        // Model layers off the GPU leave room there for the image encoder.
        payload["options"]["num_gpu"] = json!(0);
        c.post(&url, &payload, &[])?
    } else {
        reply?
    };
    if unfinished(&data) {
        return Err(Fail::Reply(
            "the model could not read the image (is the GPU full?)".into(),
        ));
    }
    let obj = data
        .as_object()
        .ok_or_else(|| Fail::Reply(format!("expected a JSON object, got {data}")))?;
    match obj.get("message") {
        None => {
            if let Some(Value::String(err)) = obj.get("error") {
                return Err(Fail::Reply(err.clone()));
            }
            // /api/generate answers in "response"
            text_of(obj.get("response"), "response")
        }
        Some(Value::Object(m)) => text_of(m.get("content"), "message.content"),
        Some(other) => Err(Fail::Reply(format!("message is not an object: {other}"))),
    }
}

fn ask_openai(
    c: &Client,
    endpoint: &str,
    model: &str,
    prompt: &str,
    image_b64: &str,
    key: &str,
) -> Result<String, Fail> {
    let payload = json!({
        "model": model,
        "temperature": 0,
        "max_tokens": 4096,
        "messages": [{
            "role": "user",
            "content": [
                {"type": "text", "text": prompt},
                {"type": "image_url", "image_url": {"url": format!("data:image/png;base64,{image_b64}")}},
            ],
        }],
    });
    let headers: Vec<(&str, String)> = if key.is_empty() {
        vec![]
    } else {
        vec![("Authorization", format!("Bearer {key}"))]
    };
    let url = format!("{}/chat/completions", endpoint.trim_end_matches('/'));
    let data = c.post(&url, &payload, &headers)?;
    let content = data
        .get("choices")
        .and_then(|v| v.get(0))
        .and_then(|v| v.get("message"))
        .and_then(|v| v.as_object())
        .and_then(|m| m.get("content"))
        .ok_or_else(|| Fail::Reply("missing choices[0].message.content".into()))?;
    text_of(Some(content), "choices[0].message.content")
}

// ---- output cleanup ----

// `\s` plus U+001C..U+001F, to match Python's `\s`.
static GROUNDING_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?s)<\|ref\|>.*?<\|/ref\|>|<\|det\|>.*?<\|/det\|>|<\|/?grounding\|>").unwrap()
});
static THINK_RE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)<think>.*?</think>").unwrap());
static WRAPPING_FENCE_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?s)\A```(?:markdown|md|text|plaintext)?[\s\x1c-\x1f]*\n(.*)\n```[\s\x1c-\x1f]*\z")
        .unwrap()
});
static DISPLAY_MATH_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?s)\\\[(.+?)\\\]").unwrap());
static INLINE_MATH_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?s)\\\((.+?)\\\)").unwrap());
static BLANK_RUN_RE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\n{3,}").unwrap());
// ATX heading: "## Note", "# Title #". Group 1 is the text.
static HEADING_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^#{1,6}(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$").unwrap());
static SPACE_RUN_RE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r" {2,}").unwrap());

/// Spaces that look like a space but aren't one (no-break, thin, en/em...).
/// U+3000 (ideographic space) is left alone: it is real spacing in CJK text.
fn is_odd_space(c: char) -> bool {
    matches!(
        c,
        '\u{a0}' | '\u{2000}'..='\u{200a}' | '\u{202f}' | '\u{205f}'
    )
}

/// One prose line: odd spaces and tabs become spaces, the heading mark goes,
/// runs of spaces between words become one (not inside `inline code`), and
/// the line end is trimmed. Leading indent is kept here (see tidy).
fn tidy_line(line: &str) -> String {
    let line: String = line
        .chars()
        .map(|c| {
            if c == '\t' {
                "    ".to_string()
            } else if is_odd_space(c) {
                " ".to_string()
            } else {
                c.to_string()
            }
        })
        .collect();
    let body = line.trim_start_matches(' ');
    let indent = &line[..line.len() - body.len()];
    let body = body.trim_end();
    let body = match HEADING_RE.captures(body) {
        Some(c) => c.get(1).map_or("", |m| m.as_str()).to_string(),
        None => body.to_string(),
    };
    // Even pieces are outside backticks
    let body: Vec<String> = body
        .split('`')
        .enumerate()
        .map(|(i, part)| {
            if i % 2 == 0 {
                SPACE_RUN_RE.replace_all(part, " ").into_owned()
            } else {
                part.to_string()
            }
        })
        .collect();
    format!("{indent}{}", body.join("`"))
}

/// Remove the indent every line of a paragraph shares (stray OCR indent),
/// keeping relative indent, so nested lists and unfenced code still line up.
/// A setext underline ("====" under a line) is a heading mark: dropped.
fn flush_paragraph(block: &mut Vec<String>, out: &mut Vec<String>) {
    let lines: Vec<&String> = block
        .iter()
        .enumerate()
        .filter(|(i, l)| !(*i > 0 && l.trim().len() >= 3 && l.trim().chars().all(|c| c == '=')))
        .map(|(_, l)| l)
        .collect();
    let common = lines
        .iter()
        .map(|l| l.len() - l.trim_start_matches(' ').len())
        .min()
        .unwrap_or(0);
    out.extend(lines.iter().map(|l| l[common..].to_string()));
    block.clear();
}

/// Tidy the text outside code blocks: see tidy_line and flush_paragraph.
/// Inside ``` / ~~~ fences only line ends are trimmed: code keeps its spacing.
fn tidy(text: &str) -> String {
    let mut out: Vec<String> = Vec::new();
    let mut block: Vec<String> = Vec::new();
    let mut fence: Option<char> = None;
    for line in text.split('\n') {
        let t = line.trim_start();
        if let Some(f) = fence {
            out.push(line.trim_end().to_string());
            if t.starts_with(&f.to_string().repeat(3)) && t.trim_start_matches(f).trim().is_empty()
            {
                fence = None;
            }
            continue;
        }
        if t.starts_with("```") || t.starts_with("~~~") {
            flush_paragraph(&mut block, &mut out);
            fence = t.chars().next();
            out.push(t.trim_end().to_string());
            continue;
        }
        let tidied = tidy_line(line);
        if tidied.trim().is_empty() {
            flush_paragraph(&mut block, &mut out);
            out.push(String::new());
        } else {
            block.push(tidied);
        }
    }
    flush_paragraph(&mut block, &mut out);
    out.join("\n")
}

/// Leading spaces and tabs of the first line that has text.
fn first_indent(s: &str) -> String {
    let line = s.split('\n').find(|l| !strip(l).is_empty()).unwrap_or("");
    line.chars()
        .take_while(|c| *c == ' ' || *c == '\t')
        .collect()
}

fn clean(text: &str, tidy_text: bool) -> String {
    let text = THINK_RE.replace_all(text, "");
    let text = GROUNDING_RE.replace_all(&text, "");
    // The first line's indent, which strip() removes: tidy needs it to see
    // that a whole paragraph is indented.
    let mut indent = first_indent(&text);
    let mut text = strip(&text).to_string();
    // A model sometimes wraps the whole answer in one ```markdown fence.
    if let Some(m) = WRAPPING_FENCE_RE.captures(&text) {
        let inner = &m[1];
        if !inner.contains("```") {
            indent = first_indent(inner);
            text = strip(inner).to_string();
        }
    }
    // One maths style for every model: \[..\] -> $$..$$, \(..\) -> $..$
    let text = DISPLAY_MATH_RE.replace_all(&text, |c: &Captures| format!("$${}$$", strip(&c[1])));
    let text = INLINE_MATH_RE.replace_all(&text, |c: &Captures| format!("${}$", strip(&c[1])));
    // Stop runaway repetition (same line many times in a row).
    let mut out: Vec<&str> = Vec::new();
    let mut last: Option<&str> = None;
    let mut run = 0;
    for line in text.split('\n') {
        run = if last == Some(line) && !strip(line).is_empty() {
            run + 1
        } else {
            1
        };
        last = Some(line);
        if run <= 3 {
            out.push(line);
        }
    }
    let text = out.join("\n");
    let text = if tidy_text {
        tidy(&format!("{indent}{text}"))
    } else {
        text
    };
    let text = BLANK_RUN_RE.replace_all(&text, "\n\n");
    strip(&text).to_string()
}

fn run() -> Result<String, String> {
    let args: Vec<_> = env::args_os().collect();
    if args.len() != 2 || !Path::new(&args[1]).is_file() {
        return Err("usage: qss-ocr IMAGE".into());
    }
    let path = Path::new(&args[1]);
    let provider = env_or("QSS_OCR_PROVIDER", "ollama").to_lowercase();
    let Some(default) = default_endpoint(&provider) else {
        return Err(format!(
            "unknown OCR provider '{provider}' (use ollama or openai)"
        ));
    };
    let endpoint = env_or("QSS_OCR_ENDPOINT", default);
    let model = env_or("QSS_OCR_MODEL", "deepseek-ocr:3b");
    let prompt = pick_prompt(&model, &env_or("QSS_OCR_PROMPT", "auto"));
    let timeout = parse_timeout(&env_or("QSS_OCR_TIMEOUT", "120"));
    let tidy_text = !matches!(
        env_or("QSS_OCR_TIDY", "true").to_lowercase().as_str(),
        "false" | "0" | "no" | "off"
    );

    let bytes = fs::read(path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
    let image_b64 = base64::engine::general_purpose::STANDARD.encode(bytes);

    let result = Client::new(&endpoint, timeout).and_then(|c| {
        if provider == "ollama" {
            ask_ollama(&c, &endpoint, &model, &prompt, &image_b64)
        } else {
            let key_env = env_or("QSS_OCR_API_KEY_ENV", "");
            // The key itself is used as-is (not trimmed).
            let key = if key_env.is_empty() {
                String::new()
            } else {
                env::var(&key_env).unwrap_or_default()
            };
            ask_openai(&c, &endpoint, &model, &prompt, &image_b64, &key)
        }
    });
    match result {
        Ok(raw) => Ok(clean(&raw, tidy_text)),
        Err(Fail::Http(code, detail)) => Err(format!("{provider} returned HTTP {code}: {detail}")),
        Err(Fail::Net(e)) => Err(format!("could not reach {provider} at {endpoint}: {e}")),
        Err(Fail::Reply(e)) => Err(format!("unexpected reply from {provider}: {e}")),
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(text) => {
            let mut out = io::stdout().lock();
            if out
                .write_all(text.as_bytes())
                .and_then(|_| out.flush())
                .is_err()
            {
                return ExitCode::FAILURE;
            }
            ExitCode::SUCCESS
        }
        Err(msg) => {
            eprintln!("{msg}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn clean_raw(t: &str) -> String {
        clean(t, false)
    }

    #[test]
    fn tidy_headings() {
        assert_eq!(clean("## Note\ntext", true), "Note\ntext");
        assert_eq!(clean("# Title #\n\n###### Deep", true), "Title\n\nDeep");
        assert_eq!(clean("Title\n=====\nbody", true), "Title\nbody");
        assert_eq!(clean("#hashtag and C# stay", true), "#hashtag and C# stay");
        // Bash comments in code stay
        assert_eq!(
            clean("```bash\n# install\nmake  all  \n```", true),
            "```bash\n# install\nmake  all\n```"
        );
    }

    #[test]
    fn tidy_spaces() {
        assert_eq!(
            clean("  Hello   world  \n  again\u{a0}\u{a0}here", true),
            "Hello world\nagain here"
        );
        assert_eq!(clean("keep `a  b` code", true), "keep `a  b` code");
        // Relative indent survives (lists, unfenced code)
        assert_eq!(clean("   - a\n     - b\n   - c", true), "- a\n  - b\n- c");
        assert_eq!(
            clean("def f():\n    return  1", true),
            "def f():\n    return 1"
        );
        assert_eq!(clean("a\tb", true), "a b");
        // CJK ideographic space untouched
        assert_eq!(clean("中\u{3000}文", true), "中\u{3000}文");
    }

    #[test]
    fn strips_think_and_grounding() {
        assert_eq!(
            clean_raw("<think>\nhmm\n</think>\n<|ref|>a<|/ref|><|det|>[1,2]<|/det|>Hello"),
            "Hello"
        );
        assert_eq!(clean_raw("<|grounding|>x<|/grounding|>"), "x");
    }

    #[test]
    fn unwraps_outer_fence_only() {
        assert_eq!(clean_raw("```markdown\n# Hi\ntext\n```"), "# Hi\ntext");
        assert_eq!(clean_raw("```\nplain\n```  "), "plain");
        // Inner fence present: leave it alone.
        let nested = "```md\na\n```py\nx\n```\n```";
        assert_eq!(clean_raw(nested), nested);
        // Language fence (real code) stays.
        assert_eq!(clean_raw("```python\nx = 1\n```"), "```python\nx = 1\n```");
    }

    #[test]
    fn normalises_maths() {
        assert_eq!(
            clean_raw(r"a \( x^2 \) b \[ \frac{1}{2} \]"),
            "a $x^2$ b $$\\frac{1}{2}$$"
        );
        assert_eq!(clean_raw("\\[\n y \n\\]"), "$$y$$");
    }

    #[test]
    fn cuts_repeats_and_blank_runs() {
        assert_eq!(clean_raw("a\na\na\na\na\nb"), "a\na\na\nb");
        assert_eq!(clean_raw("a\n\n\n\n\nb"), "a\n\nb");
    }

    #[test]
    fn prompt_choice() {
        assert_eq!(
            pick_prompt("deepseek-ocr:3b", "auto"),
            "Convert the document to markdown."
        );
        assert_eq!(pick_prompt("qwen2.5vl:7b", "auto"), GENERAL_PROMPT);
        assert_eq!(pick_prompt("deepseek-ocr", "one\\ntwo"), "one\ntwo");
    }

    #[test]
    fn ocr_models_skip_the_chat_template() {
        let (path, p) = ollama_request("hf.co/x/DeepSeek-OCR", "Free OCR.", "aW1n");
        assert_eq!(path, "api/generate");
        assert_eq!(p["raw"], true);
        assert_eq!(p["prompt"], "[img-0]\nFree OCR.");
        let (path, p) = ollama_request("qwen2.5vl:7b", "x", "aW1n");
        assert_eq!(path, "api/chat");
        assert_eq!(p["think"], false);
    }

    #[test]
    fn image_step_error() {
        assert!(image_step_failed(
            r#"{"error":"llama-server chat error: map[code:500 message:failed to process mtmd chunk type:server_error]"}"#
        ));
        assert!(!image_step_failed(r#"{"error":"model not found"}"#));
        assert!(unfinished(&json!({"response": "", "done": false})));
        assert!(!unfinished(&json!({"response": "", "done": true})));
    }

    #[test]
    fn timeout_parse() {
        assert_eq!(parse_timeout("30"), 30.0);
        assert_eq!(parse_timeout("2.5"), 2.5);
        for bad in ["x", "0", "-1", "nan", "inf"] {
            assert_eq!(parse_timeout(bad), DEFAULT_TIMEOUT);
        }
    }
}
