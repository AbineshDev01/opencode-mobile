//! C ABI bridge for `rune-mermaid` on iOS (`RuneMermaid.xcframework`).

use std::ffi::c_void;
use std::slice;

pub type RuneMermaidMeasureFn = unsafe extern "C" fn(
    ctx: *mut c_void,
    utf8_ptr: *const u8,
    utf8_len: usize,
    font_size: f32,
    font_weight: f32,
    is_mono: bool,
    max_width: f32,
    out_width: *mut f32,
    out_height: *mut f32,
);

struct CMeasureCtx {
    func: RuneMermaidMeasureFn,
    ctx: *mut c_void,
}

fn invoke_c_measure(
    token: usize,
    text: &str,
    font_size: f32,
    font_weight: f32,
    is_mono: bool,
    max_width: Option<f32>,
) -> (f32, f32) {
    let pair = unsafe { &*(token as *const CMeasureCtx) };
    let mut out_w: f32 = 0.0;
    let mut out_h: f32 = 0.0;
    let max_w = max_width.unwrap_or(0.0);
    unsafe {
        (pair.func)(
            pair.ctx,
            text.as_ptr(),
            text.len(),
            font_size,
            font_weight,
            is_mono,
            max_w,
            &mut out_w,
            &mut out_h,
        );
    }
    (out_w, out_h)
}

unsafe fn bytes_to_str<'a>(ptr: *const u8, len: usize) -> Option<&'a str> {
    if len == 0 {
        return Some("");
    }
    if ptr.is_null() {
        return None;
    }
    let raw = unsafe { slice::from_raw_parts(ptr, len) };
    std::str::from_utf8(raw).ok()
}

/// Renders a Mermaid diagram source to a UTF-8 JSON scene buffer.
///
/// Returns NULL when unsupported, empty, or over size limits.
/// Caller frees non-NULL buffers with `rune_mermaid_free_string(ptr, *out_len)`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rune_mermaid_render_json(
    utf8_ptr: *const u8,
    utf8_len: usize,
    dark: bool,
    max_width: f32,
    streaming_mode: u8,
    stream_id: u64,
    measure_fn: Option<RuneMermaidMeasureFn>,
    measure_ctx: *mut c_void,
    out_len: *mut usize,
) -> *mut u8 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
    if !out_len.is_null() {
        unsafe { *out_len = 0 };
    }
    let Some(src) = (unsafe { bytes_to_str(utf8_ptr, utf8_len) }) else {
        return std::ptr::null_mut();
    };
    if src.trim().is_empty() {
        return std::ptr::null_mut();
    }

    let c_ctx = measure_fn.map(|func| CMeasureCtx { func, ctx: measure_ctx });
    let hook = c_ctx.as_ref().map(|c| (invoke_c_measure as rune::MeasureFn, (c as *const CMeasureCtx) as usize));

    let json = rune::with_measure_hook(hook, || {
        rune_mermaid::ios_export::render_json(src, dark, max_width, streaming_mode, stream_id)
    });

    let Some(json) = json else {
        return std::ptr::null_mut();
    };
    let boxed: Box<[u8]> = json.into_bytes().into_boxed_slice();
    let len = boxed.len();
    if len == 0 {
        return std::ptr::null_mut();
    }
    if !out_len.is_null() {
        unsafe { *out_len = len };
    }
    Box::into_raw(boxed) as *mut u8

    })).unwrap_or_else(|_| std::ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn rune_mermaid_is_supported(utf8_ptr: *const u8, utf8_len: usize) -> bool {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
    let Some(src) = (unsafe { bytes_to_str(utf8_ptr, utf8_len) }) else {
        return false;
    };
    rune_mermaid::ios_export::is_supported(src)

    })).unwrap_or_else(|_| false)
}

#[unsafe(no_mangle)]
pub extern "C" fn rune_mermaid_drop_stream(stream_id: u64) {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
    rune_mermaid::ios_export::drop_stream(stream_id);

    })).unwrap_or_else(|_| ())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn rune_mermaid_free_string(ptr: *mut u8, len: usize) {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
    if !ptr.is_null() && len > 0 {
        let raw = std::ptr::slice_from_raw_parts_mut(ptr, len);
        drop(unsafe { Box::from_raw(raw) });
    }

    })).unwrap_or_else(|_| ())
}

#[cfg(test)]
mod tests {
    use super::*;

    const SLACKBOT_SEQ: &str = r#"sequenceDiagram
    participant User as Slack User
    participant Bot as SLACKBOT
    participant Host as OpenCode Host
    participant Opt as Optional MCP (1 of 16)

    User->>Bot: @bot deploy staging
    Bot->>Host: POST /session/prompt
    rect rgb(220,245,220)
        Host->>Opt: tools/call deploy
        Opt-->>Host: ok (rev 42)
    end
    Host-->>Bot: Done!
    Bot-->>User: Deployed rev 42"#;

    fn render_via_c(src: &str, dark: bool, max_w: f32, mode: u8, stream_id: u64) -> Option<String> {
        let mut len = 0usize;
        let ptr = unsafe {
            rune_mermaid_render_json(
                src.as_ptr(),
                src.len(),
                dark,
                max_w,
                mode,
                stream_id,
                None,
                std::ptr::null_mut(),
                &mut len,
            )
        };
        if ptr.is_null() {
            return None;
        }
        let s = unsafe {
            let bytes = slice::from_raw_parts(ptr, len);
            std::str::from_utf8(bytes).expect("valid utf8").to_owned()
        };
        unsafe { rune_mermaid_free_string(ptr, len) };
        Some(s)
    }

    #[test]
    fn slackbot_sequence_dark_oklab_rect_and_clean_labels() {
        let json = render_via_c(SLACKBOT_SEQ, true, 390.0, 0, 0).expect("renders SLACKBOT sequenceDiagram");
        assert!(json.contains("\"diagramType\":\"Sequence diagram\""));
        assert!(json.contains("Optional MCP (1 of 16)"));
        // Labels have null bg (no opaque black label backgrounds).
        assert!(json.contains("\"bg\":null"));
        assert!(!json.contains("\"bg\":[0,0,0,1]"));
        // Verify dark-adapted rect fill is NOT raw rgb(220,245,220) (~0.86, 0.96, 0.86).
        // The green band should have low sRGB channels (< 0.35) and alpha 0.55.
        assert!(json.contains(",0.55]"), "expected 0.55 alpha rect band in JSON: {json}");
        assert!(!json.contains("0.8627"), "raw light green must be OKLab-adapted in dark mode");
        // Verify surface color is dark sRGB (~0.073 for oklch(0.185)), not raw linear (~0.006).
        let surface_start = json.find("\"surface\":[").expect("surface present") + "\"surface\":[".len();
        let surface_end = json[surface_start..].find(']').expect("surface closes") + surface_start;
        let surf: Vec<f32> = json[surface_start..surface_end]
            .split(',')
            .map(|s| s.parse::<f32>().expect("float"))
            .collect();
        assert_eq!(surf.len(), 4);
        assert!(surf[0] > 0.05 && surf[0] < 0.15, "expected sRGB-encoded dark surface, got {surf:?}");
        assert!(surf[3] > 0.99);

        // Verify dark-adapted rect rgb(220,245,220) band has greenish tint and low dark luminance.
        let band_idx = json.find(",0.55]").expect("rect band with 0.55 alpha");
        let band_open = json[..band_idx].rfind('[').expect("band color open");
        let band: Vec<f32> = json[band_open + 1..band_idx]
            .split(',')
            .map(|s| s.parse::<f32>().expect("float"))
            .collect();
        assert_eq!(band.len(), 3);
        assert!(band[1] > band[0] && band[1] > band[2], "rect band should remain greenish: {band:?}");
        assert!(band[1] < 0.30, "rect band must be dark-adapted in dark mode, got {band:?}");
    }

    #[test]
    fn streaming_flowchart_and_sequence_hold_steady_and_settle() {
        let flow_lines = [
            "flowchart TD",
            "    A[Start] --> B[Parse]",
            "    B --> C{Valid?}",
            "    C -->|Yes| D[Render]",
            "    C -->|No| E[Fallback]",
        ];
        let stream_id = 777u64;
        let mut prev_h = 0.0f32;
        let mut src = String::new();
        for (i, line) in flow_lines.iter().enumerate() {
            if i > 0 {
                src.push('\n');
            }
            src.push_str(line);
            if i == 0 {
                continue;
            }
            let json = render_via_c(&src, true, 390.0, 1, stream_id).expect("growing flowchart renders");
            assert!(json.contains("\"n:A\""));
            assert!(json.contains("\"e:A>B\""));
            // Extract fittedHeight and verify monotonic non-shrinking growth while streaming.
            let fh = extract_number(&json, "\"fittedHeight\":");
            assert!(fh >= prev_h - 0.01, "fittedHeight shrunk during streaming: {fh} < {prev_h}");
            prev_h = fh;
        }
        let settled = render_via_c(&src, true, 390.0, 2, stream_id).expect("settled flowchart renders");
        assert!(settled.contains("\"n:D\""));
        assert!(settled.contains("\"n:E\""));
        rune_mermaid_drop_stream(stream_id);

        // Also test line-by-line streaming on a sequenceDiagram.
        let seq_stream = 888u64;
        let seq_lines: Vec<&str> = SLACKBOT_SEQ.lines().collect();
        let mut seq_buf = String::new();
        let mut seq_prev_h = 0.0f32;
        let mut seq_renders = 0usize;
        for (i, line) in seq_lines.iter().enumerate() {
            if i > 0 {
                seq_buf.push('\n');
            }
            seq_buf.push_str(line);
            if let Some(json) = render_via_c(&seq_buf, true, 390.0, 1, seq_stream) {
                let fh = extract_number(&json, "\"fittedHeight\":");
                assert!(fh >= seq_prev_h - 0.01, "sequence fittedHeight shrunk: {fh} < {seq_prev_h}");
                seq_prev_h = fh;
                seq_renders += 1;
            }
        }
        assert!(seq_renders >= 4, "expected growing sequence renders, got {seq_renders}");
        let seq_settled = render_via_c(&seq_buf, true, 390.0, 2, seq_stream).expect("settled sequence renders");
        assert!(seq_settled.contains("Optional MCP (1 of 16)"));
        rune_mermaid_drop_stream(seq_stream);
    }

    #[test]
    fn all_major_diagram_types_render() {
        let cases: &[(&str, &str)] = &[
            ("flowchart TD\n  A[One] --> B[Two]", "Flowchart"),
            (SLACKBOT_SEQ, "Sequence diagram"),
            ("stateDiagram-v2\n  [*] --> Idle\n  Idle --> Busy : start", "State diagram"),
            ("classDiagram\n  class Engine {\n    +render()\n  }\n  Engine --> Scene", "Class diagram"),
            ("erDiagram\n  USER ||--o{ ORDER : places", "Entity relationship diagram"),
            ("gantt\n  title Build\n  section Core\n  Parse :a1, 2026-01-01, 3d", "Gantt chart"),
            ("pie\n  title Split\n  \"Rust\" : 80\n  \"Swift\" : 20", "Pie chart"),
            ("mindmap\n  root((Mermaid))\n    Parser\n    Layout", "Mind map"),
            ("gitGraph\n  commit id: \"init\"\n  branch feat\n  commit id: \"native\"", "Git graph"),
            ("timeline\n  title Releases\n  2026 : Native Engine", "Timeline"),
        ];
        for (src, expected_type) in cases {
            assert!(
                unsafe { rune_mermaid_is_supported(src.as_ptr(), src.len()) },
                "expected supported for {expected_type}"
            );
            let json = render_via_c(src, true, 390.0, 0, 0)
                .unwrap_or_else(|| panic!("expected render for {expected_type}"));
            assert!(
                json.contains(&format!("\"diagramType\":\"{expected_type}\"")),
                "wrong diagramType for {expected_type}: {}",
                &json[..json.len().min(300)]
            );
            assert!(json.contains("\"pieces\":[{"), "expected non-empty pieces for {expected_type}");
        }
    }

    #[test]
    fn garbage_and_unsupported_return_null_cleanly() {
        for bad in ["", "   \n  ", "not a mermaid diagram at all", "kanban\n  todo", "{{{{{{"] {
            assert!(render_via_c(bad, true, 390.0, 0, 0).is_none(), "expected None for {bad:?}");
            assert!(!unsafe { rune_mermaid_is_supported(bad.as_ptr(), bad.len()) });
        }
    }

    #[test]
    fn custom_measure_callback_is_invoked() {
        unsafe extern "C" fn test_measure(
            ctx: *mut c_void,
            _utf8_ptr: *const u8,
            utf8_len: usize,
            font_size: f32,
            _font_weight: f32,
            _is_mono: bool,
            _max_width: f32,
            out_width: *mut f32,
            out_height: *mut f32,
        ) {
            let calls = unsafe { &mut *(ctx as *mut usize) };
            *calls += 1;
            unsafe {
                *out_width = (utf8_len as f32 * font_size * 0.6).max(8.0);
                *out_height = font_size * 1.3;
            }
        }
        let mut calls = 0usize;
        let mut len = 0usize;
        let src = "flowchart LR\n  A[Hello] --> B[World]";
        let ptr = unsafe {
            rune_mermaid_render_json(
                src.as_ptr(),
                src.len(),
                false,
                400.0,
                0,
                0,
                Some(test_measure),
                (&mut calls as *mut usize) as *mut c_void,
                &mut len,
            )
        };
        assert!(!ptr.is_null());
        assert!(calls >= 2, "expected measure callback to be invoked, got {calls}");
        unsafe { rune_mermaid_free_string(ptr, len) };
    }

    fn extract_number(json: &str, key: &str) -> f32 {
        let start = json.find(key).expect("key present") + key.len();
        let rest = &json[start..];
        let end = rest.find(|c: char| !matches!(c, '0'..='9' | '.' | '-')).unwrap_or(rest.len());
        rest[..end].parse::<f32>().expect("numeric value")
    }
}