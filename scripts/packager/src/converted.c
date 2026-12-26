// Makes the pieces of a film whose pictures are converted.
#include "internal.h"

/// Reads and converts until all of the piece is here. PACKAGER_END when the film ends before.
static packager_result convert(packager_session *s, int piece) {
    double end = pieces_end(s, piece);
    packager_result result = painter_set_piece(s, piece, s->places.starts[piece].time, end);
    while (result == PACKAGER_OK) {
        double heard = s->sound.index < 0 ? INFINITY : queue_last(&s->sounds, s->sound.out);
        if (s->painter.is_done) {
            if (heard >= end || queue_last(&s->run.coded, s->picture.out) > end + PATIENCE_SECONDS) return PACKAGER_OK;
        } else {
            bool needs_packet;
            result = painter_step(s, &needs_packet);
            if (result != PACKAGER_OK || !needs_packet) continue;
            // Pictures are rare here, and the last one stays
            bool has_some = s->painter.last || s->painter.has_drawn;
            if (s->sound.index >= 0 && heard > end + 2 * PATIENCE_SECONDS && has_some) return PACKAGER_OK;
        }
        result = run_read(s);
        if (result == PACKAGER_END && !s->painter.is_done) result = PACKAGER_OK;      // the decoder still holds some
        if (s->run.coded.bytes + s->sounds.bytes > MOST_PIECE_BYTES) return fail(s, PACKAGER_NO_MEMORY, "a piece is too large");
    }
    return result;
}

/// What is written about the pictures is known when the first one was encoded.
static packager_result describe(packager_session *s) {
    size_t count;
    const uint8_t *parameters = encoder_parameters(&s->painter, &count);
    AVCodecParameters *output = avcodec_parameters_alloc();
    if (!parameters || !output || !(output->extradata = av_mallocz(count + AV_INPUT_BUFFER_PADDING_SIZE))) {
        avcodec_parameters_free(&output);
        return fail(s, PACKAGER_NO_MEMORY, "no memory for the header");
    }
    memcpy(output->extradata, parameters, count);
    output->extradata_size = (int)count;
    output->codec_type = AVMEDIA_TYPE_VIDEO;
    output->codec_id = AV_CODEC_ID_H264;
    output->codec_tag = MKTAG('a','v','c','1');
    output->format = AV_PIX_FMT_YUV420P;
    output->width = s->painter.width;
    output->height = s->painter.height;
    output->sample_aspect_ratio = (AVRational){1, 1};
    output->color_range = AVCOL_RANGE_MPEG;
    output->color_space = s->painter.colours.matrix;
    output->color_primaries = s->painter.colours.primaries;
    output->color_trc = s->painter.colours.transfer;
    avcodec_parameters_free(&s->picture.output);
    s->picture.output = output;
    return PACKAGER_OK;
}

static packager_result make_header(packager_session *s) {
    int first = s->places.first;
    packager_result result = s->run.is_open && s->run.next == first ? PACKAGER_OK : places_go(s, first);
    if (result == PACKAGER_OK) result = painter_set_piece(s, first, s->places.starts[first].time, pieces_end(s, first));
    if (result == PACKAGER_OK) result = painter_first_picture(s);
    if (result == PACKAGER_OK) result = describe(s);
    return result == PACKAGER_OK ? pieces_make_header(s) : result;
}

static packager_result make_piece(packager_session *s, int piece, bool alone, packager_piece_facts *facts) {
    bool is_new = !s->run.is_open || s->run.next != piece;
    packager_result result = is_new ? places_go(s, piece) : PACKAGER_OK;
    if (result == PACKAGER_OK) result = convert(s, piece);
    if (result < 0) return result;
    double start = s->places.starts[piece].time;
    if (is_new || piece == s->places.first) pieces_drop_sound_before(s, start);

    int pictures, sounds;
    pieces_count(s, piece, &pictures, &sounds);
    bool has_more = painter_has_more(s) || s->sounds.count > sounds;
    double shown_to = seconds_of(painter_end(s), s->picture.out);
    bool is_beyond = !has_more && !sounds && !s->painter.has_drawn && shown_to < start + s->frame / 2;
    if (is_beyond) {
        if (shown_to > 0 && shown_to < s->seconds) s->seconds = shown_to;
        s->has_exact_end = true;
        s->run.is_open = false;
        // A player that jumps behind the end waits there for ever, unless it gets something to play
        if (!alone || !is_new) return PACKAGER_END;
        shown_to = start + 1;
    }
    if (has_more) shown_to = packager_piece_start(s, piece + 1);
    else if (sounds) shown_to = fmax(shown_to, seconds_of(sound_heard_at(s, queue_at(&s->sounds, sounds - 1)->packet->pts), s->sound.out));
    if ((result = painter_finish(s, shown_to)) != PACKAGER_OK) return result;
    pictures = s->pictures.count;
    if (!pictures && !sounds) {
        s->run.next = piece + 1;
        return fail(s, PACKAGER_BROKEN, "nothing in piece %d", piece);
    }
    if ((result = fill_piece(s, piece, shown_to, &pictures, &sounds)) != PACKAGER_OK) return result;
    result = pieces_write(s, piece, shown_to, pictures, sounds, facts);
    if (!is_beyond || result != PACKAGER_OK) return result;
    facts->is_last = true;
    s->run.is_open = false;
    return PACKAGER_END;
}

packager_result converted_make(packager_session *s, int piece, bool alone, packager_piece_facts *facts) {
    packager_result result = PACKAGER_OK;
    // The system takes encoders away, most often in the background. Then all is done once more with a new one.
    for (int attempt = 0; attempt < 2; attempt++) {
        if (!s->header) result = make_header(s);
        s->written_count = 0;       // else the header would pass for a piece
        if (result == PACKAGER_OK && piece >= 0) result = make_piece(s, piece, alone, facts);
        if (result != PACKAGER_NO_ENCODER && result != PACKAGER_NO_MEMORY) break;
        // An encoder for whose pictures there was no memory has lost them, and says so for ever
        encoder_close(&s->painter);
        s->run.is_open = false;
        if (result == PACKAGER_NO_MEMORY) break;
        if (attempt == 0) result = PACKAGER_OK;
    }
    return result;
}
