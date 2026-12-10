//! Minimal pure-Rust shim providing the exact color, token, geometry, and text-measurement
//! types used by `rune-mermaid`, with zero external crate dependencies.

#![forbid(unsafe_code)]

use std::cell::Cell;
use std::hash::{Hash, Hasher};

// ---------------------------------------------------------------------------
// Color (exact math from rune-core/src/color.rs and rune-motion/src/value.rs)
// ---------------------------------------------------------------------------

pub mod color {
    /// Linear sRGB `[r, g, b]` to OKLab `[L, a, b]` (Björn Ottosson's matrices).
    pub fn linear_to_oklab(r: f32, g: f32, b: f32) -> [f32; 3] {
        let l = (0.412_221_47 * r + 0.536_332_55 * g + 0.051_445_995 * b).cbrt();
        let m = (0.211_903_5 * r + 0.680_699_5 * g + 0.107_396_96 * b).cbrt();
        let s = (0.088_302_46 * r + 0.281_718_85 * g + 0.629_978_7 * b).cbrt();
        [
            0.210_454_26 * l + 0.793_617_8 * m - 0.004_072_047 * s,
            1.977_998_5 * l - 2.428_592_2 * m + 0.450_593_7 * s,
            0.025_904_037 * l + 0.782_771_77 * m - 0.808_675_77 * s,
        ]
    }

    /// OKLab `[L, a, b]` to unclamped linear sRGB `[r, g, b]`.
    pub fn oklab_to_linear([ll, a, b]: [f32; 3]) -> [f32; 3] {
        let l = ll + 0.396_337_78 * a + 0.215_803_76 * b;
        let m = ll - 0.105_561_346 * a - 0.063_854_17 * b;
        let s = ll - 0.089_484_18 * a - 1.291_485_5 * b;
        let (l, m, s) = (l * l * l, m * m * m, s * s * s);
        [
            4.076_741_7 * l - 3.307_711_6 * m + 0.230_969_94 * s,
            -1.268_438 * l + 2.609_757_4 * m - 0.341_319_38 * s,
            -0.004_196_086_3 * l - 0.703_418_6 * m + 1.707_614_7 * s,
        ]
    }

    pub fn srgb_decode(c: f32) -> f32 {
        if c <= 0.040_45 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) }
    }

    pub fn srgb_encode(c: f32) -> f32 {
        if c <= 0.003_130_8 { c * 12.92 } else { 1.055 * c.powf(1.0 / 2.4) - 0.055 }
    }

    /// `#rgb`, `#rrggbb` or `#rrggbbaa` (sRGB) to linear [`super::Color`].
    pub fn hex(s: &str) -> Option<super::Color> {
        let h = s.strip_prefix('#')?;
        let p = |i: usize| u8::from_str_radix(h.get(i..i + 2)?, 16).ok().map(|v| v as f32 / 255.0);
        let (r, g, b, a) = match h.len() {
            3 => {
                let q = |i: usize| u8::from_str_radix(&h[i..i + 1], 16).ok().map(|v| (v * 17) as f32 / 255.0);
                (q(0)?, q(1)?, q(2)?, 1.0)
            }
            6 => (p(0)?, p(2)?, p(4)?, 1.0),
            8 => (p(0)?, p(2)?, p(4)?, p(6)?),
            _ => return None,
        };
        Some(super::Color { r: srgb_decode(r), g: srgb_decode(g), b: srgb_decode(b), a })
    }
}

pub(crate) fn hash_bits(x: f32) -> u32 {
    if x == 0.0 { 0 } else if x.is_nan() { f32::NAN.to_bits() } else { x.to_bits() }
}

#[derive(Clone, Copy, Debug, PartialEq, Default)]
pub struct Color {
    pub r: f32,
    pub g: f32,
    pub b: f32,
    pub a: f32,
}

impl Hash for Color {
    fn hash<H: Hasher>(&self, state: &mut H) {
        [self.r, self.g, self.b, self.a].map(hash_bits).hash(state);
    }
}

pub fn oklch(l: f32, c: f32, h: f32) -> Color {
    oklcha(l, c, h, 1.0)
}

pub fn oklcha(l: f32, c: f32, h: f32, a: f32) -> Color {
    let (s, co) = h.to_radians().sin_cos();
    Color::from_oklab([l, c * co, c * s, a])
}

impl Color {
    pub const TRANSPARENT: Color = Color { r: 0.0, g: 0.0, b: 0.0, a: 0.0 };
    pub const WHITE: Color = Color { r: 1.0, g: 1.0, b: 1.0, a: 1.0 };
    pub const BLACK: Color = Color { r: 0.0, g: 0.0, b: 0.0, a: 1.0 };

    pub fn alpha(self, a: f32) -> Color {
        Color { a, ..self }
    }

    pub fn mix(self, other: Color, t: f32) -> Color {
        let m = |a: f32, b: f32| a + (b - a) * t;
        Color { r: m(self.r, other.r), g: m(self.g, other.g), b: m(self.b, other.b), a: m(self.a, other.a) }
    }

    pub fn to_oklab(self) -> [f32; 4] {
        let [l, a, b] = color::linear_to_oklab(self.r, self.g, self.b);
        [l, a, b, self.a]
    }

    pub fn from_oklab([ll, aa, bb, alpha]: [f32; 4]) -> Color {
        let [r, g, b] = color::oklab_to_linear([ll, aa, bb]).map(|c| c.clamp(0.0, 1.0));
        Color { r, g, b, a: alpha.clamp(0.0, 1.0) }
    }

    pub fn luminance(self) -> f32 {
        0.2126 * self.r + 0.7152 * self.g + 0.0722 * self.b
    }

    pub fn hex(self) -> String {
        let enc = |c: f32| (color::srgb_encode(c.clamp(0.0, 1.0)) * 255.0).round() as u8;
        format!("#{:02x}{:02x}{:02x}{:02x}", enc(self.r), enc(self.g), enc(self.b), (self.a.clamp(0.0, 1.0) * 255.0).round() as u8)
    }
}

// ---------------------------------------------------------------------------
// Design tokens (exact values from rune-core/src/tok.rs)
// ---------------------------------------------------------------------------

pub mod tok {
    use super::{Color, hash_bits, oklch, oklcha};
    use std::hash::{Hash, Hasher};

    #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Default)]
    pub enum Family {
        #[default]
        Sans,
        Mono,
        Named(&'static str),
        SystemMono,
    }

    #[derive(Clone, Copy, Debug, Default, PartialEq)]
    pub enum OpticalSize {
        #[default]
        Auto,
        FontDefault,
        Fixed(f32),
    }

    impl Hash for OpticalSize {
        fn hash<H: Hasher>(&self, state: &mut H) {
            std::mem::discriminant(self).hash(state);
            if let OpticalSize::Fixed(size) = self {
                hash_bits(*size).hash(state);
            }
        }
    }

    #[derive(Clone, Copy, Debug, PartialEq)]
    pub struct TextStyle {
        pub size: f32,
        pub weight: f32,
        pub family: Family,
        pub line_height: f32,
        pub tracking: f32,
        pub variations: &'static str,
        pub features: &'static str,
        pub optical_size: OpticalSize,
        pub italic: bool,
    }

    impl Hash for TextStyle {
        fn hash<H: Hasher>(&self, state: &mut H) {
            let TextStyle { size, weight, family, line_height, tracking, variations, features, optical_size, italic } = *self;
            [size, weight, line_height, tracking].map(hash_bits).hash(state);
            (family, variations, features, optical_size, italic).hash(state);
        }
    }

    impl TextStyle {
        pub const fn new(size: f32, weight: f32) -> TextStyle {
            TextStyle {
                size,
                weight,
                family: Family::Sans,
                line_height: 0.0,
                tracking: 0.0,
                variations: "",
                features: "",
                optical_size: OpticalSize::Auto,
                italic: false,
            }
        }
        pub const fn italic(self) -> TextStyle {
            TextStyle { italic: true, ..self }
        }
        pub const fn mono(self) -> TextStyle {
            TextStyle { family: Family::Mono, ..self }
        }
        pub const fn family(self, family: Family) -> TextStyle {
            TextStyle { family, ..self }
        }
        pub const fn lh(self, line_height: f32) -> TextStyle {
            TextStyle { line_height, ..self }
        }
        pub fn line_px(&self) -> f32 {
            if self.line_height > 0.0 { self.line_height } else { self.size * 1.25 }
        }
    }

    #[derive(Clone, Copy, Debug)]
    pub struct Theme {
        pub bg: Color,
        pub card: Color,
        pub card_border: Color,
        pub text: Color,
        pub text_secondary: Color,
        pub separator: Color,
    }

    pub fn theme(dark: bool) -> Theme {
        if dark {
            Theme {
                bg: oklch(0.185, 0.004, 265.0),
                card: oklch(0.232, 0.005, 265.0),
                card_border: oklcha(1.0, 0.0, 0.0, 0.05),
                text: oklch(0.955, 0.003, 265.0),
                text_secondary: oklch(0.72, 0.008, 265.0),
                separator: oklcha(1.0, 0.0, 0.0, 0.055),
            }
        } else {
            Theme {
                bg: oklch(0.958, 0.004, 265.0),
                card: oklch(1.0, 0.0, 0.0),
                card_border: oklcha(0.0, 0.0, 0.0, 0.1),
                text: oklch(0.225, 0.006, 265.0),
                text_secondary: oklch(0.5, 0.01, 265.0),
                separator: oklcha(0.0, 0.0, 0.0, 0.13),
            }
        }
    }
}

pub use tok::TextStyle;

// ---------------------------------------------------------------------------
// Text alignment, spans, and pluggable text measurement
// ---------------------------------------------------------------------------

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum Align {
    #[default]
    Start,
    Center,
    End,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum LineCap {
    #[default]
    Butt,
    Round,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Span {
    pub start: usize,
    pub end: usize,
    pub mono: bool,
    pub size: Option<f32>,
    pub bg: Option<Color>,
    pub bg_pad: f32,
}

impl Span {
    pub fn new(start: usize, end: usize) -> Self {
        Self { start, end, mono: false, size: None, bg: None, bg_pad: 0.0 }
    }
    pub fn mono(mut self) -> Self {
        self.mono = true;
        self
    }
    pub fn size(mut self, size: f32) -> Self {
        self.size = Some(size);
        self
    }
}

#[derive(Clone, Copy, Debug, Default)]
pub struct TextHighlight;

pub type MeasureFn = fn(usize, &str, f32, f32, bool, Option<f32>) -> (f32, f32);

thread_local! {
    static MEASURE_HOOK: Cell<Option<(MeasureFn, usize)>> = const { Cell::new(None) };
}

pub fn with_measure_hook<R>(hook: Option<(MeasureFn, usize)>, f: impl FnOnce() -> R) -> R {
    struct Guard(Option<(MeasureFn, usize)>);
    impl Drop for Guard {
        fn drop(&mut self) {
            MEASURE_HOOK.set(self.0);
        }
    }
    let _guard = Guard(MEASURE_HOOK.replace(hook));
    f()
}

pub mod text {
    use super::{MEASURE_HOOK, Span, TextStyle, tok::Family};
    use std::ops::Range;

    pub fn font_epoch() -> u64 {
        1
    }

    pub fn measure(text: &str, spans: &[Span], style: TextStyle, max_width: Option<f32>) -> (f32, f32) {
        if text.is_empty() {
            return (0.0, style.line_px());
        }
        let whole_mono = spans.len() == 1
            && spans[0].start == 0
            && spans[0].end == text.len()
            && spans[0].mono;
        let is_mono = whole_mono || matches!(style.family, Family::Mono | Family::SystemMono);
        let eff_size = if whole_mono { spans[0].size.unwrap_or(style.size) } else { style.size };
        let pill_slack = if !whole_mono && !spans.is_empty() { spans.len() as f32 * 5.0 } else { 0.0 };

        if let Some((hook, ctx)) = MEASURE_HOOK.get() {
            let max_w = max_width.map(|w| (w - pill_slack).max(1.0));
            let (w, h) = hook(ctx, text, eff_size, style.weight, is_mono, max_w);
            let w = if w.is_finite() && w >= 0.0 { w + if max_width.is_none() { pill_slack } else { 0.0 } } else { 0.0 };
            let h = if h.is_finite() && h > 0.0 { h.max(style.line_px()) } else { style.line_px() };
            return (w, h);
        }

        estimate_measure(text, eff_size, style.line_px(), is_mono, max_width)
    }

    /// Deterministic fallback text measurement used when no platform CoreText hook is registered
    /// (for pure-Rust unit tests).
    fn estimate_measure(text: &str, font_size: f32, line_h: f32, is_mono: bool, max_width: Option<f32>) -> (f32, f32) {
        let char_w = font_size * if is_mono { 0.61 } else { 0.54 };
        let mut max_line_w: f32 = 0.0;
        let mut lines: usize = 0;

        for raw_line in text.split('\n') {
            if let Some(limit) = max_width.filter(|w| *w > 0.0) {
                let mut cur_w: f32 = 0.0;
                let mut any = false;
                for word in raw_line.split_whitespace() {
                    let word_w = word.chars().count() as f32 * char_w;
                    let space_w = if any { char_w * 0.55 } else { 0.0 };
                    if any && cur_w + space_w + word_w > limit {
                        max_line_w = max_line_w.max(cur_w);
                        lines += 1;
                        cur_w = word_w;
                    } else {
                        cur_w += space_w + word_w;
                        any = true;
                    }
                }
                max_line_w = max_line_w.max(cur_w);
                lines += 1;
            } else {
                let w = raw_line.chars().count() as f32 * char_w;
                max_line_w = max_line_w.max(w);
                lines += 1;
            }
        }

        (max_line_w.ceil(), (lines.max(1) as f32 * line_h).ceil())
    }

    pub fn measure_lines(text: &str, style: TextStyle, _max_width: Option<f32>) -> Vec<(Range<usize>, f32)> {
        let lh = style.line_px();
        let baseline = style.size * 0.82;
        let mut out = Vec::new();
        let mut start = 0usize;
        for (idx, line) in text.split('\n').enumerate() {
            let end = start + line.len();
            out.push((start..end, baseline + idx as f32 * lh));
            start = end + 1;
        }
        out
    }
}

// ---------------------------------------------------------------------------
// Shape (records vector ops in piece-local coordinates for export)
// ---------------------------------------------------------------------------

#[derive(Clone, Debug)]
pub enum ShapeOp {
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

#[derive(Clone, Debug, Default)]
pub struct Shape {
    pub ops: Vec<ShapeOp>,
    pub view_box: Option<[f32; 2]>,
}

impl Shape {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn fill(mut self, points: Vec<[f32; 2]>, color: Color) -> Self {
        self.ops.push(ShapeOp::Fill { points, color });
        self
    }

    pub fn stroke_with(mut self, points: Vec<[f32; 2]>, closed: bool, width: f32, cap: LineCap, color: Color) -> Self {
        self.ops.push(ShapeOp::Stroke { points, closed, width, cap, color });
        self
    }

    pub fn view_box(mut self, w: f32, h: f32) -> Self {
        self.view_box = Some([w, h]);
        self
    }
}

// ---------------------------------------------------------------------------
// Lightweight no-op stubs for Rune UI element builders (unused on iOS)
// ---------------------------------------------------------------------------

#[derive(Clone, Copy, Debug, Default)]
pub struct Effect;

impl Effect {
    pub const IDENTITY: Effect = Effect;
}

#[derive(Clone, Copy, Debug, Default)]
pub struct Transition {
    pub insertion: Effect,
    pub removal: Effect,
}

impl Transition {
    pub fn none() -> Self { Self::default() }
    pub fn opacity() -> Self { Self::default() }
    pub fn scale(_s: f32) -> Self { Self::default() }
    pub fn draw() -> Self { Self::default() }
}

#[derive(Clone, Debug, Default)]
pub struct El;

impl El {
    pub fn key(self, _k: impl Into<String>) -> Self { self }
    pub fn w_full(self) -> Self { self }
    pub fn w(self, _w: f32) -> Self { self }
    pub fn size(self, _w: f32, _h: f32) -> Self { self }
    pub fn items_center(self) -> Self { self }
    pub fn padding(self, _p: f32) -> Self { self }
    pub fn radius(self, _r: f32) -> Self { self }
    pub fn fill(self, _c: Color) -> Self { self }
    pub fn border(self, _w: f32, _c: Color) -> Self { self }
    pub fn clip_rounded(self, _r: f32) -> Self { self }
    pub fn clip_fade(self, _l: f32, _t: f32, _r: f32, _b: f32) -> Self { self }
    pub fn animate_layout(self) -> Self { self }
    pub fn transition(self, _t: Transition) -> Self { self }
    pub fn enter_delay(self, _d: f32) -> Self { self }
    pub fn gap(self, _g: f32) -> Self { self }
    pub fn child(self, _c: El) -> Self { self }
    pub fn font(self, _f: TextStyle) -> Self { self }
    pub fn color(self, _c: Color) -> Self { self }
    pub fn align(self, _a: Align) -> Self { self }
    pub fn spans(self, _s: Vec<Span>) -> Self { self }
    pub fn span_radius(self, _r: f32) -> Self { self }
    pub fn wrap(self) -> Self { self }
    pub fn text_highlights(self, _h: Vec<TextHighlight>) -> Self { self }
    pub fn absolute(self, _x: f32, _y: f32) -> Self { self }
    pub fn offset(self, _x: f32, _y: f32) -> Self { self }
    pub fn origin(self, _x: f32, _y: f32) -> Self { self }
    pub fn scale(self, _s: f32) -> Self { self }
    pub fn group_opacity(self, _off: f32, _on: f32) -> Self { self }
    pub fn instant_changes(self) -> Self { self }
    pub fn hover_group(self) -> Self { self }
    pub fn a11y_hidden(self) -> Self { self }
}

pub fn el() -> El { El }
pub fn col() -> El { El }
pub fn text(_s: impl Into<String>) -> El { El }
pub fn canvas(_s: Shape) -> El { El }

pub fn register_thread_rest_hook(_f: fn()) {}
pub fn commit_generation() -> u64 { 1 }