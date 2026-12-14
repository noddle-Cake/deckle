// Deckle scan engine: finds and follows a sheet of paper in camera frames, and turns a photo of it into a flat page.
// Plain C, no dependencies beyond libc and libm. All quads are 8 floats: x,y of top-left, top-right, bottom-right,
// bottom-left, as fractions (0..1) of the upright image.
#ifndef DECKLE_SCAN_ENGINE_H
#define DECKLE_SCAN_ENGINE_H

#include <stdint.h>

#if defined(_WIN32)
#define SE_EXPORT __declspec(dllexport)
#else
#define SE_EXPORT __attribute__((visibility("default"))) __attribute__((used))
#endif

#ifdef __cplusplus
extern "C" {
#endif

// How the tracker got this frame's quad.
#define SE_MODE_NONE 0     // no page in view
#define SE_MODE_DETECTED 1 // full search of the frame
#define SE_MODE_TRACKED 2  // followed from the last frame: only the area around the old edges was searched
#define SE_MODE_HELD 3     // the frame did not differ from the last one that was searched, so nothing was computed

// Indexes into the float array se_tracker_process fills.
#define SE_OUT_QUAD 0           // 8 floats
#define SE_OUT_FOUND 8          // 1 if a page is in view
#define SE_OUT_CONFIDENCE 9     // 0..1: share of the outline that lies on an edge in the picture
#define SE_OUT_MODE 10          // SE_MODE_*
#define SE_OUT_MOTION 11        // 0..1: share of the picture that changed since the last frame
#define SE_OUT_STABLE_SECONDS 12 // how long the page has been held still
#define SE_OUT_SCENE_CHANGED 13 // 1 once the view has changed since se_tracker_mark_captured
#define SE_OUT_COUNT 14

// Picture filters for se_enhance_rgba.
#define SE_FILTER_NONE 0
#define SE_FILTER_DOCUMENT 1 // even out lighting and shadows, white paper, keep color
#define SE_FILTER_GRAY 2     // the same, in grayscale
#define SE_FILTER_BW 3       // black and white

typedef struct se_tracker se_tracker;

SE_EXPORT se_tracker *se_tracker_create(void);
SE_EXPORT void se_tracker_destroy(se_tracker *tracker);
SE_EXPORT void se_tracker_reset(se_tracker *tracker);

// Feeds one camera frame. `pixels` is a brightness plane (pixel_stride 1) or any interleaved format whose first byte
// at each pixel is good enough as brightness (pass the pointer to that byte and the pixel size as pixel_stride).
// `rotation` is how far the frame has to be turned clockwise to be upright: 0, 90, 180 or 270.
// `time_seconds` is any clock that keeps counting. Returns 0, or -1 for bad arguments.
SE_EXPORT int32_t se_tracker_process(se_tracker *tracker, const uint8_t *pixels, int32_t width, int32_t height,
                                     int32_t row_stride, int32_t pixel_stride, int32_t rotation,
                                     double time_seconds, float *out);

// Call after taking a picture. SE_OUT_SCENE_CHANGED stays 0 until the view differs from this moment.
SE_EXPORT void se_tracker_mark_captured(se_tracker *tracker);

// Finds the page in a still picture (RGBA, upright). `hint` is a quad to start from (the live one) or NULL.
// Returns 1 and fills quad and confidence when a page was found, else 0.
SE_EXPORT int32_t se_detect_rgba(const uint8_t *rgba, int32_t width, int32_t height, int32_t row_stride,
                                 const float *hint, float *quad, float *confidence);

// Size of the flattened page for a quad in a width x height picture, no side longer than max_side.
SE_EXPORT void se_rectified_size(const float *quad, int32_t width, int32_t height, int32_t max_side,
                                 int32_t *out_width, int32_t *out_height);

// Cuts the quad out of src and flattens it into dst (out_width x out_height RGBA). Returns 0, or -1 if the quad
// cannot be flattened.
SE_EXPORT int32_t se_warp_rgba(const uint8_t *src, int32_t width, int32_t height, int32_t row_stride,
                               const float *quad, uint8_t *dst, int32_t out_width, int32_t out_height);

// Applies a SE_FILTER_* in place. Returns 0, or -1 when out of memory.
SE_EXPORT int32_t se_enhance_rgba(uint8_t *rgba, int32_t width, int32_t height, int32_t filter);

// Turns src clockwise by quarter_turns * 90 degrees into dst (which has width and height swapped for odd turns).
SE_EXPORT void se_rotate_rgba(const uint8_t *src, int32_t width, int32_t height, uint8_t *dst, int32_t quarter_turns);

// Writes RGBA pixels as a JPEG file. Returns 0, or -1 on failure.
SE_EXPORT int32_t se_write_jpeg(const char *path, const uint8_t *rgba, int32_t width, int32_t height,
                                int32_t quality);

#ifdef __cplusplus
}
#endif

#endif
