//! C ABI bridge for hardened SVG rasterization with Display P3 output on iOS (`RuneKit.xcframework`).

use std::ffi::c_void;
use std::slice;

/// Error type expected by the staged read-only `svg/budget.rs` and `svg/css.rs` modules from Rune.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ImageError(pub String);

mod mermaid;
mod media;
mod p3;
mod render;

#[allow(dead_code)]
mod svg {
    pub(super) mod imp {
        pub(super) const MAX_SVG_NODES: usize = 100_000;
    }
    pub(super) mod budget;
    pub(super) mod css;

    pub(crate) fn check_xml_budget(
        doc: &resvg::usvg::roxmltree::Document<'_>,
        max_xml_depth: usize,
        max_bytes: usize,
    ) -> Result<(), crate::ImageError> {
        budget::check_xml_budget(doc, max_xml_depth, max_bytes)
    }
}

#[cfg(test)]
mod tests;

pub const RUNE_SVG_FLAG_NONE: u32 = 0;
pub const RUNE_SVG_FLAG_CRISP_EDGES: u32 = 1 << 0;
pub const RUNE_SVG_FLAG_THEME_ADAPTIVE: u32 = 1 << 1;

pub type RuneSVGRasterDecodeFn = unsafe extern "C" fn(
    ctx: *mut c_void,
    bytes_ptr: *const u8,
    bytes_len: usize,
    max_side: u32,
    out_len: *mut usize,
) -> *mut u8;

pub type RuneSVGRasterFreeFn = unsafe extern "C" fn(
    ctx: *mut c_void,
    rgba_ptr: *mut u8,
    rgba_len: usize,
);

#[repr(C)]
pub struct RuneSVGRenderResult {
    pub rgba_ptr: *mut u8,
    pub rgba_len: usize,
    pub width: u32,
    pub height: u32,
    pub intrinsic_width: u32,
    pub intrinsic_height: u32,
    pub flags: u32,
}

impl RuneSVGRenderResult {
    const fn empty() -> Self {
        Self {
            rgba_ptr: std::ptr::null_mut(),
            rgba_len: 0,
            width: 0,
            height: 0,
            intrinsic_width: 0,
            intrinsic_height: 0,
            flags: RUNE_SVG_FLAG_NONE,
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn rune_svg_render(
    svg_ptr: *const u8,
    svg_len: usize,
    max_side: u32,
    dark: bool,
    raster_decode: Option<RuneSVGRasterDecodeFn>,
    raster_free: Option<RuneSVGRasterFreeFn>,
    raster_ctx: *mut c_void,
) -> RuneSVGRenderResult {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
    if svg_ptr.is_null() || svg_len == 0 || max_side == 0 {
        return RuneSVGRenderResult::empty();
    }
    let bytes = unsafe { slice::from_raw_parts(svg_ptr, svg_len) };
    let host_decoder = raster_decode.map(|decode| render::HostRasterDecoder {
        decode,
        free: raster_free,
        ctx: raster_ctx as usize,
    });
    match render::render_svg(bytes, max_side, dark, host_decoder) {
        Ok(out) => {
            let boxed: Box<[u8]> = out.rgba.into_boxed_slice();
            let len = boxed.len();
            if len == 0 {
                return RuneSVGRenderResult::empty();
            }
            RuneSVGRenderResult {
                rgba_ptr: Box::into_raw(boxed) as *mut u8,
                rgba_len: len,
                width: out.width,
                height: out.height,
                intrinsic_width: out.intrinsic_width,
                intrinsic_height: out.intrinsic_height,
                flags: out.flags,
            }
        }
        Err(_) => RuneSVGRenderResult::empty(),
    }

    })).unwrap_or_else(|_| RuneSVGRenderResult::empty())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn rune_svg_free_result(result: RuneSVGRenderResult) {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
    if !result.rgba_ptr.is_null() && result.rgba_len > 0 {
        let slice_ptr = std::ptr::slice_from_raw_parts_mut(result.rgba_ptr, result.rgba_len);
        drop(unsafe { Box::from_raw(slice_ptr) });
    }

    })).unwrap_or_else(|_| ())
}
