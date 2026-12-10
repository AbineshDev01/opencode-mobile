//! Sandboxed SVG parsing, budget checks, `crispEdges` detection, and Display P3 rasterization.

use std::collections::HashMap;
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use resvg::{tiny_skia, usvg};
use sha2::{Digest, Sha256};

use crate::svg;
use crate::{
    ImageError, RUNE_SVG_FLAG_CRISP_EDGES, RUNE_SVG_FLAG_NONE, RUNE_SVG_FLAG_THEME_ADAPTIVE,
    RuneSVGRasterDecodeFn, RuneSVGRasterFreeFn, p3,
};

const MAX_SVG_BYTES: usize = 2 << 20;
const MAX_REWRITTEN_BYTES: usize = 4 << 20;
const MAX_RASTER_COUNT: usize = 16;
const MAX_RASTER_SIDE: u32 = 240;
const MAX_SUB_SVG_BYTES: usize = 256 << 10;
const MAX_SUB_SVG_DEPTH: usize = 2;
const MAX_SUB_SVG_COUNT: usize = 16;
const MAX_SVG_DEPTH: usize = 64;
const MAX_SUB_SVG_XML_DEPTH: usize = 32;
const MAX_SVG_NODES: usize = 100_000;
const MAX_SVG_SIDE: u32 = 4096;
const MAX_DECODED_BYTES: f64 = 16.0 * 1024.0 * 1024.0;
const MAX_CRISP_VIEWBOX_SIDE: u32 = 32;

#[derive(Clone, Copy)]
pub(crate) struct HostRasterDecoder {
    pub(crate) decode: RuneSVGRasterDecodeFn,
    pub(crate) free: Option<RuneSVGRasterFreeFn>,
    pub(crate) ctx: usize,
}

unsafe impl Send for HostRasterDecoder {}
unsafe impl Sync for HostRasterDecoder {}

pub(crate) struct RenderedSVG {
    pub(crate) rgba: Vec<u8>,
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) intrinsic_width: u32,
    pub(crate) intrinsic_height: u32,
    pub(crate) flags: u32,
}

// Failed decodes are cached too, so repeated <use> never repeats ImageIO work.
type RasterCache = Arc<Mutex<HashMap<[u8; 32], Option<Arc<Vec<u8>>>>>>;

pub(crate) fn render_svg(
    bytes: &[u8],
    max_side: u32,
    dark: bool,
    host_decoder: Option<HostRasterDecoder>,
) -> Result<RenderedSVG, ImageError> {
    let clamped_max = max_side.clamp(1, MAX_SVG_SIDE);
    let raster_max = clamped_max.min(MAX_RASTER_SIDE);
    let rejected = Arc::new(OnceLock::new());
    let sub_count = Arc::new(AtomicUsize::new(0));
    let theme_adaptive = Arc::new(AtomicBool::new(false));
    let raster_cache: RasterCache = Arc::new(Mutex::new(HashMap::new()));

    let (tree, crisp_vb) = parse_tree(
        bytes,
        MAX_SVG_BYTES,
        0,
        dark,
        raster_max,
        host_decoder,
        Arc::clone(&raster_cache),
        Arc::clone(&rejected),
        Arc::clone(&sub_count),
        Arc::clone(&theme_adaptive),
    )?;

    let size = tree.size();
    let (tw, th) = (size.width(), size.height());
    if !tw.is_finite() || !th.is_finite() || tw <= 0.0 || th <= 0.0 {
        return Err(ImageError("SVG has non-positive size".into()));
    }

    let (out_w, out_h, intrinsic_w, intrinsic_h, is_crisp) = if let Some((cw, ch)) = crisp_vb {
        (cw, ch, cw, ch, true)
    } else {
        let scale = f64::from(clamped_max) / f64::from(tw.max(th));
        let w = (f64::from(tw) * scale).round().clamp(1.0, f64::from(MAX_SVG_SIDE)) as u32;
        let h = (f64::from(th) * scale).round().clamp(1.0, f64::from(MAX_SVG_SIDE)) as u32;
        let iw = f64::from(tw).round().clamp(1.0, f64::from(u32::MAX)) as u32;
        let ih = f64::from(th).round().clamp(1.0, f64::from(u32::MAX)) as u32;
        (w, h, iw, ih, false)
    };

    let transform = tiny_skia::Transform::from_scale(out_w as f32 / tw, out_h as f32 / th);
    check_tree_budget(&tree, transform, out_w, out_h)?;

    let mut pixmap = tiny_skia::Pixmap::new(out_w, out_h)
        .ok_or_else(|| ImageError("SVG failed to allocate output pixmap".into()))?;

    resvg::render(&tree, transform, &mut pixmap.as_mut());

    // Reject completely blank/transparent output (e.g. refused external-only <image>).
    let raw = pixmap.take();
    if !raw.chunks_exact(4).any(|px| px[3] > 0) {
        return Err(ImageError("SVG rendered completely transparent".into()));
    }

    let mut flags = RUNE_SVG_FLAG_NONE;
    if is_crisp {
        flags |= RUNE_SVG_FLAG_CRISP_EDGES;
    }
    if theme_adaptive.load(Ordering::Relaxed) {
        flags |= RUNE_SVG_FLAG_THEME_ADAPTIVE;
    }

    Ok(RenderedSVG {
        rgba: raw,
        width: out_w,
        height: out_h,
        intrinsic_width: intrinsic_w,
        intrinsic_height: intrinsic_h,
        flags,
    })
}

#[allow(clippy::too_many_arguments)]
fn parse_tree(
    bytes: &[u8],
    max_bytes: usize,
    sub_depth: usize,
    dark: bool,
    raster_max: u32,
    host_decoder: Option<HostRasterDecoder>,
    raster_cache: RasterCache,
    rejected: Arc<OnceLock<ImageError>>,
    sub_count: Arc<AtomicUsize>,
    theme_adaptive: Arc<AtomicBool>,
) -> Result<(usvg::Tree, Option<(u32, u32)>), ImageError> {
    if bytes.is_empty() || bytes.len() > max_bytes {
        return Err(ImageError("SVG byte length out of bounds".into()));
    }
    let text = std::str::from_utf8(bytes).map_err(|_| ImageError("SVG is not valid UTF-8".into()))?;
    let max_xml_depth = if sub_depth == 0 {
        MAX_SVG_DEPTH
    } else {
        MAX_SUB_SVG_XML_DEPTH
    };

    preflight_xml(text, max_xml_depth)?;

    let xml_opt = || usvg::roxmltree::ParsingOptions {
        allow_dtd: true,
        nodes_limit: MAX_SVG_NODES as u32,
        ..Default::default()
    };
    // Check untrusted XML/CSS budgets BEFORE any color or media rewriting.
    let raw_doc = usvg::roxmltree::Document::parse_with_options(text, xml_opt())
        .map_err(|_| ImageError("SVG XML parse failed".into()))?;
    svg::check_xml_budget(&raw_doc, max_xml_depth, max_bytes)?;
    let (preprocessed, is_adaptive) = p3::preprocess_svg(text, dark)?;
    if is_adaptive { theme_adaptive.store(true, Ordering::Relaxed); }
    if preprocessed.len() > MAX_REWRITTEN_BYTES {
        return Err(ImageError("SVG expanded too large".into()));
    }
    let doc = usvg::roxmltree::Document::parse_with_options(&preprocessed, xml_opt())
        .map_err(|_| ImageError("SVG rewritten XML parse failed".into()))?;
    svg::check_xml_budget(&doc, max_xml_depth, MAX_REWRITTEN_BYTES)?;

    let crisp_vb = if sub_depth == 0 {
        detect_crisp_edges(&doc)
    } else {
        None
    };

    let shape_rendering = if crisp_vb.is_some() {
        usvg::ShapeRendering::CrispEdges
    } else {
        usvg::ShapeRendering::GeometricPrecision
    };

    let rejected_cb = Arc::clone(&rejected);
    let sub_count_cb = Arc::clone(&sub_count);
    let theme_adaptive_cb = Arc::clone(&theme_adaptive);
    let raster_cache_cb = Arc::clone(&raster_cache);

    let opts = usvg::Options {
        max_depth: max_xml_depth as u32,
        shape_rendering,
        image_href_resolver: usvg::ImageHrefResolver {
            resolve_string: Box::new(|_, _| None),
            resolve_data: Box::new(move |mime, data, _| {
                if mime.eq_ignore_ascii_case("image/svg+xml") {
                    if sub_depth >= MAX_SUB_SVG_DEPTH {
                        rejected_cb
                            .set(ImageError("SVG exceeds embedded SVG depth".into()))
                            .ok();
                        return None;
                    }
                    if sub_count_cb.fetch_add(1, Ordering::Relaxed) >= MAX_SUB_SVG_COUNT {
                        rejected_cb
                            .set(ImageError("SVG exceeds embedded SVG count".into()))
                            .ok();
                        return None;
                    }
                    return match parse_tree(
                        &data,
                        MAX_SUB_SVG_BYTES,
                        sub_depth + 1,
                        dark,
                        raster_max,
                        host_decoder,
                        Arc::clone(&raster_cache_cb),
                        Arc::clone(&rejected_cb),
                        Arc::clone(&sub_count_cb),
                        Arc::clone(&theme_adaptive_cb),
                    ) {
                        Ok((sub_tree, _)) => Some(usvg::ImageKind::SVG(sub_tree)),
                        Err(err) => {
                            rejected_cb.set(err).ok();
                            None
                        }
                    };
                }

                let is_raster = mime.eq_ignore_ascii_case("image/png")
                    || mime.eq_ignore_ascii_case("image/jpeg")
                    || mime.eq_ignore_ascii_case("image/jpg")
                    || mime.eq_ignore_ascii_case("image/gif")
                    || mime.eq_ignore_ascii_case("image/webp")
                    || (mime.eq_ignore_ascii_case("text/plain") && looks_like_raster(&data));

                if !is_raster || data.is_empty() || data.len() > MAX_SVG_BYTES {
                    return None;
                }

                let key: [u8; 32] = Sha256::digest(data.as_slice()).into();
                let mut cache = raster_cache_cb.lock().ok()?;
                if let Some(cached) = cache.get(&key) {
                    return cached.clone().map(usvg::ImageKind::PNG);
                }
                if cache.len() >= MAX_RASTER_COUNT {
                    rejected_cb.set(ImageError("SVG exceeds unique raster count".into())).ok();
                    return None;
                }
                let decoded = host_decoder.and_then(|decoder| decode_via_host(decoder, &data, raster_max));
                cache.insert(key, decoded.clone());
                decoded.map(usvg::ImageKind::PNG)
            }),
        },
        ..usvg::Options::default()
    };

    let tree = usvg::Tree::from_xmltree(&doc, &opts)
        .map_err(|e| ImageError(format!("SVG tree build failed: {e}")))?;

    if let Some(err) = rejected.get() {
        return Err(err.clone());
    }

    Ok((tree, crisp_vb))
}

fn looks_like_raster(data: &[u8]) -> bool {
    data.starts_with(b"\x89PNG\r\n\x1a\n")
        || data.starts_with(&[0xff, 0xd8, 0xff])
        || data.starts_with(b"GIF87a")
        || data.starts_with(b"GIF89a")
        || (data.len() >= 12 && &data[..4] == b"RIFF" && &data[8..12] == b"WEBP")
}

fn decode_via_host(
    decoder: HostRasterDecoder,
    bytes: &[u8],
    max_side: u32,
) -> Option<Arc<Vec<u8>>> {
    let mut len = 0usize;
    let ptr = unsafe {
        (decoder.decode)(decoder.ctx as *mut c_void, bytes.as_ptr(), bytes.len(),
                         max_side.min(MAX_RASTER_SIDE), &mut len)
    };
    if ptr.is_null() { return None; }
    // Host returns a clean, profile-less PNG containing Display P3 channel values.
    let copied = if len > 0 && len <= 512 << 10 {
        Some(unsafe { std::slice::from_raw_parts(ptr, len) }.to_vec())
    } else { None };
    if let Some(free) = decoder.free {
        unsafe { free(decoder.ctx as *mut c_void, ptr, len) };
    }
    let png = copied?;
    let width = u32::from_be_bytes(png.get(16..20)?.try_into().ok()?);
    let height = u32::from_be_bytes(png.get(20..24)?.try_into().ok()?);
    if !png.starts_with(b"\x89PNG\r\n\x1a\n") || width == 0 || height == 0
        || width > MAX_RASTER_SIDE || height > MAX_RASTER_SIDE { return None; }
    Some(Arc::new(png))
}

/// Iterative pre-parse XML DoS guard:
/// - Rejects `<!ENTITY` declarations and internal DTD subsets (`<!DOCTYPE ... [...]>`).
/// - Allows external `<!DOCTYPE svg PUBLIC ...>` / `SYSTEM` without an internal subset.
/// - Rejects custom entity references (`&foo;`), permitting only XML's 5 predefined entities
///   and numeric character references.
/// - Bounds open XML element nesting depth to `max_depth`.
pub(crate) fn preflight_xml(text: &str, max_depth: usize) -> Result<(), ImageError> {
    let b = text.as_bytes();
    let mut i = 0usize;
    let mut depth = 0usize;

    while i < b.len() {
        match b[i] {
            b'&' => {
                let semi = b[i + 1..]
                    .iter()
                    .position(|&c| c == b';')
                    .map(|r| i + 1 + r)
                    .ok_or_else(|| ImageError("SVG contains unterminated entity reference".into()))?;
                let name = &b[i + 1..semi];
                if !is_allowed_entity(name) {
                    return Err(ImageError("SVG custom XML entity references are forbidden".into()));
                }
                i = semi + 1;
            }
            b'<' => {
                if b[i..].starts_with(b"<!--") {
                    let end = find_subslice(b, i + 4, b"-->")
                        .ok_or_else(|| ImageError("SVG unterminated comment".into()))?;
                    i = end + 3;
                } else if b[i..].starts_with(b"<![CDATA[") {
                    let end = find_subslice(b, i + 9, b"]]>")
                        .ok_or_else(|| ImageError("SVG unterminated CDATA".into()))?;
                    i = end + 3;
                } else if b[i..].starts_with(b"<?") {
                    let end = find_subslice(b, i + 2, b"?>")
                        .ok_or_else(|| ImageError("SVG unterminated processing instruction".into()))?;
                    i = end + 2;
                } else if starts_with_icase(&b[i..], b"<!ENTITY") {
                    return Err(ImageError("SVG ENTITY declaration forbidden".into()));
                } else if starts_with_icase(&b[i..], b"<!DOCTYPE") {
                    // Allow external PUBLIC/SYSTEM doctype; reject any internal subset `[`.
                    let mut j = i + 9;
                    let mut closed = false;
                    while j < b.len() {
                        if b[j] == b'"' || b[j] == b'\'' {
                            let q = b[j];
                            j += 1;
                            while j < b.len() && b[j] != q {
                                j += 1;
                            }
                            if j >= b.len() {
                                return Err(ImageError("SVG unterminated DOCTYPE quote".into()));
                            }
                            j += 1;
                            continue;
                        }
                        if b[j] == b'[' {
                            return Err(ImageError("SVG internal DTD subset forbidden".into()));
                        }
                        if b[j] == b'>' {
                            j += 1;
                            closed = true;
                            break;
                        }
                        j += 1;
                    }
                    if !closed {
                        return Err(ImageError("SVG unterminated DOCTYPE".into()));
                    }
                    i = j;
                } else if b[i..].starts_with(b"<!") {
                    return Err(ImageError("SVG unsupported markup declaration".into()));
                } else if b[i..].starts_with(b"</") {
                    depth = depth.saturating_sub(1);
                    let gt = b[i + 2..]
                        .iter()
                        .position(|&c| c == b'>')
                        .map(|r| i + 2 + r)
                        .ok_or_else(|| ImageError("SVG unterminated closing tag".into()))?;
                    i = gt + 1;
                } else {
                    // Open tag: validate entities inside attribute quotes and detect self-closing.
                    let mut j = i + 1;
                    let mut closed = false;
                    let mut self_closing = false;
                    while j < b.len() {
                        if b[j] == b'"' || b[j] == b'\'' {
                            let q = b[j];
                            j += 1;
                            while j < b.len() && b[j] != q {
                                if b[j] == b'&' {
                                    let semi = b[j + 1..]
                                        .iter()
                                        .position(|&c| c == b';')
                                        .map(|r| j + 1 + r)
                                        .ok_or_else(|| ImageError("SVG unterminated attr entity".into()))?;
                                    if !is_allowed_entity(&b[j + 1..semi]) {
                                        return Err(ImageError("SVG custom XML entity in attribute".into()));
                                    }
                                    j = semi + 1;
                                    continue;
                                }
                                j += 1;
                            }
                            if j >= b.len() {
                                return Err(ImageError("SVG unterminated attribute quote".into()));
                            }
                            j += 1;
                            continue;
                        }
                        if b[j] == b'>' {
                            self_closing = j > i + 1 && b[j - 1] == b'/';
                            j += 1;
                            closed = true;
                            break;
                        }
                        j += 1;
                    }
                    if !closed {
                        return Err(ImageError("SVG unterminated open tag".into()));
                    }
                    if !self_closing {
                        depth += 1;
                        if depth > max_depth {
                            return Err(ImageError(format!(
                                "SVG exceeds maximum nesting depth of {max_depth}"
                            )));
                        }
                    }
                    i = j;
                }
            }
            _ => i += 1,
        }
    }
    Ok(())
}

fn is_allowed_entity(name: &[u8]) -> bool {
    if matches!(name, b"amp" | b"lt" | b"gt" | b"quot" | b"apos") {
        return true;
    }
    if let Some(hex) = name.strip_prefix(b"#x").or_else(|| name.strip_prefix(b"#X")) {
        return !hex.is_empty() && hex.len() <= 6 && hex.iter().all(|c| c.is_ascii_hexdigit());
    }
    if let Some(dec) = name.strip_prefix(b"#") {
        return !dec.is_empty() && dec.len() <= 7 && dec.iter().all(|c| c.is_ascii_digit());
    }
    false
}

/// Returns `Some((w, h))` when the root `<svg>` has a small positive integer `viewBox` (`<= 32x32`)
/// and declares `shape-rendering="crispEdges"` on the root or any element.
fn detect_crisp_edges(doc: &usvg::roxmltree::Document<'_>) -> Option<(u32, u32)> {
    let root = doc.root_element();
    let (w, h) = if let Some(vb) = root.attribute("viewBox") {
        let nums: Vec<f64> = vb
            .split(|c: char| c.is_ascii_whitespace() || c == ',')
            .filter(|s| !s.is_empty())
            .filter_map(|s| s.parse::<f64>().ok())
            .collect();
        if nums.len() != 4 {
            return None;
        }
        (nums[2], nums[3])
    } else {
        let wa = root.attribute("width")?.trim().strip_suffix("px").unwrap_or(root.attribute("width")?.trim());
        let ha = root.attribute("height")?.trim().strip_suffix("px").unwrap_or(root.attribute("height")?.trim());
        (wa.parse::<f64>().ok()?, ha.parse::<f64>().ok()?)
    };

    if !w.is_finite() || !h.is_finite() || w < 1.0 || h < 1.0 {
        return None;
    }
    let rw = w.round();
    let rh = h.round();
    if (w - rw).abs() > 1e-4 || (h - rh).abs() > 1e-4 {
        return None;
    }
    let iw = rw as u32;
    let ih = rh as u32;
    if iw == 0 || ih == 0 || iw > MAX_CRISP_VIEWBOX_SIDE || ih > MAX_CRISP_VIEWBOX_SIDE {
        return None;
    }

    let has_crisp = doc.descendants().any(|n| {
        if !n.is_element() {
            return false;
        }
        if let Some(sr) = n.attribute("shape-rendering") {
            if sr.trim().eq_ignore_ascii_case("crispedges") {
                return true;
            }
        }
        if let Some(st) = n.attribute("style") {
            let lower = st.to_ascii_lowercase();
            if lower.contains("shape-rendering") && lower.contains("crispedges") {
                return true;
            }
        }
        false
    });

    if has_crisp { Some((iw, ih)) } else { None }
}

fn layer_int_rect(bbox: tiny_skia::NonZeroRect, pad: i32) -> Option<tiny_skia::IntRect> {
    let l = (bbox.left().floor() as i64).checked_sub(i64::from(pad))?;
    let t = (bbox.top().floor() as i64).checked_sub(i64::from(pad))?;
    let r = (bbox.right().ceil() as i64).checked_add(i64::from(pad))?;
    let b = (bbox.bottom().ceil() as i64).checked_add(i64::from(pad))?;
    tiny_skia::IntRect::from_ltrb(
        i32::try_from(l).ok()?,
        i32::try_from(t).ok()?,
        i32::try_from(r).ok()?,
        i32::try_from(b).ok()?,
    )
}

fn fit_to_rect(r: tiny_skia::IntRect, bounds: tiny_skia::IntRect) -> Option<tiny_skia::IntRect> {
    let l = r.left().max(bounds.left());
    let t = r.top().max(bounds.top());
    let ri = r.right().min(bounds.right());
    let b = r.bottom().min(bounds.bottom());
    tiny_skia::IntRect::from_ltrb(l, t, ri, b)
}

fn check_tree_budget(
    tree: &usvg::Tree,
    root_transform: tiny_skia::Transform,
    canvas_w: u32,
    canvas_h: u32,
) -> Result<(), ImageError> {
    let max_side = f64::from(MAX_SVG_SIDE);
    let mut nodes = 0usize;
    let mut bytes = f64::from(canvas_w) * f64::from(canvas_h) * 4.0;
    if !bytes.is_finite() || bytes > MAX_DECODED_BYTES {
        return Err(ImageError("SVG exceeds pixel budget".into()));
    }

    let mut add_bytes = |add: f64| -> Result<(), ImageError> {
        bytes += add;
        if !bytes.is_finite() || bytes > MAX_DECODED_BYTES {
            return Err(ImageError("SVG exceeds decoded pixel budget".into()));
        }
        Ok(())
    };

    let mut stack: Vec<(&usvg::Group, tiny_skia::Transform, u32, u32)> =
        vec![(tree.root(), root_transform, canvas_w, canvas_h)];

    while let Some((group, transform, cur_w, cur_h)) = stack.pop() {
        let max_bbox = i32::try_from(cur_w).ok().and_then(|wi| {
            let hi = i32::try_from(cur_h).ok()?;
            tiny_skia::IntRect::from_xywh(
                wi.checked_mul(-2)?,
                hi.checked_mul(-2)?,
                cur_w.checked_mul(5)?,
                cur_h.checked_mul(5)?,
            )
        });
        for node in group.children() {
            nodes += 1;
            if nodes > MAX_SVG_NODES {
                return Err(ImageError("SVG exceeds max node count".into()));
            }
            match node {
                usvg::Node::Group(g) => {
                    let g_ts = transform.pre_concat(g.transform());
                    let (mut next_w, mut next_h) = (cur_w, cur_h);
                    if g.should_isolate()
                        && let Some(bbox) = g.layer_bounding_box().and_then(|r| r.transform(g_ts))
                        && let Some(bounds) = max_bbox
                    {
                        if !bbox.x().is_finite()
                            || !bbox.y().is_finite()
                            || !bbox.width().is_finite()
                            || !bbox.height().is_finite()
                        {
                            return Err(ImageError("SVG invalid layer size".into()));
                        }
                        let raw_ibbox = layer_int_rect(bbox, if g.filters().is_empty() { 2 } else { 0 })
                            .ok_or_else(|| ImageError("SVG layer bounds out of range".into()))?;
                        if let Some(ibbox) = fit_to_rect(raw_ibbox, bounds) {
                            if ibbox.width() > MAX_SVG_SIDE || ibbox.height() > MAX_SVG_SIDE {
                                return Err(ImageError("SVG layer exceeds max side".into()));
                            }
                            let layer_bytes = f64::from(ibbox.width()) * f64::from(ibbox.height()) * 4.0;
                            add_bytes(layer_bytes)?;
                            next_w = ibbox.width();
                            next_h = ibbox.height();
                            let mut clip_opt = g.clip_path();
                            let mut steps = 0usize;
                            while let Some(clip) = clip_opt {
                                steps += 1;
                                if steps > MAX_SVG_DEPTH {
                                    return Err(ImageError("SVG clip nesting too deep".into()));
                                }
                                add_bytes(layer_bytes)?;
                                stack.push((clip.root(), g_ts.pre_concat(clip.transform()), next_w, next_h));
                                clip_opt = clip.clip_path();
                            }
                            let mut mask_opt = g.mask();
                            let mut msteps = 0usize;
                            while let Some(mask) = mask_opt {
                                msteps += 1;
                                if msteps > MAX_SVG_DEPTH {
                                    return Err(ImageError("SVG mask nesting too deep".into()));
                                }
                                add_bytes(layer_bytes)?;
                                stack.push((mask.root(), g_ts, next_w, next_h));
                                mask_opt = mask.mask();
                            }
                            for filter in g.filters() {
                                for prim in filter.primitives() {
                                    if let usvg::filter::Kind::Image(img) = prim.kind() {
                                        stack.push((img.root(), g_ts, next_w, next_h));
                                    }
                                }
                            }
                        }
                    }
                    stack.push((g, g_ts, next_w, next_h));
                }
                usvg::Node::Path(p) => {
                    if !p.is_visible() {
                        continue;
                    }
                    let patterns = [
                        p.fill().and_then(|f| match f.paint() {
                            usvg::Paint::Pattern(pat) => Some(pat),
                            _ => None,
                        }),
                        p.stroke().and_then(|s| match s.paint() {
                            usvg::Paint::Pattern(pat) => Some(pat),
                            _ => None,
                        }),
                    ];
                    for pat in patterns.into_iter().flatten() {
                        let ts2 = transform.pre_concat(pat.transform());
                        let (sx, sy) = ts2.get_scale();
                        let rect = pat.rect();
                        let pw = (f64::from(rect.width()) * f64::from(sx)).round();
                        let ph = (f64::from(rect.height()) * f64::from(sy)).round();
                        if !pw.is_finite() || !ph.is_finite() || pw > max_side || ph > max_side {
                            return Err(ImageError("SVG pattern tile too large".into()));
                        }
                        if pw >= 1.0 && ph >= 1.0 {
                            add_bytes(pw * ph * 4.0)?;
                            stack.push((pat.root(), tiny_skia::Transform::from_scale(sx, sy), pw as u32, ph as u32));
                        }
                    }
                }
                usvg::Node::Image(img) => {
                    if !img.is_visible() {
                        continue;
                    }
                    match img.kind() {
                        usvg::ImageKind::SVG(sub) => {
                            add_bytes(f64::from(cur_w) * f64::from(cur_h) * 4.0)?;
                            stack.push((sub.root(), transform, cur_w, cur_h));
                        }
                        _ => {
                            let sz = img.size();
                            let (iw, ih) = (f64::from(sz.width()), f64::from(sz.height()));
                            if !iw.is_finite() || !ih.is_finite() || iw > max_side || ih > max_side {
                                return Err(ImageError("SVG embedded image too large".into()));
                            }
                            add_bytes(iw * ih * 4.0)?;
                        }
                    }
                }
                usvg::Node::Text(t) => {
                    stack.push((t.flattened(), transform, cur_w, cur_h));
                }
            }
        }
    }
    Ok(())
}

fn find_subslice(b: &[u8], start: usize, needle: &[u8]) -> Option<usize> {
    b.get(start..)?.windows(needle.len()).position(|w| w == needle).map(|r| start + r)
}

fn starts_with_icase(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.len() >= needle.len() && haystack[..needle.len()].eq_ignore_ascii_case(needle)
}
