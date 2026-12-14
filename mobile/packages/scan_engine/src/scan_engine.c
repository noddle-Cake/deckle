#include "scan_engine.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define STB_IMAGE_WRITE_IMPLEMENTATION
#define STB_IMAGE_WRITE_STATIC
#include "third_party/stb_image_write.h"

#define PI_F 3.14159265358979f
#define LIVE_SIDE 256  // longest side of the working picture for live frames
#define FINE_SIDE 800  // longest side used to place the corners of a still picture
#define CELL 8         // side of one cell of the frame signature, in working pixels
#define MAX_LINES 16
#define THETAS 180

typedef struct { float x, y; } pt;
typedef struct { float nx, ny, c; } line_t; // nx*x + ny*y = c, (nx, ny) of length 1

typedef struct {
    int w, h, cap;
    uint8_t *gray, *blur, *tmp;
    int16_t *gx, *gy;
    uint16_t *mag;
    int threshold;
} frame;

static int imin(int a, int b) { return a < b ? a : b; }
static int imax(int a, int b) { return a > b ? a : b; }
static float fclamp(float v, float lo, float hi) { return v < lo ? lo : v > hi ? hi : v; }

// ---------------------------------------------------------------------------------------------------------------
// Working picture: a small upright grayscale copy, its smoothed version and the brightness slopes.

static void frame_free(frame *f) {
    free(f->gray); free(f->blur); free(f->tmp); free(f->gx); free(f->gy); free(f->mag);
    memset(f, 0, sizeof(*f));
}

static int frame_reserve(frame *f, int w, int h) {
    int n = w * h;
    if (n > f->cap) {
        frame_free(f);
        f->gray = malloc(n); f->blur = malloc(n); f->tmp = malloc(n);
        f->gx = malloc(n * sizeof(int16_t)); f->gy = malloc(n * sizeof(int16_t));
        f->mag = malloc(n * sizeof(uint16_t));
        if (!f->gray || !f->blur || !f->tmp || !f->gx || !f->gy || !f->mag) { frame_free(f); return -1; }
        f->cap = n;
    }
    f->w = w; f->h = h;
    return 0;
}

// Shrinks by whole-pixel blocks so the longest side is at most `target`, and turns the result upright.
static int frame_load(frame *f, const uint8_t *src, int w, int h, int row_stride, int pixel_stride, int rgba,
                      int target, int rotation) {
    int k = (imax(w, h) + target - 1) / target;
    if (k < 1) k = 1;
    int ws = w / k, hs = h / k;
    if (ws < 16 || hs < 16) return -1;
    int turned = rotation == 90 || rotation == 270;
    if (frame_reserve(f, turned ? hs : ws, turned ? ws : hs) != 0) return -1;
    // Large blocks are sampled at every second pixel: the average barely changes and it costs a quarter.
    int step = k >= 4 ? 2 : 1;
    int W = f->w;
    for (int y = 0; y < hs; y++) {
        for (int x = 0; x < ws; x++) {
            unsigned sum = 0, count = 0;
            for (int by = 0; by < k; by += step) {
                const uint8_t *p = src + (size_t)(y * k + by) * row_stride + (size_t)(x * k) * pixel_stride;
                for (int bx = 0; bx < k; bx += step, p += (size_t)step * pixel_stride) {
                    sum += rgba ? (unsigned)(p[0] + 2 * p[1] + p[2]) >> 2 : p[0];
                    count++;
                }
            }
            int X, Y;
            switch (rotation) {
                case 90: X = hs - 1 - y; Y = x; break;
                case 180: X = ws - 1 - x; Y = hs - 1 - y; break;
                case 270: X = y; Y = ws - 1 - x; break;
                default: X = x; Y = y; break;
            }
            f->gray[Y * W + X] = (uint8_t)(sum / count);
        }
    }
    return 0;
}

static void frame_gradients(frame *f) {
    int w = f->w, h = f->h;
    // 5-tap binomial blur, rows then columns: removes sensor noise and thins out print.
    for (int y = 0; y < h; y++) {
        const uint8_t *s = f->gray + y * w;
        uint8_t *d = f->tmp + y * w;
        for (int x = 0; x < w; x++) {
            int a = s[imax(x - 2, 0)], b = s[imax(x - 1, 0)], c = s[x], e = s[imin(x + 1, w - 1)],
                g = s[imin(x + 2, w - 1)];
            d[x] = (uint8_t)((a + 4 * b + 6 * c + 4 * e + g + 8) >> 4);
        }
    }
    for (int y = 0; y < h; y++) {
        const uint8_t *a = f->tmp + imax(y - 2, 0) * w, *b = f->tmp + imax(y - 1, 0) * w, *c = f->tmp + y * w,
                      *e = f->tmp + imin(y + 1, h - 1) * w, *g = f->tmp + imin(y + 2, h - 1) * w;
        uint8_t *d = f->blur + y * w;
        for (int x = 0; x < w; x++) d[x] = (uint8_t)((a[x] + 4 * b[x] + 6 * c[x] + 4 * e[x] + g[x] + 8) >> 4);
    }
    memset(f->gx, 0, (size_t)w * h * sizeof(int16_t));
    memset(f->gy, 0, (size_t)w * h * sizeof(int16_t));
    memset(f->mag, 0, (size_t)w * h * sizeof(uint16_t));
    unsigned hist[2048];
    memset(hist, 0, sizeof(hist));
    for (int y = 1; y < h - 1; y++) {
        const uint8_t *r0 = f->blur + (y - 1) * w, *r1 = f->blur + y * w, *r2 = f->blur + (y + 1) * w;
        for (int x = 1; x < w - 1; x++) {
            int gx = (r0[x + 1] + 2 * r1[x + 1] + r2[x + 1]) - (r0[x - 1] + 2 * r1[x - 1] + r2[x - 1]);
            int gy = (r2[x - 1] + 2 * r2[x] + r2[x + 1]) - (r0[x - 1] + 2 * r0[x] + r0[x + 1]);
            int m = abs(gx) + abs(gy);
            f->gx[y * w + x] = (int16_t)gx;
            f->gy[y * w + x] = (int16_t)gy;
            f->mag[y * w + x] = (uint16_t)m;
            hist[m < 2047 ? m : 2047]++;
        }
    }
    // Edge threshold: the strongest 15% of slopes, within limits that keep faint paper edges and drop flat noise.
    unsigned total = (unsigned)((w - 2) * (h - 2)), acc = 0;
    int t = 2047;
    for (; t > 0; t--) {
        acc += hist[t];
        if (acc * 100 >= total * 15) break;
    }
    f->threshold = imax(24, imin(t, 100));
}

// Slope across a line with normal (nx, ny) at a point between pixels.
static float slope_at(const frame *f, float x, float y, float nx, float ny) {
    if (x < 1 || y < 1 || x >= f->w - 2 || y >= f->h - 2) return 0;
    int x0 = (int)x, y0 = (int)y;
    float fx = x - x0, fy = y - y0;
    int i = y0 * f->w + x0, w = f->w;
    float a = f->gx[i] * nx + f->gy[i] * ny, b = f->gx[i + 1] * nx + f->gy[i + 1] * ny,
          c = f->gx[i + w] * nx + f->gy[i + w] * ny, d = f->gx[i + w + 1] * nx + f->gy[i + w + 1] * ny;
    return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy;
}

// ---------------------------------------------------------------------------------------------------------------
// Quad geometry

static int intersect(line_t a, line_t b, pt *out) {
    float det = a.nx * b.ny - a.ny * b.nx;
    if (fabsf(det) < 1e-4f) return 0;
    out->x = (a.c * b.ny - a.ny * b.c) / det;
    out->y = (a.nx * b.c - a.c * b.nx) / det;
    return 1;
}

static float quad_area(const pt *p) {
    float s = 0;
    for (int i = 0; i < 4; i++) {
        pt a = p[i], b = p[(i + 1) & 3];
        s += a.x * b.y - b.x * a.y;
    }
    return fabsf(s) * 0.5f;
}

// Convex, large enough, corners inside the picture (with `margin` as a fraction of each side allowed outside).
static int quad_valid(const pt *p, int w, int h, float min_area, float margin) {
    int sign = 0;
    for (int i = 0; i < 4; i++) {
        pt a = p[i], b = p[(i + 1) & 3], c = p[(i + 2) & 3];
        if (a.x < -margin * w || a.x > (1 + margin) * w || a.y < -margin * h || a.y > (1 + margin) * h) return 0;
        float cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
        float len = hypotf(b.x - a.x, b.y - a.y);
        if (len < 0.12f * imin(w, h)) return 0;
        int s = cross > 0 ? 1 : -1;
        if (fabsf(cross) < 1e-3f || (sign && s != sign)) return 0;
        sign = s;
    }
    return quad_area(p) >= min_area * w * h;
}

// Reorders to top-left, top-right, bottom-right, bottom-left.
static void quad_order(pt *p) {
    float cx = 0, cy = 0, ang[4];
    for (int i = 0; i < 4; i++) { cx += p[i].x * 0.25f; cy += p[i].y * 0.25f; }
    for (int i = 0; i < 4; i++) ang[i] = atan2f(p[i].y - cy, p[i].x - cx);
    for (int i = 1; i < 4; i++) {
        for (int j = i; j > 0 && ang[j] < ang[j - 1]; j--) {
            float t = ang[j]; ang[j] = ang[j - 1]; ang[j - 1] = t;
            pt q = p[j]; p[j] = p[j - 1]; p[j - 1] = q;
        }
    }
    int first = 0;
    for (int i = 1; i < 4; i++) if (p[i].x + p[i].y < p[first].x + p[first].y) first = i;
    pt q[4];
    for (int i = 0; i < 4; i++) q[i] = p[(first + i) & 3];
    memcpy(p, q, sizeof(q));
}

static float quad_distance(const pt *a, const pt *b) {
    float worst = 0;
    for (int i = 0; i < 4; i++) worst = fmaxf(worst, hypotf(a[i].x - b[i].x, a[i].y - b[i].y));
    return worst;
}

// How well a quad's outline lies on edges of the picture. `mean` and `least` are the share of each side that
// has an edge under it (average and weakest side). The score also prefers large quads and outlines that are
// brighter on the same side all the way round, as paper on a table is.
static float quad_score(const frame *f, const pt *p, float *mean, float *least) {
    float cx = 0, cy = 0, sum = 0, low = 1;
    int positive = 0, negative = 0;
    float need = 0.5f * f->threshold;
    for (int i = 0; i < 4; i++) { cx += p[i].x * 0.25f; cy += p[i].y * 0.25f; }
    for (int s = 0; s < 4; s++) {
        pt a = p[s], b = p[(s + 1) & 3];
        float dx = b.x - a.x, dy = b.y - a.y, len = hypotf(dx, dy);
        if (len < 1) return 0;
        float nx = -dy / len, ny = dx / len;
        if (nx * (cx - a.x) + ny * (cy - a.y) < 0) { nx = -nx; ny = -ny; }
        int m = imax(8, imin(48, (int)(len / 3))), hits = 0;
        float polarity = 0;
        for (int k = 0; k < m; k++) {
            float t = (k + 0.5f) / m, px = a.x + dx * t, py = a.y + dy * t, best = 0;
            for (int o = -1; o <= 1; o++) {
                float v = slope_at(f, px + o * nx, py + o * ny, nx, ny);
                if (fabsf(v) > fabsf(best)) best = v;
            }
            if (fabsf(best) >= need) { hits++; polarity += best; }
        }
        float support = (float)hits / m;
        sum += support;
        low = fminf(low, support);
        if (polarity > 0) positive++; else if (polarity < 0) negative++;
    }
    *mean = sum / 4;
    *least = low;
    float area = quad_area(p) / ((float)f->w * f->h);
    int same_side = positive == 0 || negative == 0;
    return *mean * (0.4f + 0.6f * low) * powf(fminf(area, 1), 0.35f) * (same_side ? 1.0f : 0.6f);
}

// Moves each side of a quad onto the strongest edge within `radius` pixels of it, then re-cuts the corners where
// the fitted sides meet. This is both the tracker (start from last frame's quad) and the fine placement.
static int quad_refine(const frame *f, const pt *in, float radius, pt *out, float *mean, float *least) {
    line_t lines[4];
    float sum = 0, low = 1, need = 0.5f * f->threshold;
    int r = (int)ceilf(radius);
    for (int s = 0; s < 4; s++) {
        pt a = in[s], b = in[(s + 1) & 3];
        float dx = b.x - a.x, dy = b.y - a.y, len = hypotf(dx, dy);
        if (len < 4) return 0;
        float nx = -dy / len, ny = dx / len;
        enum { M = 28 };
        float xs[M], ys[M];
        int n = 0;
        for (int k = 0; k < M; k++) {
            float t = 0.08f + 0.84f * (k + 0.5f) / M, px = a.x + dx * t, py = a.y + dy * t;
            float best = 0, best_weighted = 0;
            int best_o = 0;
            for (int o = -r; o <= r; o++) {
                float v = fabsf(slope_at(f, px + o * nx, py + o * ny, nx, ny));
                // Nearer edges win ties, so the outline does not jump to print or a table edge next to the page.
                float weighted = v * (1 - 0.35f * abs(o) / (float)(r + 1));
                if (weighted > best_weighted) { best_weighted = weighted; best = v; best_o = o; }
            }
            if (best < need) continue;
            float before = fabsf(slope_at(f, px + (best_o - 1) * nx, py + (best_o - 1) * ny, nx, ny));
            float after = fabsf(slope_at(f, px + (best_o + 1) * nx, py + (best_o + 1) * ny, nx, ny));
            float denom = before - 2 * best + after, o = (float)best_o;
            if (denom < -1e-3f) o += fclamp(0.5f * (before - after) / denom, -0.5f, 0.5f);
            xs[n] = px + o * nx;
            ys[n] = py + o * ny;
            n++;
        }
        float support = (float)n / M;
        sum += support;
        low = fminf(low, support);
        line_t fitted = { nx, ny, nx * a.x + ny * a.y };
        // Straight line through the edge points (total least squares), once more without the stray ones.
        for (int pass = 0; pass < 2 && n >= M * 35 / 100; pass++) {
            float mx = 0, my = 0, sxx = 0, sxy = 0, syy = 0;
            for (int i = 0; i < n; i++) { mx += xs[i]; my += ys[i]; }
            mx /= n; my /= n;
            for (int i = 0; i < n; i++) {
                float ux = xs[i] - mx, uy = ys[i] - my;
                sxx += ux * ux; sxy += ux * uy; syy += uy * uy;
            }
            float angle = 0.5f * atan2f(2 * sxy, sxx - syy);
            fitted.nx = -sinf(angle); fitted.ny = cosf(angle);
            fitted.c = fitted.nx * mx + fitted.ny * my;
            if (pass == 1) break;
            int kept = 0;
            for (int i = 0; i < n; i++) {
                if (fabsf(fitted.nx * xs[i] + fitted.ny * ys[i] - fitted.c) <= 1.5f) {
                    xs[kept] = xs[i]; ys[kept] = ys[i]; kept++;
                }
            }
            if (kept == n) break;
            n = kept;
        }
        lines[s] = fitted;
    }
    for (int s = 0; s < 4; s++) {
        if (!intersect(lines[(s + 3) & 3], lines[s], &out[s])) return 0;
    }
    *mean = sum / 4;
    *least = low;
    return quad_valid(out, f->w, f->h, 0.08f, 0.1f);
}

// ---------------------------------------------------------------------------------------------------------------
// Full search: straight lines by a Hough transform that uses each edge pixel's direction, then the best
// four-sided figure those lines form.

static int detect_full(const frame *f, pt *out, float *out_score, float *mean, float *least) {
    static float cos_t[THETAS], sin_t[THETAS];
    static int tables;
    if (!tables) {
        for (int t = 0; t < THETAS; t++) { cos_t[t] = cosf(t * PI_F / THETAS); sin_t[t] = sinf(t * PI_F / THETAS); }
        tables = 1;
    }
    int w = f->w, h = f->h;
    float cx = w * 0.5f, cy = h * 0.5f;
    int half = (int)(hypotf((float)w, (float)h) * 0.5f) + 2, nrho = 2 * half + 1;
    uint32_t *acc = calloc((size_t)THETAS * nrho, sizeof(uint32_t));
    if (!acc) return 0;
    int T = f->threshold;
    for (int y = 2; y < h - 2; y++) {
        for (int x = 2; x < w - 2; x++) {
            int i = y * w + x, m = f->mag[i];
            if (m < T) continue;
            int gx = f->gx[i], gy = f->gy[i], ax = abs(gx), ay = abs(gy);
            // Keep only the ridge of each edge (the pixel that is steepest along its own slope).
            int step = ax > 2 * ay ? 1 : ay > 2 * ax ? w : ((gx > 0) == (gy > 0)) ? w + 1 : w - 1;
            if (m < f->mag[i - step] || m <= f->mag[i + step]) continue;
            float deg = atan2f((float)gy, (float)gx) * (THETAS / PI_F);
            int ti = (int)lroundf(deg);
            uint32_t weight = (uint32_t)(imin(m, 320) >> 3);
            float fx = x - cx, fy = y - cy;
            for (int d = -3; d <= 3; d++) {
                int t = ((ti + d) % THETAS + THETAS) % THETAS;
                int r = (int)lroundf(fx * cos_t[t] + fy * sin_t[t]) + half;
                if (r >= 0 && r < nrho) acc[t * nrho + r] += weight;
            }
        }
    }
    line_t lines[MAX_LINES];
    int theta[MAX_LINES], n = 0;
    uint32_t strongest = 0, floor_votes = (uint32_t)(0.2f * imin(w, h)) * 3;
    while (n < MAX_LINES) {
        uint32_t best = 0;
        int bi = 0;
        for (int i = 0; i < THETAS * nrho; i++) if (acc[i] > best) { best = acc[i]; bi = i; }
        if (n == 0) strongest = best;
        if (best < floor_votes || best * 5 < strongest) break;
        int t = bi / nrho, r = bi % nrho;
        lines[n].nx = cos_t[t]; lines[n].ny = sin_t[t];
        lines[n].c = (float)(r - half) + cos_t[t] * cx + sin_t[t] * cy;
        theta[n++] = t;
        for (int dt = -8; dt <= 8; dt++) {
            int tt = t + dt, rr = r;
            // Past 0 or 180 degrees the same line continues with its distance mirrored.
            if (tt < 0) { tt += THETAS; rr = 2 * half - r; } else if (tt >= THETAS) { tt -= THETAS; rr = 2 * half - r; }
            for (int dr = -10; dr <= 10; dr++) {
                int q = rr + dr;
                if (q >= 0 && q < nrho) acc[tt * nrho + q] = 0;
            }
        }
    }
    free(acc);

    float best_score = 0;
    int found = 0;
#define CROSSING(a, b) (abs(theta[a] - theta[b]) >= 30 && abs(theta[a] - theta[b]) <= THETAS - 30)
    for (int i = 0; i < n; i++) {
        for (int j = i + 1; j < n; j++) {
            for (int k = i + 1; k < n; k++) {
                if (k == j || !CROSSING(i, k) || !CROSSING(j, k)) continue;
                for (int l = k + 1; l < n; l++) {
                    if (l == j || !CROSSING(i, l) || !CROSSING(j, l)) continue;
                    pt p[4];
                    if (!intersect(lines[i], lines[k], &p[0]) || !intersect(lines[k], lines[j], &p[1]) ||
                        !intersect(lines[j], lines[l], &p[2]) || !intersect(lines[l], lines[i], &p[3])) continue;
                    if (!quad_valid(p, w, h, 0.1f, 0.06f)) continue;
                    float m, lo, score = quad_score(f, p, &m, &lo);
                    if (m < 0.55f || lo < 0.3f || score <= best_score) continue;
                    best_score = score; *mean = m; *least = lo; found = 1;
                    memcpy(out, p, sizeof(p));
                }
            }
        }
    }
#undef CROSSING
    if (!found) return 0;
    quad_order(out);
    pt refined[4];
    float m, lo;
    if (quad_refine(f, out, 3, refined, &m, &lo) && m >= *mean * 0.8f) {
        memcpy(out, refined, sizeof(refined));
        *mean = m; *least = lo;
    }
    *out_score = best_score;
    return 1;
}

// ---------------------------------------------------------------------------------------------------------------
// Live tracker

#define MAX_CELLS ((LIVE_SIDE / CELL) * (LIVE_SIDE / CELL))

struct se_tracker {
    frame f;
    int w, h;
    // Frame signatures (average brightness per cell): this frame, the last one, the last one that was searched,
    // and the one a picture was taken at.
    uint8_t cells[MAX_CELLS], prev_cells[MAX_CELLS], key_cells[MAX_CELLS], cap_cells[MAX_CELLS];
    float cols[LIVE_SIDE], rows[LIVE_SIDE], prev_cols[LIVE_SIDE], prev_rows[LIVE_SIDE];
    int has_prev, has_key, has_cap, scene_changed;
    int has_track, lost, held, since_full;
    pt raw[4];
    float confidence;
    // One Euro filter state per coordinate.
    int filtered;
    float value[8], speed[8];
    double last_time;
    int has_anchor;
    pt anchor[4];
    double stable_since;
};

se_tracker *se_tracker_create(void) { return calloc(1, sizeof(se_tracker)); }

void se_tracker_destroy(se_tracker *t) {
    if (!t) return;
    frame_free(&t->f);
    free(t);
}

void se_tracker_reset(se_tracker *t) {
    if (!t) return;
    frame keep = t->f;
    memset(t, 0, sizeof(*t));
    t->f = keep;
}

void se_tracker_mark_captured(se_tracker *t) {
    if (!t) return;
    memcpy(t->cap_cells, t->cells, sizeof(t->cells));
    t->has_cap = 1;
    t->scene_changed = 0;
}

// Share of cells that differ by more than `tolerance` levels, after taking out an overall brightness change
// (the camera adjusting its exposure is not movement).
static float cells_changed(const uint8_t *a, const uint8_t *b, int n, int tolerance) {
    int sa = 0, sb = 0, changed = 0;
    for (int i = 0; i < n; i++) { sa += a[i]; sb += b[i]; }
    int offset = (sa - sb) / n;
    for (int i = 0; i < n; i++) if (abs(a[i] - b[i] - offset) > tolerance) changed++;
    return (float)changed / n;
}

// How far the picture moved along one axis, from its brightness profile now and one frame ago.
static int profile_shift(const float *prev, const float *cur, int n, int range) {
    float ma = 0, mb = 0, best = 0, still = 0;
    int best_s = 0;
    for (int i = 0; i < n; i++) { ma += prev[i]; mb += cur[i]; }
    ma /= n; mb /= n;
    for (int s = -range; s <= range; s++) {
        float sad = 0;
        int count = 0;
        for (int i = imax(0, -s); i < imin(n, n - s); i++) { sad += fabsf((cur[i + s] - mb) - (prev[i] - ma)); count++; }
        sad /= count;
        if (s == 0) still = sad;
        if (s == -range || sad < best) { best = sad; best_s = s; }
    }
    return best < 0.8f * still ? best_s : 0;
}

static void tracker_signature(se_tracker *t) {
    const frame *f = &t->f;
    int cw = f->w / CELL, ch = f->h / CELL;
    for (int cy = 0; cy < ch; cy++) {
        for (int cx = 0; cx < cw; cx++) {
            unsigned sum = 0;
            for (int y = 0; y < CELL; y++) {
                const uint8_t *p = f->gray + (cy * CELL + y) * f->w + cx * CELL;
                for (int x = 0; x < CELL; x++) sum += p[x];
            }
            t->cells[cy * cw + cx] = (uint8_t)(sum / (CELL * CELL));
        }
    }
    memset(t->cols, 0, sizeof(t->cols));
    for (int y = 0; y < f->h; y++) {
        const uint8_t *p = f->gray + y * f->w;
        unsigned sum = 0;
        for (int x = 0; x < f->w; x++) { sum += p[x]; t->cols[x] += p[x]; }
        t->rows[y] = (float)sum / f->w;
    }
    for (int x = 0; x < f->w; x++) t->cols[x] /= f->h;
}

static float euro_alpha(float cutoff, float dt) { return 1 / (1 + 1 / (2 * PI_F * cutoff * dt)); }

int32_t se_tracker_process(se_tracker *t, const uint8_t *pixels, int32_t width, int32_t height, int32_t row_stride,
                           int32_t pixel_stride, int32_t rotation, double now, float *out) {
    if (!t || !pixels || !out || width < 32 || height < 32 || pixel_stride < 1 || row_stride < width * pixel_stride) {
        return -1;
    }
    if (frame_load(&t->f, pixels, width, height, row_stride, pixel_stride, 0, LIVE_SIDE, rotation) != 0) return -1;
    frame *f = &t->f;
    if (f->w != t->w || f->h != t->h) {
        se_tracker_reset(t);
        t->w = f->w; t->h = f->h;
    }
    int cells = (f->w / CELL) * (f->h / CELL);
    float diag = hypotf((float)f->w, (float)f->h);
    tracker_signature(t);

    float motion = 1;
    int dx = 0, dy = 0;
    if (t->has_prev) {
        motion = cells_changed(t->cells, t->prev_cells, cells, 5);
        dx = profile_shift(t->prev_cols, t->cols, f->w, 12);
        dy = profile_shift(t->prev_rows, t->rows, f->h, 12);
    }
    if (!t->has_cap || cells_changed(t->cells, t->cap_cells, cells, 12) > 0.18f) t->scene_changed = 1;

    int mode = SE_MODE_NONE;
    if (t->has_track && !t->lost && t->has_key && t->held < 20 &&
        cells_changed(t->cells, t->key_cells, cells, 5) < 0.015f) {
        // Nothing moved since the frame the quad was measured in: it is still right, so skip the search.
        // After 20 such frames it is measured again anyway, so slow drift cannot build up.
        mode = SE_MODE_HELD;
        t->held++;
    } else {
        frame_gradients(f);
        pt quad[4], start[4];
        float mean = 0, least = 0, score = 0;
        int ok = 0;
        if (t->has_track) {
            for (int i = 0; i < 4; i++) { start[i].x = t->raw[i].x + dx; start[i].y = t->raw[i].y + dy; }
            ok = quad_refine(f, start, 6, quad, &mean, &least) && mean >= 0.5f && least >= 0.25f;
            if (!ok && (dx || dy)) ok = quad_refine(f, t->raw, 6, quad, &mean, &least) && mean >= 0.5f && least >= 0.25f;
            if (ok) {
                mode = SE_MODE_TRACKED;
                if (++t->since_full >= 30) {
                    // Now and then look at the whole frame again, in case the outline settled on something
                    // inside the page (a table, a photo) and the real page is larger.
                    t->since_full = 0;
                    pt other[4];
                    float m2, l2, s2, m1, l1;
                    if (detect_full(f, other, &s2, &m2, &l2) && s2 > 1.2f * quad_score(f, quad, &m1, &l1) &&
                        quad_distance(other, quad) > 0.05f * diag) {
                        memcpy(quad, other, sizeof(other));
                        mean = m2; least = l2;
                        mode = SE_MODE_DETECTED;
                        t->filtered = 0; t->has_anchor = 0;
                    }
                }
            }
        }
        if (!ok && detect_full(f, quad, &score, &mean, &least)) {
            ok = 1;
            mode = SE_MODE_DETECTED;
            t->since_full = 0;
            if (!t->has_track || quad_distance(quad, t->raw) > 0.06f * diag) { t->filtered = 0; t->has_anchor = 0; }
        }
        if (ok) {
            memcpy(t->raw, quad, sizeof(quad));
            t->confidence = mean;
            t->has_track = 1; t->lost = 0; t->held = 0;
            memcpy(t->key_cells, t->cells, sizeof(t->cells));
            t->has_key = 1;
        } else if (t->has_track && ++t->lost <= 4) {
            // A few bad frames (a hand passing, a blur) do not drop the page: carry it along with the picture.
            for (int i = 0; i < 4; i++) { t->raw[i].x += dx; t->raw[i].y += dy; }
            mode = SE_MODE_HELD;
        } else {
            t->has_track = 0; t->lost = 0; t->filtered = 0; t->has_anchor = 0;
        }
    }

    memset(out, 0, SE_OUT_COUNT * sizeof(float));
    out[SE_OUT_MODE] = (float)mode;
    out[SE_OUT_MOTION] = motion;
    if (t->has_track) {
        // One Euro filter: heavy smoothing while the page is still (no jitter), light while it moves (no lag).
        float dt = t->filtered ? fclamp((float)(now - t->last_time), 1 / 120.0f, 0.5f) : 0;
        for (int i = 0; i < 8; i++) {
            float x = (i & 1) ? t->raw[i >> 1].y : t->raw[i >> 1].x;
            if (!t->filtered) { t->value[i] = x; t->speed[i] = 0; continue; }
            float rate = (x - t->value[i]) / dt;
            t->speed[i] += euro_alpha(1.0f, dt) * (rate - t->speed[i]);
            t->value[i] += euro_alpha(1.2f + 0.04f * fabsf(t->speed[i]), dt) * (x - t->value[i]);
        }
        t->filtered = 1;
        t->last_time = now;
        pt smooth[4];
        for (int i = 0; i < 4; i++) { smooth[i].x = t->value[2 * i]; smooth[i].y = t->value[2 * i + 1]; }
        // Still means: the outline stayed within about 1% of the picture of where it was when it came to rest.
        if (!t->has_anchor || t->lost || motion > 0.08f || quad_distance(smooth, t->anchor) > 0.012f * diag) {
            memcpy(t->anchor, smooth, sizeof(smooth));
            t->has_anchor = 1;
            t->stable_since = now;
        }
        for (int i = 0; i < 4; i++) {
            out[SE_OUT_QUAD + 2 * i] = fclamp(smooth[i].x / f->w, 0, 1);
            out[SE_OUT_QUAD + 2 * i + 1] = fclamp(smooth[i].y / f->h, 0, 1);
        }
        out[SE_OUT_FOUND] = 1;
        out[SE_OUT_CONFIDENCE] = t->confidence;
        out[SE_OUT_STABLE_SECONDS] = (float)(now - t->stable_since);
    }
    out[SE_OUT_SCENE_CHANGED] = (float)t->scene_changed;

    memcpy(t->prev_cells, t->cells, sizeof(t->cells));
    memcpy(t->prev_cols, t->cols, sizeof(t->cols));
    memcpy(t->prev_rows, t->rows, sizeof(t->rows));
    t->has_prev = 1;
    return 0;
}

// ---------------------------------------------------------------------------------------------------------------
// Still pictures

int32_t se_detect_rgba(const uint8_t *rgba, int32_t width, int32_t height, int32_t row_stride, const float *hint,
                       float *quad, float *confidence) {
    if (!rgba || !quad || width < 32 || height < 32 || row_stride < width * 4) return 0;
    frame coarse = {0}, fine = {0};
    pt best[4];
    float mean = 0, least = 0, score = 0;
    int found = 0;
    if (frame_load(&coarse, rgba, width, height, row_stride, 4, 1, LIVE_SIDE, 0) == 0) {
        frame_gradients(&coarse);
        found = detect_full(&coarse, best, &score, &mean, &least);
        if (hint) {
            // The live outline, pulled onto this picture's edges. It wins unless the fresh search is clearly better.
            pt start[4], near[4];
            float m, lo;
            for (int i = 0; i < 4; i++) { start[i].x = hint[2 * i] * coarse.w; start[i].y = hint[2 * i + 1] * coarse.h; }
            if (quad_refine(&coarse, start, 8, near, &m, &lo) && m >= 0.5f && lo >= 0.25f) {
                float m2, l2, s = quad_score(&coarse, near, &m2, &l2) * 1.1f;
                if (!found || s >= score) {
                    memcpy(best, near, sizeof(near));
                    mean = m; least = lo; found = 1;
                }
            }
        }
    }
    if (found) {
        // Place the corners on a larger copy: each working pixel of the coarse search is several pixels of the photo.
        float fx = 1.0f / coarse.w, fy = 1.0f / coarse.h;
        if (frame_load(&fine, rgba, width, height, row_stride, 4, 1, FINE_SIDE, 0) == 0 && fine.w > coarse.w) {
            frame_gradients(&fine);
            pt start[4], placed[4];
            float m, lo;
            for (int i = 0; i < 4; i++) { start[i].x = best[i].x * fx * fine.w; start[i].y = best[i].y * fy * fine.h; }
            if (quad_refine(&fine, start, 5, placed, &m, &lo) && m >= 0.4f) {
                memcpy(best, placed, sizeof(placed));
                fx = 1.0f / fine.w; fy = 1.0f / fine.h;
            }
        }
        for (int i = 0; i < 4; i++) {
            quad[2 * i] = fclamp(best[i].x * fx, 0, 1);
            quad[2 * i + 1] = fclamp(best[i].y * fy, 0, 1);
        }
        if (confidence) *confidence = mean;
    }
    frame_free(&coarse);
    frame_free(&fine);
    return found;
}

void se_rectified_size(const float *quad, int32_t width, int32_t height, int32_t max_side, int32_t *out_width,
                       int32_t *out_height) {
    float x[4], y[4];
    for (int i = 0; i < 4; i++) { x[i] = quad[2 * i] * width; y[i] = quad[2 * i + 1] * height; }
    float w = fmaxf(hypotf(x[1] - x[0], y[1] - y[0]), hypotf(x[2] - x[3], y[2] - y[3]));
    float h = fmaxf(hypotf(x[3] - x[0], y[3] - y[0]), hypotf(x[2] - x[1], y[2] - y[1]));
    float longest = fmaxf(w, h);
    if (max_side > 0 && longest > max_side) { w *= max_side / longest; h *= max_side / longest; }
    *out_width = imax(16, (int)lroundf(w));
    *out_height = imax(16, (int)lroundf(h));
}

int32_t se_warp_rgba(const uint8_t *src, int32_t width, int32_t height, int32_t row_stride, const float *quad,
                     uint8_t *dst, int32_t ow, int32_t oh) {
    if (!src || !dst || !quad || width < 2 || height < 2 || ow < 1 || oh < 1) return -1;
    double x0 = quad[0] * width, y0 = quad[1] * height, x1 = quad[2] * width, y1 = quad[3] * height,
           x2 = quad[4] * width, y2 = quad[5] * height, x3 = quad[6] * width, y3 = quad[7] * height;
    // Projective map of the unit square onto the quad (Heckbert, 1989).
    double dx1 = x1 - x2, dx2 = x3 - x2, sx = x0 - x1 + x2 - x3, dy1 = y1 - y2, dy2 = y3 - y2, sy = y0 - y1 + y2 - y3;
    double den = dx1 * dy2 - dx2 * dy1;
    if (fabs(den) < 1e-9) return -1;
    double g = (sx * dy2 - dx2 * sy) / den, hh = (dx1 * sy - sx * dy1) / den;
    double a = x1 - x0 + g * x1, b = x3 - x0 + hh * x3, c = x0, d = y1 - y0 + g * y1, e = y3 - y0 + hh * y3, f = y0;
    for (int Y = 0; Y < oh; Y++) {
        double v = (Y + 0.5) / oh;
        uint8_t *out = dst + (size_t)Y * ow * 4;
        for (int X = 0; X < ow; X++, out += 4) {
            double u = (X + 0.5) / ow, wgt = g * u + hh * v + 1;
            float px = (float)((a * u + b * v + c) / wgt - 0.5), py = (float)((d * u + e * v + f) / wgt - 0.5);
            px = fclamp(px, 0, (float)(width - 1));
            py = fclamp(py, 0, (float)(height - 1));
            int ix = imin((int)px, width - 2), iy = imin((int)py, height - 2);
            int fx = (int)((px - ix) * 256), fy = (int)((py - iy) * 256);
            const uint8_t *p = src + (size_t)iy * row_stride + (size_t)ix * 4, *q = p + row_stride;
            for (int ch = 0; ch < 3; ch++) {
                int top = p[ch] * (256 - fx) + p[ch + 4] * fx, bottom = q[ch] * (256 - fx) + q[ch + 4] * fx;
                out[ch] = (uint8_t)((top * (256 - fy) + bottom * fy + 32768) >> 16);
            }
            out[3] = 255;
        }
    }
    return 0;
}

int32_t se_enhance_rgba(uint8_t *rgba, int32_t w, int32_t h, int32_t filter) {
    if (!rgba || w < 1 || h < 1) return -1;
    if (filter == SE_FILTER_NONE) return 0;
    // Paper color per tile: the bright end of each tile's histogram. Dividing by it removes shadows and color cast.
    int ts = imax(16, imax(w, h) / 32), tx = (w + ts - 1) / ts, ty = (h + ts - 1) / ts;
    float *paper = malloc((size_t)tx * ty * 3 * sizeof(float)), *work = malloc((size_t)tx * ty * 3 * sizeof(float));
    float *row = malloc((size_t)tx * 3 * sizeof(float));
    uint8_t *gray = filter == SE_FILTER_BW ? malloc((size_t)w * h) : NULL;
    uint32_t *integral = filter == SE_FILTER_BW ? malloc((size_t)(w + 1) * (h + 1) * sizeof(uint32_t)) : NULL;
    if (!paper || !work || !row || (filter == SE_FILTER_BW && (!gray || !integral))) {
        free(paper); free(work); free(row); free(gray); free(integral);
        return -1;
    }
    for (int j = 0; j < ty; j++) {
        for (int i = 0; i < tx; i++) {
            unsigned hist[3][256], n = 0;
            memset(hist, 0, sizeof(hist));
            for (int y = j * ts; y < imin(h, (j + 1) * ts); y += 2) {
                const uint8_t *p = rgba + ((size_t)y * w + i * ts) * 4;
                for (int x = i * ts; x < imin(w, (i + 1) * ts); x += 2, p += 8) {
                    hist[0][p[0]]++; hist[1][p[1]]++; hist[2][p[2]]++; n++;
                }
            }
            for (int ch = 0; ch < 3; ch++) {
                unsigned acc = 0;
                int v = 255;
                for (; v > 48; v--) {
                    acc += hist[ch][v];
                    if (acc * 100 >= n * 15) break;
                }
                paper[(j * tx + i) * 3 + ch] = (float)v;
            }
        }
    }
    // Brightest neighbor, then an average: a tile filled by a photo or a logo takes the paper color around it.
    for (int pass = 0; pass < 2; pass++) {
        float *from = pass ? work : paper, *to = pass ? paper : work;
        for (int j = 0; j < ty; j++) {
            for (int i = 0; i < tx; i++) {
                for (int ch = 0; ch < 3; ch++) {
                    float best = 0, sum = 0;
                    int count = 0;
                    for (int jj = imax(0, j - 1); jj <= imin(ty - 1, j + 1); jj++) {
                        for (int ii = imax(0, i - 1); ii <= imin(tx - 1, i + 1); ii++) {
                            float v = from[(jj * tx + ii) * 3 + ch];
                            best = fmaxf(best, v); sum += v; count++;
                        }
                    }
                    to[(j * tx + i) * 3 + ch] = pass ? sum / count : best;
                }
            }
        }
    }
    // Tone curve: a little below paper white becomes white, near-black becomes black.
    uint8_t curve[256];
    for (int v = 0; v < 256; v++) curve[v] = (uint8_t)lroundf(255 * powf(fclamp((v - 12) / 220.0f, 0, 1), 1.1f));
    for (int y = 0; y < h; y++) {
        float fy = fclamp((y + 0.5f) / ts - 0.5f, 0, (float)(ty - 1));
        int j0 = imin((int)fy, ty - 1), j1 = imin(j0 + 1, ty - 1);
        float wy = fy - j0;
        for (int i = 0; i < tx * 3; i++) row[i] = paper[j0 * tx * 3 + i] * (1 - wy) + paper[j1 * tx * 3 + i] * wy;
        uint8_t *p = rgba + (size_t)y * w * 4;
        for (int x = 0; x < w; x++, p += 4) {
            float fx = fclamp((x + 0.5f) / ts - 0.5f, 0, (float)(tx - 1));
            int i0 = imin((int)fx, tx - 1), i1 = imin(i0 + 1, tx - 1);
            float wx = fx - i0;
            for (int ch = 0; ch < 3; ch++) {
                float white = row[i0 * 3 + ch] * (1 - wx) + row[i1 * 3 + ch] * wx;
                int v = (int)(p[ch] * 255.0f / white);
                p[ch] = curve[v > 255 ? 255 : v];
            }
            if (filter != SE_FILTER_DOCUMENT) {
                uint8_t g = (uint8_t)((p[0] * 77 + p[1] * 150 + p[2] * 29) >> 8);
                p[0] = p[1] = p[2] = g;
                if (gray) gray[(size_t)y * w + x] = g;
            }
        }
    }
    if (filter == SE_FILTER_BW) {
        // Bradley's threshold: black where a pixel is clearly darker than the average around it.
        int iw = w + 1, half = imax(8, imax(w, h) / 32);
        memset(integral, 0, (size_t)iw * sizeof(uint32_t));
        for (int y = 0; y < h; y++) {
            uint32_t run = 0;
            integral[(size_t)(y + 1) * iw] = 0;
            for (int x = 0; x < w; x++) {
                run += gray[(size_t)y * w + x];
                integral[(size_t)(y + 1) * iw + x + 1] = integral[(size_t)y * iw + x + 1] + run;
            }
        }
        for (int y = 0; y < h; y++) {
            int ya = imax(0, y - half), yb = imin(h, y + half + 1);
            uint8_t *p = rgba + (size_t)y * w * 4;
            for (int x = 0; x < w; x++, p += 4) {
                int xa = imax(0, x - half), xb = imin(w, x + half + 1);
                uint32_t sum = integral[(size_t)yb * iw + xb] - integral[(size_t)ya * iw + xb] -
                               integral[(size_t)yb * iw + xa] + integral[(size_t)ya * iw + xa];
                uint32_t count = (uint32_t)((xb - xa) * (yb - ya));
                uint8_t v = (uint64_t)gray[(size_t)y * w + x] * count * 100 < (uint64_t)sum * 85 ? 0 : 255;
                p[0] = p[1] = p[2] = v;
            }
        }
    }
    free(paper); free(work); free(row); free(gray); free(integral);
    return 0;
}

void se_rotate_rgba(const uint8_t *src, int32_t w, int32_t h, uint8_t *dst, int32_t quarter_turns) {
    int turns = ((quarter_turns % 4) + 4) % 4, ow = (turns & 1) ? h : w;
    const uint32_t *s = (const uint32_t *)src;
    uint32_t *d = (uint32_t *)dst;
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            int X, Y;
            switch (turns) {
                case 1: X = h - 1 - y; Y = x; break;
                case 2: X = w - 1 - x; Y = h - 1 - y; break;
                case 3: X = y; Y = w - 1 - x; break;
                default: X = x; Y = y; break;
            }
            d[(size_t)Y * ow + X] = s[(size_t)y * w + x];
        }
    }
}

int32_t se_write_jpeg(const char *path, const uint8_t *rgba, int32_t width, int32_t height, int32_t quality) {
    if (!path || !rgba || width < 1 || height < 1) return -1;
    return stbi_write_jpg(path, width, height, 4, rgba, quality) ? 0 : -1;
}
