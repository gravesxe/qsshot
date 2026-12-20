// Copyright (c) 2026 Ronin-CK
//
// This source code is licensed under the MIT license found in the
// LICENSE file in the root directory of this source tree.

//! Noctalia `wallpaperChange` hook: copy Noctalia's colours into the
//! qsshot user config.
//!
//! Reads  $XDG_CONFIG_HOME/noctalia/colors.json
//! Writes $XDG_CONFIG_HOME/qsshot/config.toml
//! ($XDG_CONFIG_HOME defaults to ~/.config.)
//!
//! Only keys already present in the user config are changed; every other
//! line is kept as it is. The file is replaced atomically, so the overlay's
//! live reload never sees half a file.

use std::env;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use serde_json::{Map, Value};

/// (section, key) -> Noctalia colour name. Section "" is the top level.
const COLOR_MAPPING: &[(&str, &str, &str)] = &[
    ("", "accent", "mPrimary"),
    ("", "accentText", "mOnPrimary"),
    // ("bar", "background", "mSurface"),
    ("bar", "border", "mOutline"),
    ("bar", "text", "mOnSurfaceVariant"),
    // ("toggle", "background", "mSurfaceVariant"),
    ("toggle", "edit", "mSecondary"),
    ("toggle", "temp", "mTertiary"),
    ("toggle", "lens", "mOnPrimary"),
    ("toggle", "ocr", "mOnPrimary"),
    ("share", "connected", "mPrimary"),
    ("share", "errorBackground", "mError"),
    ("share", "errorIcon", "mOnError"),
    ("share", "pending", "mOutline"),
];

fn config_home() -> Option<PathBuf> {
    match env::var_os("XDG_CONFIG_HOME") {
        Some(d) if !d.is_empty() => Some(PathBuf::from(d)),
        _ => env::home_dir().map(|h| h.join(".config")),
    }
}

/// A colour value we can write inside a TOML basic string without escaping.
fn safe_value(s: &str) -> bool {
    !s.is_empty() && !s.chars().any(|c| c == '"' || c == '\\' || c.is_control())
}

/// Rewrite mapped keys in `toml`. Returns the new text and a log line per change.
fn rewrite(toml: &str, colors: &Map<String, Value>) -> (String, Vec<String>) {
    let mut out = String::with_capacity(toml.len());
    let mut log = Vec::new();
    // None until the first [section]; a mapping with "" only matches the top level.
    let mut section: Option<&str> = None;

    for line in toml.split_inclusive('\n') {
        let stripped = line.trim();
        if stripped.len() >= 2 && stripped.starts_with('[') && stripped.ends_with(']') {
            section = Some(&stripped[1..stripped.len() - 1]);
            out.push_str(line);
            continue;
        }
        if stripped.contains('=') && !stripped.starts_with('#') {
            let key = stripped.split('=').next().unwrap_or("").trim();
            let target = COLOR_MAPPING
                .iter()
                .find(|(sec, k, _)| {
                    *k == key
                        && match section {
                            None => sec.is_empty(),
                            Some(s) => !sec.is_empty() && s == *sec,
                        }
                })
                .map(|(_, _, t)| *t);
            if let Some(target) = target {
                match colors.get(target) {
                    Some(Value::String(c)) if safe_value(c) => {
                        out.push_str(&format!("{key} = \"{c}\"\n"));
                        let where_ = section.map(|s| format!("[{s}] ")).unwrap_or_default();
                        log.push(format!("Updated {where_}{key} to {c} ({target})"));
                        continue;
                    }
                    Some(Value::String(c)) if !c.is_empty() => {
                        eprintln!("Skipped {key}: {target} has an unusable value {c:?}");
                    }
                    _ => {}
                }
            }
        }
        out.push_str(line);
    }
    (out, log)
}

/// Replace `path` atomically, writing through a symlink to its target and
/// keeping the file's permissions.
fn write_atomic(path: &Path, text: &str) -> std::io::Result<()> {
    let target = fs::canonicalize(path)?;
    let dir = target.parent().unwrap_or(Path::new("."));
    let name = target
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("config.toml");
    let tmp = dir.join(format!(".{name}.qss-{}.tmp", std::process::id()));
    let result = (|| {
        let mut f = fs::File::create(&tmp)?;
        f.write_all(text.as_bytes())?;
        f.sync_all()?;
        fs::set_permissions(&tmp, fs::metadata(&target)?.permissions())?;
        fs::rename(&tmp, &target)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}

fn run() -> Result<(), String> {
    let base =
        config_home().ok_or("cannot find the config directory (set HOME or XDG_CONFIG_HOME)")?;
    let colors_path = base.join("noctalia/colors.json");
    let theme_path = base.join("qsshot/config.toml");

    let colors: Value = fs::read_to_string(&colors_path)
        .map_err(|e| e.to_string())
        .and_then(|s| serde_json::from_str(&s).map_err(|e| e.to_string()))
        .map_err(|e| format!("Error reading {}: {e}", colors_path.display()))?;
    let colors = colors
        .as_object()
        .ok_or_else(|| format!("Error reading {}: not a JSON object", colors_path.display()))?;

    let toml = fs::read_to_string(&theme_path)
        .map_err(|e| format!("Error reading {}: {e}", theme_path.display()))?;

    let (new_toml, log) = rewrite(&toml, colors);
    for line in log {
        println!("{line}");
    }
    write_atomic(&theme_path, &new_toml)
        .map_err(|e| format!("Error writing {}: {e}", theme_path.display()))?;
    println!("Successfully updated {}", theme_path.display());
    Ok(())
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(msg) => {
            eprintln!("{msg}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn colors() -> Map<String, Value> {
        serde_json::from_str(
            r##"{"mPrimary":"#112233","mOutline":"#445566","mError":"bad\"q","mOnPrimary":""}"##,
        )
        .unwrap()
    }

    #[test]
    fn rewrites_only_mapped_keys() {
        let src = "accent = \"#000000\" # c\nother = 1\n[bar]\n  border=\"x\"\ntext = \"y\"\n[share]\nconnected = \"z\"\nerrorBackground = \"e\"\n# accent = \"keep\"\naccent = \"sec\"";
        let (out, log) = rewrite(src, &colors());
        assert_eq!(
            out,
            "accent = \"#112233\"\nother = 1\n[bar]\nborder = \"#445566\"\ntext = \"y\"\n[share]\nconnected = \"#112233\"\nerrorBackground = \"e\"\n# accent = \"keep\"\naccent = \"sec\""
        );
        assert_eq!(log.len(), 3);
    }

    #[test]
    fn empty_value_and_no_trailing_newline() {
        let (out, log) = rewrite("accentText = \"a\"", &colors());
        assert_eq!(out, "accentText = \"a\"");
        assert!(log.is_empty());
    }

    #[test]
    fn empty_section_is_not_top_level() {
        let (out, _) = rewrite("[]\naccent = \"a\"\n", &colors());
        assert_eq!(out, "[]\naccent = \"a\"\n");
    }
}
