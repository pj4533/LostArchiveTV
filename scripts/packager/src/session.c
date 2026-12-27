// The life of a session, and what is said about it.
#include "internal.h"

#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>

packager_result fail(packager_session *s, packager_result result, const char *format, ...) {
    va_list values;
    va_start(values, format);
    vsnprintf(s->message, sizeof s->message, format, values);
    va_end(values);
    return result;
}

packager_result fail_av(packager_session *s, int error, packager_result otherwise, const char *what) {
    char reason[AV_ERROR_MAX_STRING_SIZE] = "";
    av_strerror(error, reason, sizeof reason);
    packager_result result = s->source.failure != PACKAGER_OK ? s->source.failure
                           : error == AVERROR(ENOMEM) ? PACKAGER_NO_MEMORY : otherwise;
    return fail(s, result, "%s: %s", what, reason);
}

/// FFmpeg has one setting for its log. The only thing that sessions share; damaged films would fill the log.
static void be_quiet(void) { av_log_set_level(AV_LOG_QUIET); }

packager_result packager_open(const packager_source *source, const packager_options *options, packager_session **session,
                              char *message, size_t message_size) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, be_quiet);
    *session = NULL;
    if (message && message_size) message[0] = 0;
    packager_session *s = calloc(1, sizeof *s);
    if (!s) return PACKAGER_NO_MEMORY;
    s->source.outside = *source;
    s->options = *options;
    s->picture.index = s->sound.index = s->busiest_picture = s->busiest_sound = -1;
    s->sound_phase = NONE;

    packager_result result = PACKAGER_OK;
    if (source->size <= 0 || !source->read) result = fail(s, PACKAGER_NOT_THIS_WAY, "a film without bytes");
    else if (!(s->packet = av_packet_alloc())) result = fail(s, PACKAGER_NO_MEMORY, "no memory");
    if (result == PACKAGER_OK) result = tracks_open(s);
    if (result == PACKAGER_OK) result = places_find(s);
    if (result == PACKAGER_OK) result = pieces_find_sound(s);
    // Converting is another matter: the caller decides when there is room for it
    if (result == PACKAGER_OK && !s->converts_picture) result = pieces_make_header(s);
    if (result != PACKAGER_OK) {
        if (message && message_size) snprintf(message, message_size, "%s", s->message);
        packager_close(s);
        return result == PACKAGER_END ? PACKAGER_BROKEN : result;
    }
    *session = s;
    return PACKAGER_OK;
}

void packager_close(packager_session *s) {
    if (!s) return;
    painter_close(s);
    tracks_close(s);
    places_free(&s->places);
    queue_free(&s->pictures);
    queue_free(&s->sounds);
    queue_free(&s->run.early);
    queue_free(&s->run.coded);
    av_packet_free(&s->packet);
    av_packet_free(&s->silence);
    free(s->written);
    free(s->header);
    free(s);
}

packager_description packager_describe(const packager_session *s) {
    static const char *const ways[] = {[BY_INDEX] = "index", [BY_READER] = "reader", [BY_SEARCH] = "search", [BY_SHARE] = "share"};
    return (packager_description){
        .container = s->reader ? s->reader->iformat->name : "",
        .picture = avcodec_get_name(s->picture_codec),
        .sound = s->sound.index >= 0 ? avcodec_get_name(s->sound_codec) : "",
        .width = s->picture.output->width,
        .height = s->picture.output->height,
        .converts_picture = s->converts_picture,
        .pictures_per_second = s->rate.num > 0 && s->rate.den > 0 ? av_q2d(s->rate) : 0,
        .sound_tracks = s->sound_tracks,
        .lacks_sound = s->sound.index < 0 && s->lacks_sound,
        .copies_sound = s->sound.index >= 0 && !s->converts_sound,
        .seconds = s->seconds,
        .has_exact_end = s->has_exact_end,
        .start = s->places.starts[s->places.first].time,
        .first_piece = s->places.first,
        .pieces = s->places.count,
        .places = ways[s->places.way],
    };
}

double packager_piece_start(const packager_session *s, int piece) {
    if (piece < 0) return 0;
    return piece < s->places.count ? s->places.starts[piece].time : s->seconds;
}

void packager_rest(packager_session *s) {
    if (!s->converts_picture || (!s->painter.decoder && !s->painter.encoder)) return;
    painter_rest(s);
    // The next piece reads from its beginning again
    queue_clear(&s->pictures);
    queue_clear(&s->sounds);
    s->run.is_open = false;
}

void packager_lose_encoder(packager_session *s, int refusals) { encoder_break(&s->painter, refusals); }

int64_t packager_memory(const packager_session *s) {
    if (!s->converts_picture) return 0;
    return painter_bytes(s) + s->run.coded.bytes + s->pictures.bytes + s->sounds.bytes;
}

const char *packager_message(const packager_session *s) { return s->message; }
