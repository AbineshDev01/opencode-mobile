#ifndef RUNE_SVG_H
#define RUNE_SVG_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Result flag bits returned via `RuneSVGRenderResult.flags`.
#define RUNE_SVG_FLAG_NONE           0u
#define RUNE_SVG_FLAG_CRISP_EDGES    (1u << 0)
#define RUNE_SVG_FLAG_THEME_ADAPTIVE (1u << 1)

/// Host callback that decodes an embedded raster image (`data:image/{png,jpeg,webp,gif}`)
/// into a profile-less PNG of Display P3 channel values (at most 240 × 240 pixels).
/// Sets out_len to the returned allocation length.
/// Returning NULL skips/rejects the embedded raster image.
typedef uint8_t *(*RuneSVGRasterDecodeFn)(
    void *ctx,
    const uint8_t *bytes_ptr,
    size_t bytes_len,
    uint32_t max_side,
    size_t *out_len
);

/// Frees the buffer returned by `RuneSVGRasterDecodeFn`.
typedef void (*RuneSVGRasterFreeFn)(
    void *ctx,
    uint8_t *rgba_ptr,
    size_t rgba_len
);

typedef struct {
    /// Premultiplied Display P3 RGBA8 pixel buffer (`width * height * 4` bytes).
    /// NULL on failure. Free with `rune_svg_free_result`.
    uint8_t *rgba_ptr;
    size_t rgba_len;
    uint32_t width;
    uint32_t height;
    /// Intrinsic SVG size (integer `viewBox` size for `crispEdges`, else rounded tree size).
    uint32_t intrinsic_width;
    uint32_t intrinsic_height;
    /// Bitmask of `RUNE_SVG_FLAG_*`.
    uint32_t flags;
} RuneSVGRenderResult;

/// Rasterizes raw UTF-8 SVG bytes into a premultiplied Display P3 RGBA8 bitmap.
RuneSVGRenderResult rune_svg_render(
    const uint8_t *svg_ptr,
    size_t svg_len,
    uint32_t max_side,
    bool dark,
    RuneSVGRasterDecodeFn raster_decode,
    RuneSVGRasterFreeFn raster_free,
    void *raster_ctx
);

/// Frees the pixel buffer owned by `result` (no-op when `rgba_ptr` is NULL).
void rune_svg_free_result(RuneSVGRenderResult result);

#ifdef __cplusplus
}
#endif

#endif /* RUNE_SVG_H */
