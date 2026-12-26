// Draws a decoded picture into the picture that is encoded: scaled to square dots, turned upright, with its colours in
// the usual range. The size of what is encoded never changes. A picture of another shape gets black bars.
#include "internal.h"

#include <libavutil/display.h>
#include <libavutil/pixdesc.h>
#include <libswscale/swscale.h>

/// Any phone encodes and plays this, in either direction.
#define MOST_LONG 1920
#define MOST_SHORT 1080
/// Encoders refuse less.
#define LEAST 64

/// How often a picture is turned by a quarter, clockwise, after it was mirrored from left to right.
struct turn { int quarters; bool is_mirrored; };

static struct turn turn_of(const AVFrame *frame) {
    const AVFrameSideData *data = av_frame_get_side_data(frame, AV_FRAME_DATA_DISPLAYMATRIX);
    if (!data || data->size < 9 * sizeof(int32_t)) return (struct turn){0};
    int32_t matrix[9];
    memcpy(matrix, data->data, sizeof matrix);
    // 16.16 numbers: x' = a x + c y, y' = b x + d y, with y downwards
    double a = matrix[0], b = matrix[1], c = matrix[3], d = matrix[4];
    bool is_mirrored = a * d - b * c < 0;
    if (is_mirrored) { a = -a; b = -b; }
    if (fabs(a) + fabs(b) < 1) return (struct turn){0};
    int quarters = fabs(a) >= fabs(b) ? (a > 0 ? 0 : 2) : (b > 0 ? 1 : 3);
    return (struct turn){quarters, is_mirrored};
}

/// The size of a picture with square dots, before it is turned.
static void true_size(packager_session *s, AVFrame *frame, double *width, double *height) {
    AVRational dot = av_guess_sample_aspect_ratio(s->reader, s->reader->streams[s->picture.index], frame);
    double shape = dot.num > 0 && dot.den > 0 ? av_q2d(dot) : 1;
    if (shape < 0.2 || shape > 5) shape = 1;        // nonsense in the header
    *width = frame->width * shape;
    *height = frame->height;
}

static int even(double size, int most) { return av_clip(2 * (int)lrint(size / 2), 2, most); }

void shape_choose(packager_session *s, AVFrame *frame, int *width, int *height) {
    double w, h;
    true_size(s, frame, &w, &h);
    if (turn_of(frame).quarters % 2) FFSWAP(double, w, h);
    double most_w = w >= h ? MOST_LONG : MOST_SHORT, most_h = w >= h ? MOST_SHORT : MOST_LONG;
    double scale = fmin(1, fmin(most_w / w, most_h / h));
    scale = fmax(scale, LEAST / fmin(w, h));
    *width = even(w * scale, MOST_LONG);
    *height = even(h * scale, MOST_LONG);
    *width = FFMAX(*width, LEAST);
    *height = FFMAX(*height, LEAST);
}

// ---- Colours --------------------------------------------------------------------------------------------

struct colours colours_of(const AVFrame *frame) {
    // Most old films do not say. Then their size tells, as everywhere.
    bool is_large = frame->height >= 720 || frame->width >= 1280, is_european = frame->height == 576 || frame->height == 288;
    struct colours colours = {
        .matrix = is_large ? AVCOL_SPC_BT709 : AVCOL_SPC_SMPTE170M,
        .primaries = is_large ? AVCOL_PRI_BT709 : is_european ? AVCOL_PRI_BT470BG : AVCOL_PRI_SMPTE170M,
        .transfer = AVCOL_TRC_BT709,
    };
    const AVPixFmtDescriptor *format = av_pix_fmt_desc_get(frame->format);
    if (format && format->flags & AV_PIX_FMT_FLAG_RGB) {
        colours.primaries = AVCOL_PRI_BT709;
        return colours;
    }
    switch (frame->colorspace) {
        case AVCOL_SPC_BT470BG: case AVCOL_SPC_SMPTE170M: colours.matrix = AVCOL_SPC_SMPTE170M; break;
        case AVCOL_SPC_BT709: case AVCOL_SPC_BT2020_NCL: case AVCOL_SPC_SMPTE240M: colours.matrix = frame->colorspace; break;
        default: break;
    }
    switch (frame->color_primaries) {
        case AVCOL_PRI_BT709: case AVCOL_PRI_BT470BG: case AVCOL_PRI_SMPTE170M: case AVCOL_PRI_BT2020: case AVCOL_PRI_SMPTE432:
            colours.primaries = frame->color_primaries; break;
        case AVCOL_PRI_SMPTE240M: colours.primaries = AVCOL_PRI_SMPTE170M; break;
        default: break;
    }
    switch (frame->color_trc) {
        case AVCOL_TRC_SMPTE2084: case AVCOL_TRC_ARIB_STD_B67: colours.transfer = frame->color_trc; break;
        default: break;
    }
    return colours;
}

// ---- Drawing --------------------------------------------------------------------------------------------

struct plan {
    struct turn turn;
    int width, height;      // scaled, before it is turned
};

static struct plan plan_for(packager_session *s, AVFrame *frame, int width, int height) {
    struct plan plan = {.turn = turn_of(frame)};
    double w, h;
    true_size(s, frame, &w, &h);
    bool is_lying = plan.turn.quarters % 2;
    double room_w = is_lying ? height : width, room_h = is_lying ? width : height;
    double scale = fmin(room_w / w, room_h / h);
    plan.width = even(w * scale, (int)room_w);
    plan.height = even(h * scale, (int)room_h);
    // Less than a line of black is only rounding
    if (room_w - plan.width <= 2) plan.width = (int)room_w;
    if (room_h - plan.height <= 2) plan.height = (int)room_h;
    return plan;
}

static void blacken(uint8_t *const planes[2], const int lines[2], int width, int height) {
    for (int y = 0; y < height; y++) memset(planes[0] + (ptrdiff_t)y * lines[0], 16, width);
    for (int y = 0; y < height / 2; y++) memset(planes[1] + (ptrdiff_t)y * lines[1], 128, width);
}

/// Copies a plane of `size` bytes for each dot, turned. In small squares, which is several times faster than in lines.
static void turn_plane(const uint8_t *from, int from_line, int width, int height, uint8_t *to, int to_line, struct turn turn, int size) {
    enum { SQUARE = 16 };
    for (int top = 0; top < height; top += SQUARE)
        for (int left = 0; left < width; left += SQUARE)
            for (int y = top; y < FFMIN(height, top + SQUARE); y++)
                for (int x = left; x < FFMIN(width, left + SQUARE); x++) {
                    int across = turn.is_mirrored ? width - 1 - x : x, to_x, to_y;
                    switch (turn.quarters) {
                        case 0: to_x = across; to_y = y; break;
                        case 1: to_x = height - 1 - y; to_y = across; break;
                        case 2: to_x = width - 1 - across; to_y = height - 1 - y; break;
                        default: to_x = y; to_y = width - 1 - across; break;
                    }
                    const uint8_t *source = from + (ptrdiff_t)y * from_line + (ptrdiff_t)x * size;
                    uint8_t *target = to + (ptrdiff_t)to_y * to_line + (ptrdiff_t)to_x * size;
                    target[0] = source[0];
                    if (size == 2) target[1] = source[1];
                }
}

static int scale(packager_session *s, const AVFrame *frame, uint8_t *const planes[2], const int lines[2], int width, int height) {
    struct painter *painter = &s->painter;
    struct SwsContext *scaler = painter->scaler = sws_getCachedContext(painter->scaler, frame->width, frame->height, frame->format,
                                                                      width, height, AV_PIX_FMT_NV12, SWS_BICUBIC, NULL, NULL, NULL);
    if (!scaler) return AVERROR(EINVAL);
    struct colours colours = colours_of(frame);
    const AVPixFmtDescriptor *format = av_pix_fmt_desc_get(frame->format);
    bool is_full = frame->color_range == AVCOL_RANGE_JPEG || (format && format->flags & AV_PIX_FMT_FLAG_RGB)
        || (format && !strncmp(format->name, "yuvj", 4));
    sws_setColorspaceDetails(scaler, sws_getCoefficients(colours.matrix), is_full, sws_getCoefficients(painter->colours.matrix), 0,
                             0, 1 << 16, 1 << 16);
    uint8_t *to[4] = {planes[0], planes[1]};
    int to_lines[4] = {lines[0], lines[1]};
    return sws_scale(scaler, (const uint8_t *const *)frame->data, frame->linesize, 0, frame->height, to, to_lines);
}

int shape_draw(packager_session *s, AVFrame *frame, uint8_t *const planes[2], const int lines[2], int width, int height) {
    if (frame->width <= 0 || frame->height <= 0) return AVERROR(EINVAL);
    struct plan plan = plan_for(s, frame, width, height);
    bool is_lying = plan.turn.quarters % 2;
    int covered_w = is_lying ? plan.height : plan.width, covered_h = is_lying ? plan.width : plan.height;
    int left = (width - covered_w) / 4 * 2, top = (height - covered_h) / 4 * 2;
    if (covered_w < width || covered_h < height) blacken(planes, lines, width, height);
    uint8_t *place[2] = {planes[0] + (ptrdiff_t)top * lines[0] + left, planes[1] + (ptrdiff_t)(top / 2) * lines[1] + left};
    if (!plan.turn.quarters && !plan.turn.is_mirrored) return scale(s, frame, place, lines, plan.width, plan.height);

    AVFrame *upright = s->painter.turned;
    if (!upright || upright->width != plan.width || upright->height != plan.height) {
        av_frame_free(&s->painter.turned);
        upright = s->painter.turned = av_frame_alloc();
        if (!upright) return AVERROR(ENOMEM);
        upright->format = AV_PIX_FMT_NV12;
        upright->width = plan.width;
        upright->height = plan.height;
        int error = av_frame_get_buffer(upright, 0);
        if (error < 0) { av_frame_free(&s->painter.turned); return error; }
    }
    int error = scale(s, frame, upright->data, upright->linesize, plan.width, plan.height);
    if (error < 0) return error;
    turn_plane(upright->data[0], upright->linesize[0], plan.width, plan.height, place[0], lines[0], plan.turn, 1);
    turn_plane(upright->data[1], upright->linesize[1], plan.width / 2, plan.height / 2, place[1], lines[1], plan.turn, 2);
    return 0;
}

void shape_close(struct painter *painter) {
    sws_freeContext(painter->scaler);
    painter->scaler = NULL;
    av_frame_free(&painter->turned);
}
