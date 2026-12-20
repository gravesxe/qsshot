// Copyright (c) 2026 gravesxe
//
// This source code is licensed under the MIT license found in the
// LICENSE file in the root directory of this source tree.

//! HTTP setup shared by qss-ocr and qss-upload: an agent with per-operation
//! timeouts that honours http_proxy / https_proxy / no_proxy with the same
//! rules as Python's urllib (lowercase variable wins, no_proxy can exclude
//! hosts, domains and ports, "*" turns the proxy off).

use std::env;
use std::time::Duration;

/// Whitespace as Python's str.isspace() sees it (see ocr.rs).
fn strip(s: &str) -> &str {
    s.trim_matches(|c: char| c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c))
}

fn env_any_case(name: &str) -> Option<String> {
    [name.to_lowercase(), name.to_uppercase()]
        .iter()
        .find_map(|k| env::var(k).ok().filter(|v| !v.is_empty()))
}

/// A QSS_* setting, or its old HQF_* name (the tools were called hqf-*
/// before the rename; old setups keep working). Empty counts as unset.
pub fn qss_env(name: &str) -> Option<String> {
    let old = name.strip_prefix("QSS_").map(|rest| format!("HQF_{rest}"));
    std::iter::once(name.to_string())
        .chain(old)
        .find_map(|k| env::var(k).ok().filter(|v| !v.trim().is_empty()))
}

/// Whether `authority` (host or host:port) is excluded by a no_proxy list.
pub fn bypass_proxy(no_proxy: &str, authority: &str) -> bool {
    if no_proxy.trim() == "*" {
        return true;
    }
    let host = authority.to_lowercase();
    let host_only = match host.rsplit_once(':') {
        Some((h, port)) if port.bytes().all(|b| b.is_ascii_digit()) => h.to_string(),
        _ => host.clone(),
    };
    no_proxy
        .split(',')
        .map(|n| strip(n).trim_start_matches('.').to_lowercase())
        .filter(|n| !n.is_empty())
        .any(|name| {
            [&host_only, &host].iter().any(|h| {
                *h == &name || (h.len() > name.len() + 1 && h.ends_with(&format!(".{name}")))
            })
        })
}

fn proxy_for(url: &str) -> Option<String> {
    let (scheme, rest) = url.split_once("://")?;
    let proxy = env_any_case(&format!("{}_proxy", scheme.to_lowercase()))?;
    let authority = rest.split(['/', '?', '#']).next()?;
    let authority = authority.rsplit('@').next()?;
    if let Some(np) = env_any_case("no_proxy")
        && bypass_proxy(&np, authority)
    {
        return None;
    }
    Some(proxy)
}

/// Agent for requests to `url`, with `timeout` seconds per operation
/// (connect, each read, each write), like Python's socket timeout.
pub fn agent(url: &str, timeout: f64) -> Result<ureq::Agent, String> {
    let t = Duration::from_secs_f64(timeout);
    let mut b = ureq::AgentBuilder::new()
        .timeout_connect(t)
        .timeout_read(t)
        .timeout_write(t)
        .user_agent(concat!("qsshot/", env!("CARGO_PKG_VERSION")));
    if let Some(p) = proxy_for(url) {
        let proxy = ureq::Proxy::new(&p).map_err(|e| format!("bad proxy '{p}': {e}"))?;
        b = b.proxy(proxy);
    }
    Ok(b.build())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn no_proxy_rules() {
        assert!(bypass_proxy("*", "example.com"));
        assert!(bypass_proxy("localhost,127.0.0.1", "localhost:11434"));
        assert!(bypass_proxy(" .example.com ", "api.example.com"));
        assert!(bypass_proxy("example.com", "EXAMPLE.com:443"));
        assert!(!bypass_proxy("example.com", "badexample.com"));
        assert!(!bypass_proxy("", "localhost"));
    }
}
