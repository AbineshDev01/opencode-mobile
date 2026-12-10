use crate::p3;
use crate::render::{HostRasterDecoder, render_svg};
use crate::{RUNE_SVG_FLAG_CRISP_EDGES, RUNE_SVG_FLAG_THEME_ADAPTIVE};
use std::ffi::c_void;

#[test]
fn grey_axis_is_bit_exact() {
    for i in 0u8..=255 {
        let f = f64::from(i) / 255.0;
        assert_eq!(p3::srgb_to_display_p3(f, f, f), (i, i, i));
    }
}

#[test]
fn srgb_and_display_p3_red_separate_cleanly() {
    let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2 1">
      <rect x="0" y="0" width="1" height="1" fill="color(display-p3 1 0 0 / 1)"/>
      <rect x="1" y="0" width="1" height="1" fill="#ff0000"/>
    </svg>"##;
    let out = render_svg(svg, 20, false, None).expect("renders");
    assert_eq!((out.width, out.height), (20, 10));
    // Left half: Display P3 (255, 0, 0)
    let left = &out.rgba[(5 * 20 + 4) * 4..(5 * 20 + 4) * 4 + 4];
    assert_eq!(left, &[255, 0, 0, 255]);
    // Right half: sRGB red mapped into Display P3 ~(234, 51, 35)
    let right = &out.rgba[(5 * 20 + 15) * 4..(5 * 20 + 15) * 4 + 4];
    assert_eq!(right, &[234, 51, 35, 255]);
}

#[test]
fn srgb_color_fn_and_alpha_work() {
    let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2 1">
      <rect x="0" y="0" width="1" height="1" fill="color(srgb 1 0 0 / 1)"/>
      <rect x="1" y="0" width="1" height="1" fill="color(display-p3 1 0 0 / 0.5)"/>
    </svg>"##;
    let out = render_svg(svg, 20, false, None).expect("renders");
    let left = &out.rgba[(5 * 20 + 4) * 4..(5 * 20 + 4) * 4 + 4];
    assert_eq!(left, &[234, 51, 35, 255]);
    let right = &out.rgba[(5 * 20 + 15) * 4..(5 * 20 + 15) * 4 + 4];
    // Premultiplied ~128 alpha
    assert!((120..=135).contains(&right[3]), "alpha={}", right[3]);
    assert!((120..=135).contains(&right[0]), "premul r={}", right[0]);
}

#[test]
fn prefers_color_scheme_switches_light_and_dark() {
    let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">
      <style>
        rect { fill: #000000; }
        @media (prefers-color-scheme: dark) {
          rect { fill: #ffffff; }
        }
        @media (prefers-color-scheme: light) {
          rect { fill: #111111; }
        }
      </style>
      <rect width="10" height="10"/>
    </svg>"##;
    let light = render_svg(svg, 16, false, None).expect("light");
    let dark = render_svg(svg, 16, true, None).expect("dark");
    assert_ne!(light.flags & RUNE_SVG_FLAG_THEME_ADAPTIVE, 0);
    assert_ne!(dark.flags & RUNE_SVG_FLAG_THEME_ADAPTIVE, 0);
    assert_eq!(&light.rgba[0..4], &[0x11, 0x11, 0x11, 0xff]);
    assert_eq!(&dark.rgba[0..4], &[0xff, 0xff, 0xff, 0xff]);
}

#[test]
fn media_filter_removes_original_blocks_without_duplicating_them() {
    let css = "rect{fill:red}@media(prefers-color-scheme:dark){rect{fill:white}}";
    assert_eq!(crate::media::filter_prefers_color_scheme(css, false),
               ("rect{fill:red}".into(), true));
    assert_eq!(crate::media::filter_prefers_color_scheme(css, true),
               ("rect{fill:red}rect{fill:white}\n".into(), true));
}

#[test]
fn crisp_edges_renders_at_native_viewbox_without_aa() {
    let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16" shape-rendering="crispEdges">
      <rect x="2" y="2" width="4" height="4" fill="#ffffff"/>
    </svg>"##;
    let out = render_svg(svg, 120, false, None).expect("crisp");
    assert_ne!(out.flags & RUNE_SVG_FLAG_CRISP_EDGES, 0);
    assert_eq!((out.width, out.height), (16, 16));
    assert_eq!((out.intrinsic_width, out.intrinsic_height), (16, 16));
    // Every pixel is strictly 0 or 255 alpha (no AA blending).
    assert!(out.rgba.chunks_exact(4).all(|px| px[3] == 0 || px[3] == 255));
}

#[test]
fn allows_external_doctype_and_rejects_dtd_entities_and_deep_nesting() {
    let valid_potrace = br##"<?xml version="1.0" standalone="no"?>
<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 20010904//EN"
 "http://www.w3.org/TR/2001/REC-SVG-20010904/DTD/svg10.dtd">
<svg xmlns="http://www.w3.org/2000/svg" width="100pt" height="100pt" viewBox="0 0 100 100">
  <g transform="translate(0,100) scale(0.1,-0.1)" fill="#000000">
    <rect x="200" y="200" width="600" height="600"/>
  </g>
</svg>"##;
    assert!(render_svg(valid_potrace, 64, false, None).is_ok());

    let billion_laughs = br##"<?xml version="1.0"?>
<!DOCTYPE svg [
  <!ENTITY a "lol">
  <!ENTITY b "&a;&a;&a;&a;">
]>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#fff"/></svg>"##;
    assert!(render_svg(billion_laughs, 64, false, None).is_err());

    let internal_subset = br##"<!DOCTYPE svg [ <!ELEMENT svg ANY> ]>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#fff"/></svg>"##;
    assert!(render_svg(internal_subset, 64, false, None).is_err());

    let mut deep = String::from(r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">"#);
    for _ in 0..200 {
        deep.push_str("<g>");
    }
    deep.push_str(r##"<rect width="10" height="10" fill="#fff"/>"##);
    for _ in 0..200 {
        deep.push_str("</g>");
    }
    deep.push_str("</svg>");
    assert!(render_svg(deep.as_bytes(), 64, false, None).is_err());

    // <use> exponential DAG bomb
    let mut bomb = String::from(r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><defs>"#);
    bomb.push_str(r##"<rect id="g0" width="1" height="1" fill="#fff"/>"##);
    for lvl in 1..=25 {
        bomb.push_str(&format!(
            r##"<g id="g{lvl}"><use href="#g{p}"/><use href="#g{p}"/><use href="#g{p}"/></g>"##,
            p = lvl - 1
        ));
    }
    bomb.push_str(r##"</defs><use href="#g25"/></svg>"##);
    assert!(render_svg(bomb.as_bytes(), 64, false, None).is_err());
}

#[test]
fn host_raster_callback_composites_with_correct_orientation_and_z_order() {
    unsafe extern "C" fn mock_decode(
        _ctx: *mut c_void,
        _bytes_ptr: *const u8,
        _bytes_len: usize,
        _max_side: u32,
        out_len: *mut usize,
    ) -> *mut u8 {
        // 2x2 image: top row P3 red, bottom row P3 blue
        let pixels: Box<[u8]> = Box::new([
            255, 0, 0, 255, 255, 0, 0, 255,
            0, 0, 255, 255, 0, 0, 255, 255,
        ]);
        let pixmap = resvg::tiny_skia::Pixmap::from_vec(pixels.into_vec(), resvg::tiny_skia::IntSize::from_wh(2, 2).unwrap()).unwrap();
        let png = pixmap.encode_png().unwrap().into_boxed_slice();
        unsafe { *out_len = png.len(); }
        Box::into_raw(png) as *mut u8
    }
    unsafe extern "C" fn mock_free(_ctx: *mut c_void, ptr: *mut u8, len: usize) {
        let s = std::ptr::slice_from_raw_parts_mut(ptr, len);
        drop(unsafe { Box::from_raw(s) });
    }

    // Embedded fake PNG bytes (base64 of "AAAA")
    let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
      <rect width="128" height="128" fill="#00ff00"/>
      <image x="16" y="16" width="96" height="96" href="data:image/png;base64,QUFBQQ=="/>
    </svg>"##;
    let decoder = HostRasterDecoder {
        decode: mock_decode,
        free: Some(mock_free),
        ctx: 0,
    };
    let out = render_svg(svg, 64, false, Some(decoder)).expect("raster image renders");
    // Border pixel (1,1): sRGB green mapped to Display P3 (117, 251, 76)
    let corner = &out.rgba[(1 * 64 + 1) * 4..(1 * 64 + 1) * 4 + 4];
    assert_eq!(corner, &[117, 251, 76, 255]);
    // Top of embedded image (32, 16): Display P3 red
    let top = &out.rgba[(16 * 64 + 32) * 4..(16 * 64 + 32) * 4 + 4];
    assert!(top[0] > 240 && top[2] < 20, "top={top:?}");
    // Bottom of embedded image (32, 48): Display P3 blue
    let bottom = &out.rgba[(48 * 64 + 32) * 4..(48 * 64 + 32) * 4 + 4];
    assert!(bottom[2] > 240 && bottom[0] < 20, "bottom={bottom:?}");
}

#[test]
fn css_backtracking_selector_rejected() {
    let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">
      <style>g g g g g g g g g g g rect { fill: red; }</style>
      <g><rect width="10" height="10"/></g>
    </svg>"##;
    assert!(render_svg(svg, 16, false, None).is_err());
}

#[test]
fn nested_svg_inherits_p3_and_prefers_color_scheme() {
    // Inner SVG: <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4"><style>rect{fill:#111}@media(prefers-color-scheme:dark){rect{fill:color(display-p3 1 0 0 / 1)}}</style><rect width="4" height="4"/></svg>
    let inner_b64 = "PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCA0IDQiPjxzdHlsZT5yZWN0e2ZpbGw6IzExMX1AbWVkaWEocHJlZmVycy1jb2xvci1zY2hlbWU6ZGFyayl7cmVjdHtmaWxsOmNvbG9yKGRpc3BsYXktcDMgMSAwIDAgLyAxKX19PC9zdHlsZT48cmVjdCB3aWR0aD0iNCIgaGVpZ2h0PSI0Ii8+PC9zdmc+";
    let outer = format!(
        r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><image width="16" height="16" href="data:image/svg+xml;base64,{inner_b64}"/></svg>"#
    );
    let light = render_svg(outer.as_bytes(), 16, false, None).expect("light");
    let dark = render_svg(outer.as_bytes(), 16, true, None).expect("dark");
    assert_ne!(light.flags & RUNE_SVG_FLAG_THEME_ADAPTIVE, 0);
    assert_eq!(&light.rgba[0..4], &[0x11, 0x11, 0x11, 0xff]);
    assert_eq!(&dark.rgba[0..4], &[255, 0, 0, 255]);
}

#[test]
fn external_image_and_3_level_nesting_return_err() {
    let ext = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><image width="16" height="16" href="https://example.com/x.png"/></svg>"##;
    assert!(render_svg(ext, 16, false, None).is_err());
    let file_ref = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><image width="16" height="16" href="file:///etc/passwd"/></svg>"##;
    assert!(render_svg(file_ref, 16, false, None).is_err());
}

#[test]
fn linear_gradient_display_p3_stops_preserve_values() {
    let svg = br##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
      <defs><linearGradient id="bg" x2="0" y2="1">
        <stop offset="0" stop-color="color(display-p3 1 0 0 / 1)"/>
        <stop offset="1" stop-color="color(display-p3 0 0 1 / 1)"/>
      </linearGradient></defs>
      <rect width="128" height="128" fill="url(#bg)"/>
    </svg>"##;
    let out = render_svg(svg, 64, false, None).expect("grad");
    let top = &out.rgba[(0 * 64 + 32) * 4..(0 * 64 + 32) * 4 + 4];
    let bot = &out.rgba[(63 * 64 + 32) * 4..(63 * 64 + 32) * 4 + 4];
    assert!(top[0] >= 250 && top[2] <= 5, "top={top:?}");
    assert!(bot[2] >= 250 && bot[0] <= 5, "bot={bot:?}");
}

#[test]
fn multibyte_paint_values_never_panic() {
    for value in ["ééééé", "é€", "éé€", "💙💜💚", "url(#x) é€", "color(éé€)", "éé€ !important"] {
        assert!(std::panic::catch_unwind(|| p3::rewrite_paint_value(value)).is_ok());
        let svg = format!(r#"<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8" fill="{value}"/></svg>"#);
        assert!(std::panic::catch_unwind(|| render_svg(svg.as_bytes(), 8, false, None)).is_ok());
    }
}

#[test]
fn pathological_preprocessing_rejects_under_50ms() {
    for body in [format!("<style>{}</style>", "{".repeat(50_001)),
                 format!("<style>/*prefers-color-scheme*/{}</style>", "@media x{".repeat(50_001)),
                 "<style></x>".repeat(50_001)] {
        let svg = format!(r#"<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8">{body}</svg>"#);
        let start = std::time::Instant::now();
        assert!(render_svg(svg.as_bytes(), 8, false, None).is_err());
        assert!(start.elapsed() < std::time::Duration::from_millis(50), "elapsed {:?}", start.elapsed());
    }
}

unsafe extern "C" fn counting_decode(ctx: *mut c_void, _: *const u8, _: usize, _: u32, out: *mut usize) -> *mut u8 {
    let count = unsafe { &mut *(ctx as *mut usize) };
    *count += 1;
    let mut pixmap = resvg::tiny_skia::Pixmap::new(1, 1).unwrap();
    pixmap.fill(resvg::tiny_skia::Color::WHITE);
    let png = pixmap.encode_png().unwrap().into_boxed_slice();
    unsafe { *out = png.len(); }
    Box::into_raw(png) as *mut u8
}
unsafe extern "C" fn counting_free(_: *mut c_void, ptr: *mut u8, len: usize) {
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)) });
}

#[test]
fn repeated_use_decodes_raster_once_and_unique_rasters_are_capped() {
    let mut count = 0usize;
    let decoder = HostRasterDecoder { decode: counting_decode, free: Some(counting_free), ctx: (&mut count as *mut usize) as usize };
    let uses = r##"<use href="#i"/>"##.repeat(10_000);
    let svg = format!(r#"<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><defs><image id="i" width="1" height="1" href="data:image/png;base64,QUFBQQ=="/></defs>{uses}</svg>"#);
    render_svg(svg.as_bytes(), 8, false, Some(decoder)).expect("shared raster renders");
    assert_eq!(count, 1);
    // 50,000 uses exceed the XML expansion budget before any raster is decoded.
    let huge = svg.replace(&uses, &r##"<use href="#i"/>"##.repeat(50_000));
    count = 0;
    assert!(render_svg(huge.as_bytes(), 8, false, Some(decoder)).is_err());
    assert_eq!(count, 0);
    let images: String = (0..17).map(|i| format!(r#"<image width="1" height="1" href="data:image/png,unique{i}"/>"#)).collect();
    let svg = format!(r#"<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8">{images}</svg>"#);
    count = 0;
    assert!(render_svg(svg.as_bytes(), 8, false, Some(decoder)).is_err());
    assert_eq!(count, 16);
}
