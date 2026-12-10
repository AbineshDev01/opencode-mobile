//! Pure-Rust headless export of `rune-mermaid` scenes for iOS (`RuneMermaidKit`).
//!
//! Serializes laid-out semantic pieces (`Canvas::runs()`), flattened vector ops, measured
//! labels with UTF-16 code ranges, sRGB-encoded colors, and streaming steady-layout state
//! with zero external crate dependencies.

use std::collections::HashMap;
use std::fmt::Write;
use std::rc::Rc;
use std::sync::{Mutex, OnceLock};

use rune::{Align, Color, LineCap, ShapeOp, tok::Family};

use crate::DiagramStyle;
use crate::canvas::code::mono_size;
use crate::canvas::parts::Kind as PartKind;
use crate::canvas::{CARD_PAD, Label, Scene, code_pill};
use crate::layout::steady;

const MAX_STREAMS: usize = 32;

struct StreamEntry {
    memory: steady::Memory,
    used: u64,
}

#[derive(Default)]
struct StreamStore {
    clock: u64,
    entries: HashMap<u64, StreamEntry>,
}

impl StreamStore {
    fn take(&mut self, stream_id: u64) -> Option<steady::Memory> {
        self.entries.remove(&stream_id).map(|e| e.memory)
    }

    fn put(&mut self, stream_id: u64, memory: steady::Memory) {
        self.clock = self.clock.wrapping_add(1);
        if !self.entries.contains_key(&stream_id) && self.entries.len() >= MAX_STREAMS {
            if let Some(&oldest_id) = self.entries.iter().min_by_key(|(_, e)| e.used).map(|(k, _)| k) {
                self.entries.remove(&oldest_id);
            }
        }
        self.entries.insert(stream_id, StreamEntry { memory, used: self.clock });
    }

    fn drop_stream(&mut self, stream_id: u64) {
        self.entries.remove(&stream_id);
    }
}

fn streams() -> &'static Mutex<StreamStore> {
    static STORE: OnceLock<Mutex<StreamStore>> = OnceLock::new();
    STORE.get_or_init(|| Mutex::new(StreamStore::default()))
}

/// Evicts any steady-layout streaming memory for `stream_id`.
pub fn drop_stream(stream_id: u64) {
    if let Ok(mut store) = streams().lock() {
        store.drop_stream(stream_id);
    }
}

/// Returns true when `src` parses as a supported Mermaid diagram under default limits.
pub fn is_supported(src: &str) -> bool {
    crate::supported(src)
}

/// Human-readable diagram type matching `MermaidSyntax` in OpenCode iOS.
pub fn diagram_type(src: &str) -> Option<&'static str> {
    let (_, mut lines) = crate::cleaned(src);
    let header = lines.next()?;
    let kind = header.text.split_once(|c: char| c.is_whitespace() || c == ';').map_or(header.text, |h| h.0);
    match kind {
        "graph" | "flowchart" => Some("Flowchart"),
        "sequenceDiagram" => Some("Sequence diagram"),
        "stateDiagram" | "stateDiagram-v2" => Some("State diagram"),
        "classDiagram" => Some("Class diagram"),
        "erDiagram" => Some("Entity relationship diagram"),
        "gantt" => Some("Gantt chart"),
        "pie" => Some("Pie chart"),
        "mindmap" => Some("Mind map"),
        "timeline" => Some("Timeline"),
        "journey" => Some("User journey"),
        "gitGraph" | "gitGraph:" => Some("Git graph"),
        "quadrantChart" => Some("Quadrant chart"),
        "xychart-beta" | "xychart" => Some("XY chart"),
        "sankey-beta" | "sankey" => Some("Sankey diagram"),
        "block-beta" | "block" => Some("Block diagram"),
        "requirementDiagram" => Some("Requirement diagram"),
        "C4Context" | "C4Container" | "C4Component" | "C4Dynamic" | "C4Deployment" => Some("C4 diagram"),
        _ => None,
    }
}

/// Renders `src` into a compact UTF-8 JSON scene document.
///
/// `streaming_mode`:
/// - `0`: still (fresh layout, no steady memory)
/// - `1`: growing (holds steady layout memory for `stream_id`)
/// - `2`: settled (clears steady memory for `stream_id`, lays out fresh)
pub fn render_json(
    src: &str,
    dark: bool,
    max_width: f32,
    streaming_mode: u8,
    stream_id: u64,
) -> Option<String> {
    let mut style = DiagramStyle::neutral(dark);
    if max_width.is_finite() && max_width > 64.0 {
        style.max_width = max_width;
    }

    let scene = match streaming_mode {
        1 => render_growing(src, &style, stream_id)?,
        2 => {
            drop_stream(stream_id);
            crate::try_scene(src, &style, None).ok()?
        }
        _ => crate::try_scene(src, &style, None).ok()?,
    };

    let dtype = diagram_type(src);
    Some(serialize_scene(&scene, &style, dtype))
}

fn render_growing(src: &str, style: &DiagramStyle, stream_id: u64) -> Option<Scene> {
    let prev = streams().lock().ok().and_then(|mut s| s.take(stream_id));
    let held = prev.as_ref().map_or([0.0; 2], |m| m.size);
    let prev_rc = prev.map(Rc::new);

    let (res, mut next_mem) = steady::build(prev_rc.clone(), || crate::try_scene(src, style, None));

    match res {
        Ok(mut scene) => {
            scene.size = [scene.size[0].max(held[0]), scene.size[1].max(held[1])];
            next_mem.size = scene.size;
            if let Ok(mut store) = streams().lock() {
                store.put(stream_id, next_mem);
            }
            Some(scene)
        }
        Err(_) => {
            // Preserve prior steady memory across transiently unparseable streaming lines.
            if let Some(rc) = prev_rc {
                if let Ok(orig) = Rc::try_unwrap(rc) {
                    if let Ok(mut store) = streams().lock() {
                        store.put(stream_id, orig);
                    }
                }
            }
            None
        }
    }
}

struct ExportPiece<'a> {
    key: String,
    kind: &'static str,
    ops: Vec<ExportOp>,
    labels: Vec<&'a Label>,
}

enum ExportOp {
    Fill {
        points: Vec<[f32; 2]>,
        color: Color,
    },
    Stroke {
        points: Vec<[f32; 2]>,
        closed: bool,
        width: f32,
        cap: LineCap,
        color: Color,
    },
}

fn kind_str(kind: Option<PartKind>) -> &'static str {
    match kind {
        Some(PartKind::Node) => "node",
        Some(PartKind::Edge) => "edge",
        Some(PartKind::Frame) => "frame",
        None => "chrome",
    }
}

/// Strips the trailing `.t<digits>` suffix that `canvas::parts::pieces` appends to keyed labels.
fn label_owner_key(label_key: &str) -> &str {
    if let Some((prefix, suffix)) = label_key.rsplit_once(".t") {
        if !suffix.is_empty() && suffix.bytes().all(|b| b.is_ascii_digit()) {
            return prefix;
        }
    }
    label_key
}

fn assemble_pieces<'a>(scene: &'a Scene) -> Vec<ExportPiece<'a>> {
    let mut out: Vec<ExportPiece<'a>> = Vec::with_capacity(scene.pieces.len() + 1);
    let mut by_key: HashMap<String, usize> = HashMap::with_capacity(scene.pieces.len());

    for p in &scene.pieces {
        let [ax, ay] = p.at;
        let ops: Vec<ExportOp> = p
            .shape
            .ops
            .iter()
            .map(|op| match op {
                ShapeOp::Fill { points, color } => ExportOp::Fill {
                    points: points.iter().map(|&[x, y]| [x + ax, y + ay]).collect(),
                    color: *color,
                },
                ShapeOp::Stroke { points, closed, width, cap, color } => ExportOp::Stroke {
                    points: points.iter().map(|&[x, y]| [x + ax, y + ay]).collect(),
                    closed: *closed,
                    width: *width,
                    cap: *cap,
                    color: *color,
                },
            })
            .collect();

        let key = if p.kind.is_some() { p.key.clone() } else { String::new() };
        let idx = out.len();
        if p.kind.is_some() {
            by_key.insert(p.key.clone(), idx);
        }
        out.push(ExportPiece {
            key,
            kind: kind_str(p.kind),
            ops,
            labels: Vec::new(),
        });
    }

    let mut unkeyed_chrome_idx: Option<usize> = None;

    for (label, (label_key, kind)) in scene.labels.iter().zip(&scene.label_keys) {
        if kind.is_some() {
            let owner = label_owner_key(label_key);
            if let Some(&idx) = by_key.get(owner) {
                out[idx].labels.push(label);
            } else {
                let idx = out.len();
                by_key.insert(owner.to_owned(), idx);
                out.push(ExportPiece {
                    key: owner.to_owned(),
                    kind: kind_str(*kind),
                    ops: Vec::new(),
                    labels: vec![label],
                });
            }
        } else {
            let idx = *unkeyed_chrome_idx.get_or_insert_with(|| {
                let i = out.len();
                out.push(ExportPiece {
                    key: String::new(),
                    kind: "chrome",
                    ops: Vec::new(),
                    labels: Vec::new(),
                });
                i
            });
            out[idx].labels.push(label);
        }
    }

    out
}

fn piece_bounds(piece: &ExportPiece<'_>) -> [f32; 4] {
    let mut min_x = f32::MAX;
    let mut min_y = f32::MAX;
    let mut max_x = f32::MIN;
    let mut max_y = f32::MIN;
    let mut add = |x: f32, y: f32, r: f32| {
        if x.is_finite() && y.is_finite() {
            min_x = min_x.min(x - r);
            min_y = min_y.min(y - r);
            max_x = max_x.max(x + r);
            max_y = max_y.max(y + r);
        }
    };
    for op in &piece.ops {
        match op {
            ExportOp::Fill { points, .. } => {
                for &[x, y] in points {
                    add(x, y, 0.0);
                }
            }
            ExportOp::Stroke { points, width, .. } => {
                let r = (*width * 0.5).max(0.0);
                for &[x, y] in points {
                    add(x, y, r);
                }
            }
        }
    }
    for l in &piece.labels {
        add(l.at[0], l.at[1], 0.0);
        add(l.at[0] + l.size[0], l.at[1] + l.size[1], 0.0);
    }
    if min_x > max_x || min_y > max_y {
        [0.0, 0.0, 0.0, 0.0]
    } else {
        [min_x, min_y, (max_x - min_x).max(0.0), (max_y - min_y).max(0.0)]
    }
}

fn serialize_scene(scene: &Scene, style: &DiagramStyle, diagram_type: Option<&str>) -> String {
    let pieces = assemble_pieces(scene);
    let turned = scene.pieces.iter().any(|p| p.kind == Some(PartKind::Edge) && p.key.ends_with("|v"));
    let pill = code_pill(style);

    let mut out = String::with_capacity(4096 + scene.ops.len() * 72 + scene.labels.len() * 112);
    out.push('{');

    out.push_str("\"width\":");
    push_num(&mut out, scene.full[0]);
    out.push_str(",\"height\":");
    push_num(&mut out, scene.full[1]);
    out.push_str(",\"scale\":");
    push_num4(&mut out, scene.scale);
    out.push_str(",\"fittedWidth\":");
    push_num(&mut out, scene.size[0]);
    out.push_str(",\"fittedHeight\":");
    push_num(&mut out, scene.size[1]);
    out.push_str(",\"cardPad\":");
    push_num(&mut out, CARD_PAD);
    out.push_str(",\"turned\":");
    out.push_str(if turned { "true" } else { "false" });

    out.push_str(",\"surface\":");
    push_color(&mut out, style.surface);
    out.push_str(",\"surfaceBorder\":");
    push_color(&mut out, style.surface_border);
    out.push_str(",\"codePill\":");
    push_color(&mut out, pill);

    out.push_str(",\"title\":");
    match &scene.title {
        Some(t) => push_str(&mut out, t),
        None => out.push_str("null"),
    }

    out.push_str(",\"diagramType\":");
    match diagram_type {
        Some(dt) => push_str(&mut out, dt),
        None => out.push_str("null"),
    }

    out.push_str(",\"pieces\":[");
    for (pi, piece) in pieces.iter().enumerate() {
        if pi > 0 {
            out.push(',');
        }
        let b = piece_bounds(piece);
        out.push_str("{\"key\":");
        push_str(&mut out, &piece.key);
        out.push_str(",\"kind\":");
        push_str(&mut out, piece.kind);
        out.push_str(",\"bounds\":[");
        push_num(&mut out, b[0]);
        out.push(',');
        push_num(&mut out, b[1]);
        out.push(',');
        push_num(&mut out, b[2]);
        out.push(',');
        push_num(&mut out, b[3]);
        out.push_str("],\"ops\":[");

        for (oi, op) in piece.ops.iter().enumerate() {
            if oi > 0 {
                out.push(',');
            }
            match op {
                ExportOp::Fill { points, color } => {
                    out.push_str("{\"t\":\"f\",\"p\":[");
                    push_points(&mut out, points);
                    out.push_str("],\"c\":");
                    push_color(&mut out, *color);
                    out.push('}');
                }
                ExportOp::Stroke { points, closed, width, cap, color } => {
                    out.push_str("{\"t\":\"s\",\"p\":[");
                    push_points(&mut out, points);
                    out.push_str("],\"cl\":");
                    out.push_str(if *closed { "true" } else { "false" });
                    out.push_str(",\"w\":");
                    push_num(&mut out, *width);
                    out.push_str(",\"cap\":");
                    out.push_str(match cap {
                        LineCap::Butt => "\"b\"",
                        LineCap::Round => "\"r\"",
                    });
                    out.push_str(",\"c\":");
                    push_color(&mut out, *color);
                    out.push('}');
                }
            }
        }

        out.push_str("],\"labels\":[");
        for (li, l) in piece.labels.iter().enumerate() {
            if li > 0 {
                out.push(',');
            }
            push_label(&mut out, l);
        }
        out.push_str("]}");
    }

    out.push_str("]}");
    out
}

fn push_label(out: &mut String, l: &Label) {
    let whole_code = l.code.whole;
    let is_mono = whole_code || matches!(l.font.family, Family::Mono | Family::SystemMono);
    let font_size = if whole_code { mono_size(l.font) } else { l.font.size };

    out.push_str("{\"tx\":");
    push_str(out, &l.text);
    out.push_str(",\"at\":[");
    push_num(out, l.at[0]);
    out.push(',');
    push_num(out, l.at[1]);
    out.push_str("],\"sz\":[");
    push_num(out, l.size[0]);
    out.push(',');
    push_num(out, l.size[1]);
    out.push_str("],\"al\":");
    out.push_str(match l.align {
        Align::Start => "\"l\"",
        Align::Center => "\"c\"",
        Align::End => "\"r\"",
    });
    out.push_str(",\"fs\":");
    push_num(out, font_size);
    out.push_str(",\"fw\":");
    push_num(out, l.font.weight);
    out.push_str(",\"lh\":");
    push_num(out, l.font.line_px());
    out.push_str(",\"m\":");
    out.push_str(if is_mono { "true" } else { "false" });
    out.push_str(",\"it\":");
    out.push_str(if l.font.italic { "true" } else { "false" });
    out.push_str(",\"c\":");
    push_color(out, l.color);
    out.push_str(",\"bg\":null,\"wr\":");
    out.push_str(if l.wrap { "true" } else { "false" });
    out.push_str(",\"cd\":[");

    if !whole_code && !l.code.ranges.is_empty() {
        let mut emitted = 0usize;
        for r in &l.code.ranges {
            if let Some([start_u16, len_u16]) = utf8_range_to_utf16(&l.text, r.start, r.end) {
                if emitted > 0 {
                    out.push(',');
                }
                let _ = write!(out, "[{start_u16},{len_u16}]");
                emitted += 1;
            }
        }
    }

    out.push_str("]}");
}

fn utf8_range_to_utf16(s: &str, start: usize, end: usize) -> Option<[usize; 2]> {
    let prefix = s.get(..start)?;
    let slice = s.get(start..end)?;
    let start_u16 = prefix.encode_utf16().count();
    let len_u16 = slice.encode_utf16().count();
    (len_u16 > 0).then_some([start_u16, len_u16])
}

fn push_points(out: &mut String, points: &[[f32; 2]]) {
    for (i, &[x, y]) in points.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        push_num(out, x);
        out.push(',');
        push_num(out, y);
    }
}

/// Emits linear sRGB `Color` as encoded sRGB `[r, g, b, a]` in `0..=1`.
fn push_color(out: &mut String, c: Color) {
    let r = rune::color::srgb_encode(c.r.clamp(0.0, 1.0));
    let g = rune::color::srgb_encode(c.g.clamp(0.0, 1.0));
    let b = rune::color::srgb_encode(c.b.clamp(0.0, 1.0));
    let a = c.a.clamp(0.0, 1.0);
    out.push('[');
    push_num4(out, r);
    out.push(',');
    push_num4(out, g);
    out.push(',');
    push_num4(out, b);
    out.push(',');
    push_num4(out, a);
    out.push(']');
}

fn push_num(out: &mut String, v: f32) {
    if !v.is_finite() {
        out.push('0');
        return;
    }
    let r = (v * 100.0).round() / 100.0;
    let r = if r == 0.0 { 0.0 } else { r };
    if (r - r.round()).abs() < 1e-4 {
        let _ = write!(out, "{}", r.round() as i64);
    } else {
        let s = format!("{r:.2}");
        out.push_str(s.trim_end_matches('0').trim_end_matches('.'));
    }
}

fn push_num4(out: &mut String, v: f32) {
    if !v.is_finite() {
        out.push('0');
        return;
    }
    let r = (v * 10_000.0).round() / 10_000.0;
    let r = if r == 0.0 { 0.0 } else { r };
    if (r - r.round()).abs() < 1e-5 {
        let _ = write!(out, "{}", r.round() as i64);
    } else {
        let s = format!("{r:.4}");
        out.push_str(s.trim_end_matches('0').trim_end_matches('.'));
    }
}

fn push_str(out: &mut String, s: &str) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\x08' => out.push_str("\\b"),
            '\x0c' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
}