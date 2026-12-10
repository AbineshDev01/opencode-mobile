#ifndef RUNE_MERMAID_H
#define RUNE_MERMAID_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*RuneMermaidMeasureFn)(
    void *ctx,
    const uint8_t *utf8_ptr,
    size_t utf8_len,
    float font_size,
    float font_weight,
    bool is_mono,
    float max_width,
    float *out_width,
    float *out_height
);

/// Renders a Mermaid diagram source to a UTF-8 JSON scene document.
///
/// - `streaming_mode`: 0 = still, 1 = growing (keeps steady layout memory for `stream_id`),
///   2 = settled (evicts steady memory for `stream_id` and lays out fresh).
/// - Returns NULL when unsupported, empty, or over size limits.
/// - Caller must free non-NULL results with `rune_mermaid_free_string(ptr, *out_len)`.
uint8_t *rune_mermaid_render_json(
    const uint8_t *utf8_ptr,
    size_t utf8_len,
    bool dark,
    float max_width,
    uint8_t streaming_mode,
    uint64_t stream_id,
    RuneMermaidMeasureFn measure_fn,
    void *measure_ctx,
    size_t *out_len
);

/// Returns true when `utf8_ptr[..utf8_len]` parses as a supported Mermaid diagram.
bool rune_mermaid_is_supported(const uint8_t *utf8_ptr, size_t utf8_len);

/// Evicts any steady-layout streaming memory held for `stream_id`.
void rune_mermaid_drop_stream(uint64_t stream_id);

/// Frees a buffer returned by `rune_mermaid_render_json`.
void rune_mermaid_free_string(uint8_t *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* RUNE_MERMAID_H */