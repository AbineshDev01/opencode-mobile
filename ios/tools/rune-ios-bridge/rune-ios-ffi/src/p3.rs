//! Display P3 color pipeline preprocessor for SVG text.
//!
//! `tiny-skia` blends raw 8-bit premultiplied RGBA channels with no ICC profile. We tag the final
//! `CGImage` with `CGColorSpace.displayP3`, so this preprocessor maps every color inside SVG paint
//! attributes (`fill`, `stroke`, `stop-color`, `flood-color`, `lighting-color`, `color`), inline
//! `style="..."` declarations, and `<style>` stylesheets into Display P3 channel values:
//! - `color(display-p3 r g b [/ a])` passes straight through to `rgb()`/`rgba()`.
//! - `color(srgb r g b [/ a])` and all standard sRGB notations (`#hex`, `rgb()`, `rgba()`,
//!   `hsl()`, `hsla()`, CSS named colors) convert via the exact W3C CSS Color 4 linear
//!   sRGB -> linear Display P3 matrix written in difference form (D65 neutral axis is bit-exact).

use std::borrow::Cow;
use std::fmt::Write;
use std::str::FromStr;

use crate::{media, ImageError};

/// Charge conservative byte-pass bounds before preprocessing allocations.
struct WorkBudget(usize);
impl WorkBudget {
    fn charge(&mut self, bytes: usize, passes: usize) -> Result<(), ImageError> {
        self.0 = self.0.checked_sub(bytes.saturating_mul(passes))
            .ok_or_else(|| ImageError("SVG preprocessing work budget exceeded".into()))?;
        Ok(())
    }
}

/// Rewrites `@media (prefers-color-scheme)` and maps all SVG paint/color values to Display P3.
/// Returns `(rewritten_svg, is_theme_adaptive)`.
pub(crate) fn preprocess_svg(text: &str, dark: bool) -> Result<(String, bool), ImageError> {
    let mut work = WorkBudget(32 << 20);
    work.charge(text.len(), 2)?;
    let b = text.as_bytes();
    let mut out = String::with_capacity(text.len() + 64);
    let mut i = 0usize;
    let mut copied = 0usize;
    let mut adaptive = false;

    while i < b.len() {
        if b[i] != b'<' {
            i += 1;
            continue;
        }
        // XML comment <!-- ... -->
        if b[i..].starts_with(b"<!--") {
            let end = find_subslice(b, i + 4, b"-->").map(|p| p + 3).unwrap_or(b.len());
            i = end;
            continue;
        }
        // CDATA <![CDATA[ ... ]]>
        if b[i..].starts_with(b"<![CDATA[") {
            let end = find_subslice(b, i + 9, b"]]>").map(|p| p + 3).unwrap_or(b.len());
            i = end;
            continue;
        }
        // Processing instruction <? ... ?>
        if b[i..].starts_with(b"<?") {
            let end = find_subslice(b, i + 2, b"?>").map(|p| p + 2).unwrap_or(b.len());
            i = end;
            continue;
        }
        // Declaration <!DOCTYPE ...> etc.
        if b[i..].starts_with(b"<!") {
            i = skip_xml_decl(b, i + 2);
            continue;
        }
        // Closing tag </...>
        if b[i..].starts_with(b"</") {
            let end = find_byte(b, i + 2, b'>').map(|p| p + 1).unwrap_or(b.len());
            i = end;
            continue;
        }

        // Open tag <name ...>
        let name_start = i + 1;
        let mut name_end = name_start;
        while name_end < b.len() && is_xml_name_byte(b[name_end]) {
            name_end += 1;
        }
        if name_end == name_start {
            i += 1;
            continue;
        }
        let tag_name = &text[name_start..name_end];
        let tag_local = tag_name.rsplit_once(':').map(|(_, l)| l).unwrap_or(tag_name);

        let Some((tag_end, self_closing)) = find_tag_end(b, name_end) else {
            break;
        };

        // Rewrite attributes on this open tag if any need changes.
        let attrs_str = &text[name_end..tag_end - if self_closing { 2 } else { 1 }];
        work.charge(attrs_str.len(), 8)?;
        if let Cow::Owned(rewritten_attrs) = rewrite_tag_attributes(attrs_str) {
            out.push_str(&text[copied..name_end]);
            out.push_str(&rewritten_attrs);
            if self_closing {
                out.push_str("/>");
            } else {
                out.push('>');
            }
            copied = tag_end;
        }

        // Handle <style> element body.
        if !self_closing && tag_local.eq_ignore_ascii_case("style") {
            if let Some((body_end, close_end)) = find_style_close(b, tag_end) {
                let raw_body = &text[tag_end..body_end];
                work.charge(raw_body.len(), 32)?;
                let decoded_css = decode_style_body(raw_body);
                let (filtered_css, is_ad) = media::filter_prefers_color_scheme(&decoded_css, dark);
                if is_ad {
                    adaptive = true;
                }
                let p3_css = rewrite_stylesheet_colors(&filtered_css);
                out.push_str(&text[copied..tag_end]);
                write_style_body(&mut out, &p3_css);
                out.push_str(&text[body_end..close_end]);
                copied = close_end;
                i = close_end;
                continue;
            } else {
                break;
            }
        }

        i = tag_end;
    }

    out.push_str(&text[copied..]);
    Ok((out, adaptive))
}

/// Converts gamma-encoded sRGB channels in `0..=1` to gamma-encoded 8-bit Display P3 channels.
///
/// Exact W3C CSS Color 4 linear sRGB -> linear Display P3 matrix (inverse of Display P3 -> sRGB),
/// written in difference form so the D65 neutral axis (`r == g == b`) is bit-exact for all 256 levels.
pub(crate) fn srgb_to_display_p3(r: f64, g: f64, b: f64) -> (u8, u8, u8) {
    let sr = transfer_to_linear(r.clamp(0.0, 1.0));
    let sg = transfer_to_linear(g.clamp(0.0, 1.0));
    let sb = transfer_to_linear(b.clamp(0.0, 1.0));

    let pr = sr + 0.1775380312737956 * (sg - sr);
    let pg = sg + 0.0331941988504691 * (sr - sg);
    let pb = sb + 0.0170826307211200 * (sr - sb) + 0.0723974406635325 * (sg - sb);

    (encode_transfer_u8(pr), encode_transfer_u8(pg), encode_transfer_u8(pb))
}

#[inline]
fn srgb_u8_to_display_p3(r: u8, g: u8, b: u8) -> (u8, u8, u8) {
    if r == g && g == b {
        return (r, g, b);
    }
    srgb_to_display_p3(f64::from(r) / 255.0, f64::from(g) / 255.0, f64::from(b) / 255.0)
}

#[inline]
fn transfer_to_linear(c: f64) -> f64 {
    if c <= 0.04045 {
        c / 12.92
    } else {
        ((c + 0.055) / 1.055).powf(2.4)
    }
}

#[inline]
fn encode_transfer_u8(lin: f64) -> u8 {
    let c = lin.clamp(0.0, 1.0);
    let gamma = if c <= 0.0031308 {
        12.92 * c
    } else {
        1.055 * c.powf(1.0 / 2.4) - 0.055
    };
    (gamma.clamp(0.0, 1.0) * 255.0).round() as u8
}

#[inline]
fn is_color_property(name: &str) -> bool {
    name.eq_ignore_ascii_case("fill")
        || name.eq_ignore_ascii_case("stroke")
        || name.eq_ignore_ascii_case("stop-color")
        || name.eq_ignore_ascii_case("flood-color")
        || name.eq_ignore_ascii_case("lighting-color")
        || name.eq_ignore_ascii_case("color")
}

fn rewrite_tag_attributes(attrs: &str) -> Cow<'_, str> {
    let b = attrs.as_bytes();
    let mut i = 0usize;
    let mut copied = 0usize;
    let mut out: Option<String> = None;

    while i < b.len() {
        while i < b.len() && b[i].is_ascii_whitespace() {
            i += 1;
        }
        if i >= b.len() {
            break;
        }
        let name_start = i;
        while i < b.len() && is_xml_name_byte(b[i]) {
            i += 1;
        }
        let name_end = i;
        if name_end == name_start {
            i += 1;
            continue;
        }
        while i < b.len() && b[i].is_ascii_whitespace() {
            i += 1;
        }
        if i >= b.len() || b[i] != b'=' {
            continue;
        }
        i += 1;
        while i < b.len() && b[i].is_ascii_whitespace() {
            i += 1;
        }
        if i >= b.len() || (b[i] != b'"' && b[i] != b'\'') {
            continue;
        }
        let quote = b[i];
        let val_start = i + 1;
        let Some(val_end) = find_byte(b, val_start, quote) else {
            break;
        };
        let attr_name = &attrs[name_start..name_end];
        let raw_val = &attrs[val_start..val_end];

        let replacement: Option<String> = if attr_name.eq_ignore_ascii_case("style") {
            let decoded = decode_xml_entities(raw_val);
            match rewrite_css_declarations(&decoded) {
                Cow::Owned(new_css) => Some(escape_xml_attr(&new_css, quote)),
                Cow::Borrowed(_) => None,
            }
        } else if is_color_property(attr_name) {
            let decoded = decode_xml_entities(raw_val);
            match rewrite_paint_value(&decoded) {
                Cow::Owned(new_val) => Some(escape_xml_attr(&new_val, quote)),
                Cow::Borrowed(_) => None,
            }
        } else {
            None
        };

        if let Some(rep) = replacement {
            let buf = out.get_or_insert_with(|| String::with_capacity(attrs.len() + 32));
            buf.push_str(&attrs[copied..val_start]);
            buf.push_str(&rep);
            copied = val_end;
        }
        i = val_end + 1;
    }

    match out {
        Some(mut buf) => {
            buf.push_str(&attrs[copied..]);
            Cow::Owned(buf)
        }
        None => Cow::Borrowed(attrs),
    }
}

fn rewrite_stylesheet_colors(css: &str) -> String {
    let b = css.as_bytes();
    let mut out = String::with_capacity(css.len() + 32);
    let mut i = 0;
    let mut copied = 0;
    // Each byte is scanned once. Only innermost blocks contain declarations.
    let mut blocks: Vec<(usize, bool)> = Vec::new();
    while i < b.len() {
        if b[i..].starts_with(b"/*") {
            i = skip_css_comment(b, i + 2);
            continue;
        }
        if b[i] == b'"' || b[i] == b'\'' {
            i = skip_css_string(b, i);
            continue;
        }
        match b[i] {
            b'{' => {
                if let Some(parent) = blocks.last_mut() { parent.1 = true; }
                blocks.push((i + 1, false));
            }
            b'}' => {
                if let Some((start, false)) = blocks.pop() {
                    if let Cow::Owned(rewritten) = rewrite_css_declarations(&css[start..i]) {
                        out.push_str(&css[copied..start]);
                        out.push_str(&rewritten);
                        copied = i;
                    }
                }
            }
            _ => {}
        }
        i += 1;
    }
    out.push_str(&css[copied..]);
    out
}

fn rewrite_css_declarations(decls: &str) -> Cow<'_, str> {
    let b = decls.as_bytes();
    let mut i = 0usize;
    let mut copied = 0usize;
    let mut out: Option<String> = None;

    while i < b.len() {
        // Find next declaration bounded by ';' at paren depth 0.
        let decl_start = i;
        let mut colon: Option<usize> = None;
        let mut paren = 0usize;
        while i < b.len() {
            if i + 1 < b.len() && b[i] == b'/' && b[i + 1] == b'*' {
                i = skip_css_comment(b, i + 2);
                continue;
            }
            if b[i] == b'"' || b[i] == b'\'' {
                i = skip_css_string(b, i);
                continue;
            }
            if b[i] == b'(' {
                paren += 1;
            } else if b[i] == b')' {
                paren = paren.saturating_sub(1);
            } else if b[i] == b':' && paren == 0 && colon.is_none() {
                colon = Some(i);
            } else if b[i] == b';' && paren == 0 {
                break;
            }
            i += 1;
        }
        let decl_end = i;
        if let Some(c) = colon {
            let prop = strip_css_comments_trimmed(&decls[decl_start..c]);
            if is_color_property(&prop) {
                let raw_val = &decls[c + 1..decl_end];
                let clean_val = strip_css_comments_trimmed(raw_val);
                if let Cow::Owned(rewritten) = rewrite_paint_value(&clean_val) {
                    let buf = out.get_or_insert_with(|| String::with_capacity(decls.len() + 32));
                    buf.push_str(&decls[copied..c + 1]);
                    buf.push(' ');
                    buf.push_str(&rewritten);
                    copied = decl_end;
                }
            }
        }
        if i < b.len() && b[i] == b';' {
            i += 1;
        }
    }

    match out {
        Some(mut buf) => {
            buf.push_str(&decls[copied..]);
            Cow::Owned(buf)
        }
        None => Cow::Borrowed(decls),
    }
}

/// Rewrites a single SVG paint / color value (including optional `url(#id)` prefix and
/// optional `!important` suffix) into Display P3 `rgb()` / `rgba()`.
pub(crate) fn rewrite_paint_value(raw: &str) -> Cow<'_, str> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Cow::Borrowed(raw);
    }

    let (body, important) = split_important(trimmed);

    // Paint server with optional fallback color: `url(#id) fallback`
    if body.as_bytes().get(..4).is_some_and(|v| v.eq_ignore_ascii_case(b"url(")) {
        if let Some(close) = find_matching_rparen(body.as_bytes(), 3) {
            let url_part = &body[..close + 1];
            let fallback = body[close + 1..].trim();
            if fallback.is_empty() {
                return Cow::Borrowed(raw);
            }
            if let Some(p3_fb) = convert_single_color(fallback) {
                let mut s = String::with_capacity(url_part.len() + p3_fb.len() + 12);
                s.push_str(url_part);
                s.push(' ');
                s.push_str(&p3_fb);
                if important {
                    s.push_str(" !important");
                }
                return Cow::Owned(s);
            }
            return Cow::Borrowed(raw);
        }
        return Cow::Borrowed(raw);
    }

    if let Some(p3) = convert_single_color(body) {
        if !important && p3 == trimmed {
            return Cow::Borrowed(raw);
        }
        let mut s = p3;
        if important {
            s.push_str(" !important");
        }
        return Cow::Owned(s);
    }

    Cow::Borrowed(raw)
}

fn convert_single_color(token: &str) -> Option<String> {
    let t = token.trim();
    if t.is_empty() {
        return None;
    }
    if t.eq_ignore_ascii_case("none")
        || t.eq_ignore_ascii_case("currentcolor")
        || t.eq_ignore_ascii_case("transparent")
        || t.eq_ignore_ascii_case("inherit")
        || t.eq_ignore_ascii_case("context-fill")
        || t.eq_ignore_ascii_case("context-stroke")
    {
        return None;
    }

    // CSS Color 4: color(display-p3 r g b [/ a]) and color(srgb r g b [/ a])
    if t.as_bytes().get(..6).is_some_and(|v| v.eq_ignore_ascii_case(b"color(")) {
        let (space, r, g, b, alpha) = parse_color_fn(t)?;
        let (pr, pg, pb) = match space {
            ColorFnSpace::DisplayP3 => (
                (r.clamp(0.0, 1.0) * 255.0).round() as u8,
                (g.clamp(0.0, 1.0) * 255.0).round() as u8,
                (b.clamp(0.0, 1.0) * 255.0).round() as u8,
            ),
            ColorFnSpace::SRGB => srgb_to_display_p3(r, g, b),
        };
        return Some(format_css_rgba(pr, pg, pb, alpha));
    }

    // Standard sRGB colors via svgtypes::Color (#hex, rgb, rgba, hsl, hsla, 148 CSS named colors).
    if let Ok(c) = svgtypes::Color::from_str(t) {
        let (pr, pg, pb) = srgb_u8_to_display_p3(c.red, c.green, c.blue);
        if pr == c.red && pg == c.green && pb == c.blue {
            // Exact neutral grey (or already identical): no rewrite needed!
            return None;
        }
        let alpha = if c.alpha < 255 {
            Some(f64::from(c.alpha) / 255.0)
        } else {
            None
        };
        return Some(format_css_rgba(pr, pg, pb, alpha));
    }

    None
}

enum ColorFnSpace {
    DisplayP3,
    SRGB,
}

fn parse_color_fn(text: &str) -> Option<(ColorFnSpace, f64, f64, f64, Option<f64>)> {
    let bytes = text.as_bytes();
    let mut pos = skip_ws(bytes, 6);
    let space = if starts_with_icase(&bytes[pos..], b"display-p3") {
        pos += b"display-p3".len();
        ColorFnSpace::DisplayP3
    } else if starts_with_icase(&bytes[pos..], b"srgb") {
        pos += b"srgb".len();
        ColorFnSpace::SRGB
    } else {
        return None;
    };
    let after_space = skip_ws(bytes, pos);
    if after_space == pos {
        return None;
    }
    pos = after_space;

    let (r, next) = parse_component(text, pos)?;
    pos = skip_ws(bytes, next);
    if pos == next {
        return None;
    }
    let (g, next) = parse_component(text, pos)?;
    pos = skip_ws(bytes, next);
    if pos == next {
        return None;
    }
    let (b, next) = parse_component(text, pos)?;
    pos = skip_ws(bytes, next);

    let alpha = if bytes.get(pos) == Some(&b'/') {
        pos = skip_ws(bytes, pos + 1);
        let (a, next) = parse_component(text, pos)?;
        pos = skip_ws(bytes, next);
        Some(a.clamp(0.0, 1.0))
    } else {
        None
    };

    if bytes.get(pos) != Some(&b')') {
        return None;
    }
    pos = skip_ws(bytes, pos + 1);
    if pos != bytes.len() {
        return None;
    }
    Some((space, r, g, b, alpha))
}

fn parse_component(text: &str, pos: usize) -> Option<(f64, usize)> {
    let bytes = text.as_bytes();
    if starts_with_icase(&bytes[pos..], b"none") {
        let end = pos + 4;
        if is_component_terminator(bytes.get(end).copied()) {
            return Some((0.0, end));
        }
        return None;
    }
    let (mut val, mut end) = parse_css_number(text, pos)?;
    if bytes.get(end) == Some(&b'%') {
        val /= 100.0;
        end += 1;
    }
    if !is_component_terminator(bytes.get(end).copied()) {
        return None;
    }
    Some((val, end))
}

fn parse_css_number(text: &str, start: usize) -> Option<(f64, usize)> {
    let bytes = text.as_bytes();
    let mut i = start;
    if i < bytes.len() && (bytes[i] == b'+' || bytes[i] == b'-') {
        i += 1;
    }
    let int_start = i;
    while i < bytes.len() && bytes[i].is_ascii_digit() {
        i += 1;
    }
    let has_int = i > int_start;
    let mut has_frac = false;
    if i < bytes.len() && bytes[i] == b'.' {
        let frac_start = i + 1;
        let mut j = frac_start;
        while j < bytes.len() && bytes[j].is_ascii_digit() {
            j += 1;
        }
        if j > frac_start {
            has_frac = true;
            i = j;
        }
    }
    if !has_int && !has_frac {
        return None;
    }
    if i < bytes.len() && (bytes[i] == b'e' || bytes[i] == b'E') {
        let mut j = i + 1;
        if j < bytes.len() && (bytes[j] == b'+' || bytes[j] == b'-') {
            j += 1;
        }
        let exp_start = j;
        while j < bytes.len() && bytes[j].is_ascii_digit() {
            j += 1;
        }
        if j > exp_start {
            i = j;
        }
    }
    let val: f64 = text[start..i].parse().ok()?;
    if !val.is_finite() {
        return None;
    }
    Some((val, i))
}

fn format_css_rgba(r: u8, g: u8, b: u8, alpha: Option<f64>) -> String {
    let mut out = String::with_capacity(24);
    match alpha.map(|v| v.clamp(0.0, 1.0)) {
        Some(a) if ((a * 255.0).round() as u8) < 255 => {
            let mut s = format!("{a:.4}");
            while s.ends_with('0') {
                s.pop();
            }
            if s.ends_with('.') {
                s.pop();
            }
            let _ = write!(out, "rgba({r},{g},{b},{s})");
        }
        _ => {
            let _ = write!(out, "rgb({r},{g},{b})");
        }
    }
    out
}

fn split_important(s: &str) -> (&str, bool) {
    let trimmed = s.trim_end();
    if trimmed.len() >= 10 {
        let lower_tail = &trimmed.as_bytes()[trimmed.len() - 9..];
        if lower_tail.eq_ignore_ascii_case(b"important") {
            let before = trimmed[..trimmed.len() - 9].trim_end();
            if let Some(stripped) = before.strip_suffix('!') {
                return (stripped.trim_end(), true);
            }
        }
    }
    (trimmed, false)
}

fn decode_style_body(raw: &str) -> String {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix("<![CDATA[") {
        if let Some(inner) = rest.strip_suffix("]]>") {
            return inner.to_owned();
        }
    }
    decode_xml_entities(raw).into_owned()
}

fn write_style_body(out: &mut String, css: &str) {
    if !css.contains("]]>") && (css.contains('<') || css.contains('&')) {
        out.push_str("<![CDATA[");
        out.push_str(css);
        out.push_str("]]>");
    } else {
        for ch in css.chars() {
            match ch {
                '&' => out.push_str("&amp;"),
                '<' => out.push_str("&lt;"),
                _ => out.push(ch),
            }
        }
    }
}

fn decode_xml_entities(s: &str) -> Cow<'_, str> {
    if !s.contains('&') {
        return Cow::Borrowed(s);
    }
    let mut out = String::with_capacity(s.len());
    let b = s.as_bytes();
    let mut i = 0usize;
    let mut copied = 0usize;
    while i < b.len() {
        if b[i] == b'&' {
            if let Some(semi) = find_byte(b, i + 1, b';') {
                let ent = &s[i + 1..semi];
                let decoded: Option<char> = match ent {
                    "amp" => Some('&'),
                    "lt" => Some('<'),
                    "gt" => Some('>'),
                    "quot" => Some('"'),
                    "apos" => Some('\''),
                    _ if ent.starts_with("#x") || ent.starts_with("#X") => {
                        u32::from_str_radix(&ent[2..], 16).ok().and_then(char::from_u32)
                    }
                    _ if ent.starts_with('#') => {
                        ent[1..].parse::<u32>().ok().and_then(char::from_u32)
                    }
                    _ => None,
                };
                if let Some(ch) = decoded {
                    out.push_str(&s[copied..i]);
                    out.push(ch);
                    i = semi + 1;
                    copied = i;
                    continue;
                }
            }
        }
        i += 1;
    }
    out.push_str(&s[copied..]);
    Cow::Owned(out)
}

fn escape_xml_attr(s: &str, quote: u8) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '"' if quote == b'"' => out.push_str("&quot;"),
            '\'' if quote == b'\'' => out.push_str("&apos;"),
            _ => out.push(ch),
        }
    }
    out
}

fn strip_css_comments_trimmed(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = String::with_capacity(s.len());
    let mut i = 0usize;
    let mut copied = 0usize;
    while i + 1 < b.len() {
        if b[i] == b'/' && b[i + 1] == b'*' {
            out.push_str(&s[copied..i]);
            i = skip_css_comment(b, i + 2);
            copied = i;
            continue;
        }
        i += 1;
    }
    out.push_str(&s[copied..]);
    out.trim().to_owned()
}

fn find_tag_end(b: &[u8], mut i: usize) -> Option<(usize, bool)> {
    while i < b.len() {
        if b[i] == b'"' || b[i] == b'\'' {
            let q = b[i];
            i = find_byte(b, i + 1, q)? + 1;
            continue;
        }
        if b[i] == b'>' {
            let self_closing = i > 0 && b[i - 1] == b'/';
            return Some((i + 1, self_closing));
        }
        i += 1;
    }
    None
}

fn find_style_close(b: &[u8], mut i: usize) -> Option<(usize, usize)> {
    while i < b.len() {
        if b[i..].starts_with(b"<![CDATA[") {
            i = find_subslice(b, i + 9, b"]]>").map(|p| p + 3).unwrap_or(b.len());
            continue;
        }
        if b[i..].starts_with(b"</") {
            let mut j = i + 2;
            let name_start = j;
            while j < b.len() && is_xml_name_byte(b[j]) {
                j += 1;
            }
            let name = std::str::from_utf8(&b[name_start..j]).ok().unwrap_or("");
            let local = name.rsplit_once(':').map(|(_, l)| l).unwrap_or(name);
            if local.eq_ignore_ascii_case("style") {
                if let Some(gt) = find_byte(b, j, b'>') {
                    return Some((i, gt + 1));
                }
            }
        }
        i += 1;
    }
    None
}

fn skip_xml_decl(b: &[u8], mut i: usize) -> usize {
    let mut bracket = 0usize;
    while i < b.len() {
        if b[i] == b'"' || b[i] == b'\'' {
            let q = b[i];
            i = find_byte(b, i + 1, q).map(|p| p + 1).unwrap_or(b.len());
            continue;
        }
        if b[i] == b'[' {
            bracket += 1;
        } else if b[i] == b']' {
            bracket = bracket.saturating_sub(1);
        } else if b[i] == b'>' && bracket == 0 {
            return i + 1;
        }
        i += 1;
    }
    b.len()
}

fn find_matching_rparen(b: &[u8], lparen: usize) -> Option<usize> {
    let mut depth = 0usize;
    let mut i = lparen;
    while i < b.len() {
        if b[i] == b'"' || b[i] == b'\'' {
            i = skip_css_string(b, i);
            continue;
        }
        if b[i] == b'(' {
            depth += 1;
        } else if b[i] == b')' {
            depth -= 1;
            if depth == 0 {
                return Some(i);
            }
        }
        i += 1;
    }
    None
}

fn skip_css_comment(b: &[u8], mut i: usize) -> usize {
    while i + 1 < b.len() {
        if b[i] == b'*' && b[i + 1] == b'/' {
            return i + 2;
        }
        i += 1;
    }
    b.len()
}

fn skip_css_string(b: &[u8], start: usize) -> usize {
    let q = b[start];
    let mut i = start + 1;
    while i < b.len() {
        if b[i] == b'\\' {
            i = (i + 2).min(b.len());
            continue;
        }
        if b[i] == q {
            return i + 1;
        }
        i += 1;
    }
    b.len()
}

fn find_byte(b: &[u8], start: usize, needle: u8) -> Option<usize> {
    b.get(start..)?.iter().position(|&c| c == needle).map(|r| start + r)
}

fn find_subslice(b: &[u8], start: usize, needle: &[u8]) -> Option<usize> {
    b.get(start..)?.windows(needle.len()).position(|w| w == needle).map(|r| start + r)
}

fn starts_with_icase(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.len() >= needle.len() && haystack[..needle.len()].eq_ignore_ascii_case(needle)
}

fn skip_ws(bytes: &[u8], mut i: usize) -> usize {
    while i < bytes.len() && bytes[i].is_ascii_whitespace() {
        i += 1;
    }
    i
}

fn is_component_terminator(b: Option<u8>) -> bool {
    matches!(b, Some(c) if c.is_ascii_whitespace() || c == b'/' || c == b')')
}

fn is_xml_name_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b':' | b'.')
}
