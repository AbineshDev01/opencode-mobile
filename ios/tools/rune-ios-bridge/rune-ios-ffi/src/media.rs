//! Pre-filters `@media (prefers-color-scheme: light|dark)` rules inside SVG `<style>` blocks
//! so `usvg` / `simplecss` applies the requested appearance while reporting whether the stylesheet
//! declared any `prefers-color-scheme` queries.

/// Evaluates `@media (prefers-color-scheme: ...)` blocks in `css` for the requested `dark` mode.
/// Returns `(filtered_css, is_theme_adaptive)`.
pub(crate) fn filter_prefers_color_scheme(css: &str, dark: bool) -> (String, bool) {
    let bytes = css.as_bytes();
    let has_needle = contains_ascii_icase(bytes, b"prefers-color-scheme");
    let has_root = contains_ascii_icase(bytes, b":root");
    if !has_needle && !has_root {
        return (css.to_owned(), false);
    }

    let mut adaptive = false;
    let mut out = String::with_capacity(css.len());
    filter_slice(css, dark, &mut adaptive, &mut out, 0);
    (replace_root_pseudo(&out), adaptive)
}

const MAX_MEDIA_NESTING: usize = 8;

fn filter_slice(css: &str, dark: bool, adaptive: &mut bool, out: &mut String, depth: usize) {
    let b = css.as_bytes();
    let mut i = 0usize;
    let mut copied = 0usize;

    while i < b.len() {
        // Skip CSS comments.
        if i + 1 < b.len() && b[i] == b'/' && b[i + 1] == b'*' {
            i = skip_comment(b, i + 2);
            continue;
        }
        // Skip quoted strings.
        if b[i] == b'"' || b[i] == b'\'' {
            i = skip_string(b, i);
            continue;
        }
        if b[i] == b'@' && starts_with_icase(&b[i..], b"@media") {
            let after_kw = i + 6;
            let boundary = b.get(after_kw).copied().is_some_and(|c| {
                c.is_ascii_whitespace() || c == b'(' || c == b'/'
            });
            if boundary {
                let rule_start = i;
                if let Some((prelude_end, block_end)) = find_at_rule_block(b, &mut i, after_kw) {
                    let prelude = &css[after_kw..prelude_end];
                    if contains_ascii_icase(prelude.as_bytes(), b"prefers-color-scheme") {
                        *adaptive = true;
                        out.push_str(&css[copied..rule_start]);
                        if eval_media_query_list(prelude, dark) && depth < MAX_MEDIA_NESTING {
                            let body = &css[prelude_end + 1..block_end - 1];
                            filter_slice(body, dark, adaptive, out, depth + 1);
                            out.push('\n');
                        }
                        copied = block_end;
                        i = block_end;
                        continue;
                    }
                    i = block_end;
                }
                continue;
            }
        }
        i += 1;
    }
    out.push_str(&css[copied..]);
}

fn eval_media_query_list(prelude: &str, dark: bool) -> bool {
    // Strip comments inside prelude before evaluating.
    let clean = strip_comments(prelude);
    for query in clean.split(',') {
        let q = query.trim();
        if q.is_empty() {
            continue;
        }
        if eval_single_query(q, dark) {
            return true;
        }
    }
    false
}

fn eval_single_query(query: &str, dark: bool) -> bool {
    let lower = query.to_ascii_lowercase();
    let trimmed = lower.trim();
    let (negated, rest) = if let Some(r) = trimmed.strip_prefix("not ") {
        (true, r.trim())
    } else if let Some(r) = trimmed.strip_prefix("only ") {
        (false, r.trim())
    } else {
        (false, trimmed)
    };

    let mut matched = true;
    // Check explicit media type if present before `and` or end.
    let first_tok = rest.split(|c: char| c.is_ascii_whitespace() || c == '(').next().unwrap_or("");
    if matches!(first_tok, "print" | "speech") {
        matched = false;
    }

    // Evaluate every parenthesized `(prefers-color-scheme: ...)` feature in the query.
    let bytes = rest.as_bytes();
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'(' {
            let start = i + 1;
            let mut depth = 1usize;
            let mut j = start;
            while j < bytes.len() && depth > 0 {
                if bytes[j] == b'(' {
                    depth += 1;
                } else if bytes[j] == b')' {
                    depth -= 1;
                }
                j += 1;
            }
            if depth == 0 {
                let inner = rest[start..j - 1].trim();
                if let Some((feat, val)) = inner.split_once(':') {
                    if feat.trim() == "prefers-color-scheme" {
                        let v = val.trim();
                        let cond = match v {
                            "dark" => dark,
                            "light" => !dark,
                            _ => false,
                        };
                        matched &= cond;
                    }
                } else if inner == "prefers-color-scheme" {
                    // Boolean media feature context: true since a scheme is always active.
                    matched &= true;
                }
            }
            i = j;
        } else {
            i += 1;
        }
    }

    if negated { !matched } else { matched }
}

/// Replaces standalone `:root` pseudo-classes in selector position with `svg` because
/// `simplecss` does not match `:root` against the root `<svg>` element.
fn replace_root_pseudo(css: &str) -> String {
    let b = css.as_bytes();
    if !contains_ascii_icase(b, b":root") {
        return css.to_owned();
    }
    let mut out = String::with_capacity(css.len());
    let mut i = 0usize;
    let mut copied = 0usize;
    let mut brace_depth = 0usize;
    while i < b.len() {
        if i + 1 < b.len() && b[i] == b'/' && b[i + 1] == b'*' {
            i = skip_comment(b, i + 2);
            continue;
        }
        if b[i] == b'"' || b[i] == b'\'' {
            i = skip_string(b, i);
            continue;
        }
        if b[i] == b'{' {
            brace_depth += 1;
            i += 1;
            continue;
        }
        if b[i] == b'}' {
            brace_depth = brace_depth.saturating_sub(1);
            i += 1;
            continue;
        }
        if brace_depth == 0 && starts_with_icase(&b[i..], b":root") {
            let prev_ok = i == 0 || !is_ident_char(b[i - 1]);
            let next_ok = b.get(i + 5).copied().is_none_or(|c| !is_ident_char(c));
            if prev_ok && next_ok {
                out.push_str(&css[copied..i]);
                out.push_str("svg");
                i += 5;
                copied = i;
                continue;
            }
        }
        i += 1;
    }
    out.push_str(&css[copied..]);
    out
}

fn find_at_rule_block(b: &[u8], cursor: &mut usize, mut i: usize) -> Option<(usize, usize)> {
    while i < b.len() {
        if i + 1 < b.len() && b[i] == b'/' && b[i + 1] == b'*' {
            i = skip_comment(b, i + 2);
            continue;
        }
        if b[i] == b'"' || b[i] == b'\'' {
            i = skip_string(b, i);
            continue;
        }
        if b[i] == b';' {
            *cursor = i + 1;
            return None;
        }
        if b[i] == b'{' {
            let prelude_end = i;
            let mut depth = 1usize;
            i += 1;
            while i < b.len() && depth > 0 {
                if i + 1 < b.len() && b[i] == b'/' && b[i + 1] == b'*' {
                    i = skip_comment(b, i + 2);
                    continue;
                }
                if b[i] == b'"' || b[i] == b'\'' {
                    i = skip_string(b, i);
                    continue;
                }
                if b[i] == b'{' {
                    depth += 1;
                } else if b[i] == b'}' {
                    depth -= 1;
                }
                i += 1;
            }
            *cursor = i;
            return if depth == 0 { Some((prelude_end, i)) } else { None };
        }
        i += 1;
    }
    *cursor = b.len();
    None
}

fn strip_comments(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = String::with_capacity(s.len());
    let mut i = 0usize;
    let mut copied = 0usize;
    while i + 1 < b.len() {
        if b[i] == b'/' && b[i + 1] == b'*' {
            out.push_str(&s[copied..i]);
            i = skip_comment(b, i + 2);
            out.push(' ');
            copied = i;
            continue;
        }
        i += 1;
    }
    out.push_str(&s[copied..]);
    out
}

fn skip_comment(b: &[u8], mut i: usize) -> usize {
    while i + 1 < b.len() {
        if b[i] == b'*' && b[i + 1] == b'/' {
            return i + 2;
        }
        i += 1;
    }
    b.len()
}

fn skip_string(b: &[u8], start: usize) -> usize {
    let quote = b[start];
    let mut i = start + 1;
    while i < b.len() {
        if b[i] == b'\\' {
            i = (i + 2).min(b.len());
            continue;
        }
        if b[i] == quote {
            return i + 1;
        }
        i += 1;
    }
    b.len()
}

fn starts_with_icase(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.len() >= needle.len() && haystack[..needle.len()].eq_ignore_ascii_case(needle)
}

fn contains_ascii_icase(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|w| w.eq_ignore_ascii_case(needle))
}

fn is_ident_char(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_' || b == b'-'
}
