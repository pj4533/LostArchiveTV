// Converts pictures that no iPhone plays: decodes them, makes whole pictures out of half ones, and has them encoded.
//
// Pictures are pulled: each step gives one, or says that a packet must be read first. So nothing is decoded while a
// place is searched, and never more than one picture beyond the piece that is being made. Every piece begins with a
// keyframe exactly at its beginning. Where the film has no picture at that moment, it is the one that is still shown.
#include "internal.h"

#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavutil/cpu.h>
#include <libavutil/pixdesc.h>

/// Less than anybody can see, and more than what containers lose by rounding.
#define EXACT_SECONDS 0.002
/// Screens show 60 pictures in a second. More are left out.
#define LEAST_DISTANCE (1 / 75.0)
/// So many packets or bytes without any picture mean that there will be none.
#define MOST_FRUITLESS 400
#define MOST_FRUITLESS_BYTES (24 << 20)

static packager_result open_decoder(packager_session *s) {
    struct painter *painter = &s->painter;
    const AVCodecParameters *input = s->reader->streams[s->picture.index]->codecpar;
    const AVCodec *codec = avcodec_find_decoder(input->codec_id);
    if (!codec) return fail(s, PACKAGER_NOT_THIS_WAY, "no decoder for %s", avcodec_get_name(input->codec_id));
    AVCodecContext *decoder = painter->decoder = avcodec_alloc_context3(codec);
    if (!painter->frame) painter->frame = av_frame_alloc();
    if (!decoder || !painter->frame || avcodec_parameters_to_context(decoder, input) < 0) {
        avcodec_free_context(&painter->decoder);        // one that is not open must not pass for one that is
        return fail(s, PACKAGER_NO_MEMORY, "no memory for the decoder");
    }
    decoder->pkt_timebase = s->picture.out;
    // Every thread holds pictures. Large ones take more memory than speed is worth, and a slide show has no hurry
    // but would wait for as many slides as there are threads.
    bool is_huge = (int64_t)input->width * input->height > 2100 * 1200;
    decoder->thread_count = 1 / s->frame < 5 ? 1 : av_clip(av_cpu_count() - 1, 1, is_huge ? 2 : 4);
    int error = avcodec_open2(decoder, codec, NULL);
    if (error < 0) {
        avcodec_free_context(&painter->decoder);
        // When it was open before, the film is not to blame. Some decoders say nothing about memory
        return fail_av(s, error, painter->has_opened ? PACKAGER_NO_MEMORY : PACKAGER_NOT_THIS_WAY, "the decoder cannot be opened");
    }
    painter->has_opened = true;
    return PACKAGER_OK;
}

packager_result painter_open(packager_session *s) {
    s->painter.piece = -1;
    return open_decoder(s);
}

void painter_note_palette(struct painter *painter, const AVPacket *packet) {
    size_t size;
    const uint8_t *palette = av_packet_get_side_data(packet, AV_PKT_DATA_PALETTE, &size);
    if (!palette || size != sizeof painter->palette) return;
    memcpy(painter->palette, palette, size);
    painter->has_palette = true;
}

static void close_filter(struct painter *painter) {
    avfilter_graph_free(&painter->graph);
    painter->graph_in = painter->graph_out = NULL;
    painter->has_filter_ended = false;
}

void painter_rest(packager_session *s) {
    struct painter *painter = &s->painter;
    avcodec_free_context(&painter->decoder);
    close_filter(painter);
    av_frame_free(&painter->last);
    av_frame_free(&painter->held);
    encoder_close(painter);
    shape_close(painter);
    queue_clear(&s->run.coded);
}

void painter_close(packager_session *s) {
    painter_rest(s);
    av_frame_free(&s->painter.frame);
}

void painter_begin(packager_session *s) {
    struct painter *painter = &s->painter;
    // Not flushed: some of the old decoders, such as Sorenson 3's, stay at their end after that
    if (painter->has_fed) avcodec_free_context(&painter->decoder);
    painter->has_fed = false;
    encoder_discard(painter);
    close_filter(painter);
    av_frame_free(&painter->last);
    av_frame_free(&painter->held);
    painter->has_sent_end = painter->has_ended = false;
    painter->time = NONE;
    painter->late = 0;
    painter->fruitless = 0;
    painter->fruitless_bytes = 0;
    painter->piece = -1;
}

// ---- Whole pictures from half ones ----------------------------------------------------------------------

/// Only for films that say of their pictures that they are two halves, taken one after the other.
static bool open_filter(packager_session *s, const AVFrame *frame) {
    struct painter *painter = &s->painter;
    if (painter->graph && painter->graph_width == frame->width && painter->graph_height == frame->height
        && painter->graph_format == frame->format) return true;
    close_filter(painter);
    char input[200];
    snprintf(input, sizeof input, "video_size=%dx%d:pix_fmt=%d:time_base=1/%d", frame->width, frame->height, frame->format, s->picture.out.den);
    AVFilterContext *filter = NULL;
    AVFilterGraph *graph = painter->graph = avfilter_graph_alloc();
    bool is_open = graph != NULL;
    if (is_open) graph->nb_threads = 2;
    is_open = is_open
        && avfilter_graph_create_filter(&painter->graph_in, avfilter_get_by_name("buffer"), "in", input, NULL, graph) >= 0
        && avfilter_graph_create_filter(&filter, avfilter_get_by_name("bwdif"), "whole", "mode=send_frame:deint=interlaced", NULL, graph) >= 0
        && avfilter_graph_create_filter(&painter->graph_out, avfilter_get_by_name("buffersink"), "out", NULL, NULL, graph) >= 0
        && avfilter_link(painter->graph_in, 0, filter, 0) >= 0 && avfilter_link(filter, 0, painter->graph_out, 0) >= 0
        && avfilter_graph_config(graph, NULL) >= 0
        // It must not turn the pictures into another kind
        && av_buffersink_get_format(painter->graph_out) == frame->format;
    if (!is_open) { close_filter(painter); return false; }
    painter->graph_width = frame->width;
    painter->graph_height = frame->height;
    painter->graph_format = frame->format;
    return true;
}

static bool take_filtered(packager_session *s) {
    struct painter *painter = &s->painter;
    AVFrame *frame = painter->frame;
    if (!painter->graph || av_buffersink_get_frame(painter->graph_out, frame) < 0) return false;
    AVRational unit = av_buffersink_get_time_base(painter->graph_out);
    frame->pts = av_rescale_q(frame->pts, unit, s->picture.out);
    frame->duration = av_rescale_q(frame->duration, unit, s->picture.out);
    return true;
}

// ---- One picture after the other ------------------------------------------------------------------------

/// When the picture that was just decoded is shown.
static int64_t time_of(packager_session *s, const AVFrame *frame) {
    struct painter *painter = &s->painter;
    int64_t unit = FFMAX(1, units_of(s->frame, s->picture.out)), time = NONE;
    if (frame->pts != NONE) time = frame->best_effort_timestamp;
    // The time of the packet with which the decoder let go of the picture. That is when it is shown, except where the
    // first packet of a film counts as shown at once.
    else if (frame->pkt_dts != NONE) time = frame->pkt_dts - (s->counts_pictures ? painter->decoder->has_b_frames * unit : 0);
    if (time == NONE) time = painter->time == NONE ? units_of(s->places.count ? s->places.starts[s->run.next].time : 0, s->picture.out)
                                                   : painter->time + unit;
    return time;
}

enum step { A_PICTURE, NEEDS_PACKET, NO_MORE, FAILED };

static enum step send_next(packager_session *s) {
    struct painter *painter = &s->painter;
    if (!s->run.coded.count) {
        if (!s->run.has_ended) return NEEDS_PACKET;
        if (painter->has_sent_end) painter->has_ended = true;
        else avcodec_send_packet(painter->decoder, NULL);
        painter->has_sent_end = painter->has_fed = true;
        return A_PICTURE;
    }
    int64_t time = queue_at(&s->run.coded, 0)->place;
    AVPacket *packet = queue_take(&s->run.coded);
    // On the way to the beginning of a piece only those are decoded that others need
    bool is_far = time < painter->begin - units_of(0.5, s->picture.out);
    painter->decoder->skip_frame = is_far ? AVDISCARD_NONREF : AVDISCARD_DEFAULT;
    painter->fruitless++;
    painter->fruitless_bytes += packet->size;
    if (!painter->has_fed && painter->has_palette && !av_packet_get_side_data(packet, AV_PKT_DATA_PALETTE, NULL)) {
        uint8_t *palette = av_packet_new_side_data(packet, AV_PKT_DATA_PALETTE, sizeof painter->palette);
        if (palette) memcpy(palette, painter->palette, sizeof painter->palette);
    }
    painter->has_fed = true;
    int error = avcodec_send_packet(painter->decoder, packet);
    av_packet_free(&packet);
    if (error == AVERROR(ENOMEM)) { fail(s, PACKAGER_NO_MEMORY, "no memory for decoding"); return FAILED; }
    return A_PICTURE;       // a damaged packet is left out
}

/// Puts the next picture into `painter->frame`, with its time on the clock of the film.
static enum step next_picture(packager_session *s) {
    struct painter *painter = &s->painter;
    AVFrame *frame = painter->frame;
    for (int errors = 0;;) {
        if (source_is_cancelled(&s->source)) { fail(s, s->source.failure, "stopped while decoding"); return FAILED; }
        av_frame_unref(frame);
        if (take_filtered(s)) return A_PICTURE;
        if (painter->has_ended) {
            if (!painter->graph || painter->has_filter_ended) return NO_MORE;
            painter->has_filter_ended = true;
            if (av_buffersrc_add_frame(painter->graph_in, NULL) < 0) return NO_MORE;
            continue;
        }
        int error = avcodec_receive_frame(painter->decoder, frame);
        if (error == AVERROR(ENOMEM)) { fail(s, PACKAGER_NO_MEMORY, "no memory for a picture"); return FAILED; }
        if (error == AVERROR_EOF) { painter->has_ended = true; continue; }
        if (error < 0) {
            // Anything else is damage. The decoder goes on with the next packet
            if (error != AVERROR(EAGAIN) && ++errors > 100) painter->has_ended = painter->has_sent_end;
            enum step step = send_next(s);
            if (step != A_PICTURE) return step;
            continue;
        }
        painter->fruitless = 0;
        painter->fruitless_bytes = 0;
        int64_t time = time_of(s, frame);
        if (painter->time != NONE && time <= painter->time) {
            // Damaged times. A few pictures are left out, but a film whose clock stands still goes on.
            if (++painter->late < 4) continue;
            time = painter->time + FFMAX(1, units_of(s->frame, s->picture.out));
        } else {
            painter->late = 0;
        }
        painter->time = frame->pts = time;
        if (frame->duration < 0 || frame->duration > 60 * (int64_t)s->picture.out.den) frame->duration = 0;
        // Once a film had half pictures, all go through the filter, which leaves whole ones as they are
        if (frame->flags & AV_FRAME_FLAG_INTERLACED) painter->is_interlaced = true;
        if (!painter->is_interlaced || !open_filter(s, frame)) return A_PICTURE;
        if (av_buffersrc_add_frame(painter->graph_in, frame) < 0) close_filter(painter);
    }
}

// ---- The pictures of a piece ----------------------------------------------------------------------------

static packager_result draw(packager_session *s, AVFrame *frame, int64_t time) {
    struct painter *painter = &s->painter;
    if (!painter->width) {
        painter->colours = colours_of(frame);
        shape_choose(s, frame, &painter->width, &painter->height);
    }
    packager_result result = encoder_draw(s, frame, time, !painter->has_drawn);
    if (result == PACKAGER_NOT_THIS_WAY) return PACKAGER_OK;        // of a kind that cannot be drawn: left out
    if (result != PACKAGER_OK) return result;
    painter->has_drawn = true;
    painter->drawn = time;
    return PACKAGER_OK;
}

static packager_result remember(packager_session *s, AVFrame **place, AVFrame *frame) {
    if (!*place && !(*place = av_frame_alloc())) return fail(s, PACKAGER_NO_MEMORY, "no memory for a picture");
    av_frame_unref(*place);
    av_frame_move_ref(*place, frame);
    return PACKAGER_OK;
}

/// Draws a picture if it belongs to the piece, or keeps it for the next one.
static packager_result use(packager_session *s, AVFrame *frame) {
    struct painter *painter = &s->painter;
    int64_t exact = units_of(EXACT_SECONDS, s->picture.out), time = frame->pts;
    if (time < painter->begin - exact) return remember(s, &painter->last, frame);
    if (time >= painter->end - exact) {
        painter->is_done = true;
        return remember(s, &painter->held, frame);
    }
    packager_result result = PACKAGER_OK;
    if (!painter->has_drawn && (time <= painter->begin + exact || !painter->last)) {
        result = draw(s, frame, painter->begin);
    } else {
        if (!painter->has_drawn) result = draw(s, painter->last, painter->begin);
        if (result == PACKAGER_OK && time - painter->drawn >= units_of(LEAST_DISTANCE, s->picture.out)) result = draw(s, frame, time);
    }
    return result == PACKAGER_OK ? remember(s, &painter->last, frame) : result;
}

packager_result painter_set_piece(packager_session *s, int piece, double begin, double end) {
    struct painter *painter = &s->painter;
    if (!painter->decoder) {
        packager_result result = open_decoder(s);
        if (result != PACKAGER_OK) return result;
    }
    if (painter->piece == piece) return PACKAGER_OK;        // its first picture was needed for the header
    painter->piece = piece;
    painter->begin = units_of(begin, s->picture.out);
    painter->end = units_of(end, s->picture.out);
    painter->has_drawn = painter->is_done = false;
    if (!painter->held) return PACKAGER_OK;
    AVFrame *held = painter->held;
    painter->held = NULL;
    packager_result result = use(s, held);
    av_frame_free(&held);
    return result;
}

packager_result painter_step(packager_session *s, bool *needs_packet) {
    struct painter *painter = &s->painter;
    *needs_packet = false;
    if (painter->is_done) return PACKAGER_OK;
    switch (next_picture(s)) {
        case A_PICTURE: return use(s, painter->frame);
        case NO_MORE: painter->is_done = true; return PACKAGER_OK;
        case FAILED: return s->source.failure != PACKAGER_OK ? s->source.failure : PACKAGER_NO_MEMORY;
        case NEEDS_PACKET: *needs_packet = true; break;
    }
    if (!painter->width && (painter->fruitless > MOST_FRUITLESS || painter->fruitless_bytes > MOST_FRUITLESS_BYTES))
        return fail(s, PACKAGER_BROKEN, "its pictures cannot be decoded");
    return PACKAGER_OK;
}

packager_result painter_first_picture(packager_session *s) {
    while (!s->painter.has_drawn) {
        bool needs_packet;
        packager_result result = painter_step(s, &needs_packet);
        if (result == PACKAGER_OK && needs_packet) result = run_read(s);
        if (result < 0) return result;
        if (s->painter.is_done && !s->painter.has_drawn) {
            // The only pictures are before the place or behind the piece
            AVFrame *frame = s->painter.last ? s->painter.last : s->painter.held;
            if (frame && (result = draw(s, frame, s->painter.begin)) != PACKAGER_OK) return result;
            if (!s->painter.has_drawn) return fail(s, PACKAGER_BROKEN, "none of its pictures can be decoded");
        }
    }
    return encoder_finish(s);
}

packager_result painter_finish(packager_session *s, double shown_to) {
    struct painter *painter = &s->painter;
    if (!painter->has_drawn) {
        AVFrame *frame = painter->last ? painter->last : painter->held;
        packager_result result = frame ? draw(s, frame, painter->begin) : PACKAGER_OK;
        if (result != PACKAGER_OK) return result;
    }
    packager_result result = encoder_finish(s);
    if (result != PACKAGER_OK) return result;
    struct entry *last = queue_at(&s->pictures, s->pictures.count - 1);
    if (last) last->packet->duration = FFMAX(1, units_of(shown_to, s->picture.out) - last->packet->pts);
    return PACKAGER_OK;
}

bool painter_has_more(const packager_session *s) { return s->painter.held || !s->painter.has_ended || !s->painter.is_done; }

int64_t painter_end(const packager_session *s) {
    const struct painter *painter = &s->painter;
    int64_t frame = FFMAX(1, units_of(s->frame, s->picture.out));
    if (!painter->last) return painter->has_drawn ? painter->drawn + frame : 0;
    return painter->last->pts + (painter->last->duration > 0 ? painter->last->duration : frame);
}

/// Pictures that are kept in any case. What the decoder keeps of its own depends on the kind of film.
int64_t painter_bytes(const packager_session *s) {
    const struct painter *painter = &s->painter;
    if (!painter->decoder) return encoder_bytes(painter);
    AVFrame *frame = painter->last ? painter->last : painter->held;
    int64_t one = 0;
    for (int i = 0; frame && i < AV_NUM_DATA_POINTERS && frame->buf[i]; i++) one += (int64_t)frame->buf[i]->size;
    int64_t held = 4 + 2 * painter->decoder->thread_count + (painter->graph ? 4 : 0);
    return one * held + encoder_bytes(painter);
}
