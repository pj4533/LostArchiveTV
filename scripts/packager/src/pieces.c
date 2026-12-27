// Writes the header and the pieces. FFmpeg's MP4 writer is opened anew for each, so that a piece depends on
// nothing but its packets and its number.
#include "internal.h"

#include <libavutil/intreadwrite.h>
#include <libavutil/opt.h>
#include <stdlib.h>

/// Added to every time, so that none is negative: decoding begins before the first picture is shown.
#define LEAD_SECONDS 10

static int collect(void *opaque, const uint8_t *data, int count) {
    packager_session *s = opaque;
    if (s->written_count + count > s->written_room) {
        size_t room = FFMAX(s->written_room * 2, s->written_count + count + 65536);
        uint8_t *written = realloc(s->written, room);
        if (!written) return AVERROR(ENOMEM);
        s->written = written;
        s->written_room = room;
    }
    memcpy(s->written + s->written_count, data, count);
    s->written_count += count;
    return count;
}

static void close_writer(AVFormatContext *writer) {
    if (!writer) return;
    if (writer->pb) {
        av_freep(&writer->pb->buffer);
        avio_context_free(&writer->pb);
    }
    avformat_free_context(writer);
}

static int add_track(AVFormatContext *writer, const struct track *track) {
    AVStream *stream = avformat_new_stream(writer, NULL);
    if (!stream) return AVERROR(ENOMEM);
    int error = avcodec_parameters_copy(stream->codecpar, track->output);
    if (stream->codecpar->codec_type == AVMEDIA_TYPE_AUDIO) stream->codecpar->codec_tag = 0;
    stream->time_base = track->out;
    stream->sample_aspect_ratio = track->output->sample_aspect_ratio;
    return error;
}

static packager_result open_writer(packager_session *s, AVFormatContext **result, bool has_sound, int number) {
    s->written_count = 0;
    AVFormatContext *writer = NULL;
    int error = avformat_alloc_output_context2(&writer, NULL, "mp4", NULL);
    uint8_t *buffer = error < 0 ? NULL : av_malloc(65536);
    if (buffer && !(writer->pb = avio_alloc_context(buffer, 65536, 1, s, NULL, collect, NULL))) av_freep(&buffer);
    if (!buffer) { avformat_free_context(writer); return fail(s, PACKAGER_NO_MEMORY, "no memory for the writer"); }
    writer->pb->seekable = 0;
    writer->flags |= AVFMT_FLAG_BITEXACT;
    writer->strict_std_compliance = FF_COMPLIANCE_EXPERIMENTAL;
    writer->avoid_negative_ts = 0;

    error = add_track(writer, &s->picture);
    if (error >= 0 && has_sound) error = add_track(writer, &s->sound);
    AVDictionary *options = NULL;
    av_dict_set(&options, "movflags", "delay_moov+frag_custom+default_base_moof+frag_discont+skip_sidx", 0);
    av_dict_set(&options, "use_editlist", "0", 0);
    av_dict_set_int(&options, "fragment_index", number, 0);
    av_dict_set_int(&options, "video_track_timescale", s->picture.out.den, 0);
    if (error >= 0) error = avformat_write_header(writer, &options);
    av_dict_free(&options);
    if (error < 0) { close_writer(writer); return fail_av(s, error, s->header ? PACKAGER_NO_MEMORY : PACKAGER_NOT_THIS_WAY, "the writer refuses the tracks"); }
    *result = writer;
    return PACKAGER_OK;
}

static int write_packet(packager_session *s, AVFormatContext *writer, AVPacket *packet) {
    const struct track *track = packet->stream_index ? &s->sound : &s->picture;
    int64_t lead = (int64_t)LEAD_SECONDS * track->out.den / track->out.num;
    packet->dts += lead;
    packet->pts += lead;
    // Decoding can begin earlier than the lead only in a film with absurd times
    if (packet->dts < 0) return 0;
    av_packet_rescale_ts(packet, track->out, writer->streams[packet->stream_index]->time_base);
    return av_write_frame(writer, packet);
}

/// The first flush gives the header, the second one the piece.
static packager_result close_and_flush(packager_session *s, AVFormatContext *writer, bool has_piece) {
    int error = av_write_frame(writer, NULL);
    if (error >= 0 && has_piece) error = av_write_frame(writer, NULL);
    avio_flush(writer->pb);
    if (error >= 0) error = writer->pb->error;
    close_writer(writer);
    return error < 0 ? fail_av(s, error, PACKAGER_BROKEN, "a piece cannot be written") : PACKAGER_OK;
}

/// Where the first box of a kind begins, or the end.
static size_t box_at(const packager_session *s, uint32_t kind) {
    size_t at = 0;
    while (at + 8 <= s->written_count && AV_RB32(s->written + at + 4) != kind) {
        uint32_t size = AV_RB32(s->written + at);
        if (size < 8) break;
        at += size;
    }
    return FFMIN(at, s->written_count);
}

// ---- The header -----------------------------------------------------------------------------------------

const struct queue *pieces_pictures(const packager_session *s) { return s->converts_picture ? &s->run.coded : &s->pictures; }

packager_result pieces_find_sound(packager_session *s) {
    bool needs_packet = s->sound.index >= 0 && (s->sound_filter || s->sound.output->codec_id == AV_CODEC_ID_AC3
                                                || s->sound.output->codec_id == AV_CODEC_ID_EAC3);
    const struct queue *pictures = pieces_pictures(s);
    packager_result result = PACKAGER_OK;
    while (result == PACKAGER_OK && (!pictures->count || (needs_packet && !s->sounds.count))) {
        struct entry *last = queue_at(pictures, pictures->count - 1);
        struct entry *first = queue_at(pictures, 0);
        if (last && seconds_of(last->place - first->place, s->picture.out) > 2 * PATIENCE_SECONDS) break;
        if (pictures->bytes > MOST_AHEAD_BYTES) break;
        result = run_read(s);
    }
    if (result < 0) return result;
    if (!pictures->count) return fail(s, PACKAGER_BROKEN, "no picture in the film");
    if (needs_packet && !s->sounds.count && (result = late_find_packet(s)) != PACKAGER_OK) return result;
    struct entry *sound = queue_at(&s->sounds, 0);
    if (!s->converts_picture || !needs_packet || !sound || s->header_sound) return PACKAGER_OK;
    // By the time the first picture is converted, the film may have been read from its beginning again
    s->header_sound = av_packet_clone(sound->packet);
    return s->header_sound ? PACKAGER_OK : fail(s, PACKAGER_NO_MEMORY, "no memory for a sound");
}

packager_result pieces_make_header(packager_session *s) {
    if (!s->pictures.count) return fail(s, PACKAGER_BROKEN, "no picture in the film");
    AVFormatContext *writer;
    packager_result result = open_writer(s, &writer, s->sound.index >= 0, 1);
    if (result != PACKAGER_OK) return result;
    int error = 0;
    const struct entry *sound = s->sound.index >= 0 ? queue_at(&s->sounds, 0) : NULL;
    const AVPacket *firsts[] = {queue_at(&s->pictures, 0)->packet, s->sound.index < 0 ? NULL : sound ? sound->packet : s->header_sound};
    for (int i = 0; i < 2 && error >= 0; i++) {
        if (!firsts[i]) continue;
        AVPacket *packet = av_packet_clone(firsts[i]);
        error = packet ? write_packet(s, writer, packet) : AVERROR(ENOMEM);
        av_packet_free(&packet);
    }
    if (error < 0) { close_writer(writer); return fail_av(s, error, PACKAGER_NOT_THIS_WAY, "the writer refuses the film"); }
    result = close_and_flush(s, writer, false);
    if (result != PACKAGER_OK) return result;
    s->header_count = box_at(s, MKBETAG('m','o','o','f'));
    if (s->header_count < 16 || !(s->header = malloc(s->header_count))) return fail(s, PACKAGER_NO_MEMORY, "no header");
    memcpy(s->header, s->written, s->header_count);
    return PACKAGER_OK;
}

// ---- Which packets belong to a piece --------------------------------------------------------------------

static bool is_key(const struct entry *entry) { return entry->packet->flags & AV_PKT_FLAG_KEY; }

/// Whether this picture and all after it belong to `piece` or a later one.
static bool begins(const packager_session *s, const struct entry *picture, int piece) {
    const struct start *start = &s->places.starts[piece];
    double tolerance = places_tolerance(s, piece);
    double place = seconds_of(picture->place, s->picture.out);
    if (!start->has_keyframe) return place >= start->time - tolerance;
    return (is_key(picture) && place >= start->time - tolerance) || place >= start->time + tolerance;
}

double pieces_end(const packager_session *s, int piece) {
    // A film can be longer than it says, but the last piece must stay a piece
    return piece + 1 >= s->places.count ? s->places.starts[piece].time + 60 : s->places.starts[piece + 1].time;
}

/// Reads until the first packets of the next piece are here. PACKAGER_END when the film ends before.
static packager_result read_piece(packager_session *s, int piece) {
    bool is_final = piece + 1 >= s->places.count;
    double end = pieces_end(s, piece);
    int checked = 0;
    bool has_pictures = false;
    for (;;) {
        for (; !has_pictures && checked < s->pictures.count; checked++) {
            const struct entry *picture = queue_at(&s->pictures, checked);
            has_pictures = is_final ? seconds_of(picture->place, s->picture.out) >= end : begins(s, picture, piece + 1);
        }
        bool has_sounds = s->sound.index < 0 || queue_last(&s->sounds, s->sound.out) >= end;
        if (has_pictures && has_sounds) return PACKAGER_OK;
        if (has_pictures && queue_last(&s->pictures, s->picture.out) > end + PATIENCE_SECONDS) return PACKAGER_OK;
        if (has_sounds && s->sound.index >= 0 && queue_last(&s->sounds, s->sound.out) > end + 2 * PATIENCE_SECONDS) return PACKAGER_OK;
        packager_result result = run_read(s);
        if (result != PACKAGER_OK) return result;
        if (s->pictures.bytes + s->sounds.bytes > MOST_PIECE_BYTES) return fail(s, PACKAGER_NO_MEMORY, "a piece is too large");
    }
}

/// After a jump there is sound from before the piece.
void pieces_drop_sound_before(packager_session *s, double start) {
    while (s->sounds.count && seconds_of(queue_at(&s->sounds, 0)->place, s->sound.out) < start - 0.002) {
        AVPacket *packet = queue_take(&s->sounds);
        av_packet_free(&packet);
    }
}

/// After a jump: pictures before the last keyframe that helps are not needed, nor is sound from before the piece.
static void trim(packager_session *s, int piece) {
    double latest = s->places.starts[piece].time + places_tolerance(s, piece);
    int keyframe = 0;
    for (int i = 0; i < s->pictures.count; i++) {
        const struct entry *picture = queue_at(&s->pictures, i);
        if (is_key(picture) && seconds_of(picture->place, s->picture.out) <= latest) keyframe = i;
    }
    for (int i = 0; i < keyframe; i++) { AVPacket *packet = queue_take(&s->pictures); av_packet_free(&packet); }
    pieces_drop_sound_before(s, s->places.starts[piece].time);
}

static int compare_times(const void *a, const void *b) {
    int64_t first = *(const int64_t *)a, second = *(const int64_t *)b;
    return (first > second) - (first < second);
}

/// The pictures from the keyframe up to the beginning of the piece are only there for decoding. The player takes the
/// time of the first picture for the beginning of the piece, and all its later jumps would miss by the difference. So
/// these pictures are put into the last moment before the piece, in their order.
static packager_result squeeze(packager_session *s, int piece, int pictures) {
    const struct start *start = &s->places.starts[piece];
    int64_t begin = units_of(start->time, s->picture.out);
    int64_t limit = begin - units_of(places_tolerance(s, piece), s->picture.out);
    int before = 0, first = -1;
    for (int i = 0; i < pictures; i++) {
        if (queue_at(&s->pictures, i)->packet->pts < limit) before++;
        else if (first < 0) first = i;
    }
    // Pictures that are decoded after a keyframe at the beginning and shown before it cannot be decoded here at all
    if (!before || first == 0) return PACKAGER_OK;
    // Where only sound is left, the last picture stays
    bool is_still = first < 0;
    if (is_still) first = pictures;
    int64_t *times = malloc(before * sizeof *times);
    if (!times) return fail(s, PACKAGER_NO_MEMORY, "no memory for the order of pictures");
    for (int i = 0, k = 0; i < pictures; i++) {
        int64_t shown = queue_at(&s->pictures, i)->packet->pts;
        if (shown < limit) times[k++] = shown;
    }
    qsort(times, before, sizeof *times, compare_times);
    int64_t decoded = first < pictures ? queue_at(&s->pictures, first)->packet->dts : begin;
    for (int i = 0; i < pictures; i++) {
        AVPacket *packet = queue_at(&s->pictures, i)->packet;
        if (packet->pts < limit) {
            const int64_t *place = bsearch(&packet->pts, times, before, sizeof *times, compare_times);
            packet->pts = begin - before + (place ? place - times : 0);
        }
        if (i < first) packet->dts = decoded - first + i;
        if (packet->dts > packet->pts) packet->dts = packet->pts;
    }
    // The one that is decoded last gets the time of the whole piece, so it must also be shown last
    if (is_still) queue_at(&s->pictures, pictures - 1)->packet->pts = begin;
    // Decoding must still go forward
    for (int i = pictures - 2; i >= 0; i--) {
        AVPacket *packet = queue_at(&s->pictures, i)->packet;
        packet->dts = FFMIN(packet->dts, queue_at(&s->pictures, i + 1)->packet->dts - 1);
    }
    free(times);
    return PACKAGER_OK;
}

/// How many packets at the front of each queue belong to the piece.
void pieces_count(const packager_session *s, int piece, int *pictures, int *sounds) {
    bool is_final = piece + 1 >= s->places.count;
    *pictures = s->pictures.count;
    *sounds = s->sounds.count;
    if (is_final) return;
    for (int i = 0; i < *pictures; i++) if (begins(s, queue_at(&s->pictures, i), piece + 1)) *pictures = i;
    double end = s->places.starts[piece + 1].time - 0.002;
    for (int i = 0; i < *sounds; i++) if (seconds_of(queue_at(&s->sounds, i)->place, s->sound.out) >= end) *sounds = i;
}

static double end_of_pictures(const packager_session *s, int pictures) {
    double end = 0;
    for (int i = 0; i < pictures; i++) {
        const AVPacket *packet = queue_at(&s->pictures, i)->packet;
        end = fmax(end, seconds_of(packet->pts, s->picture.out)
                        + (packet->duration > 0 ? seconds_of(packet->duration, s->picture.out) : s->frame));
    }
    return end;
}

// ---- A piece --------------------------------------------------------------------------------------------

static packager_result write_piece(packager_session *s, int piece, double shown_to, int pictures, int sounds,
                                   packager_piece_facts *facts) {
    AVFormatContext *writer;
    packager_result result = open_writer(s, &writer, sounds > 0, piece + 1);
    if (result != PACKAGER_OK) return result;
    int64_t frame = FFMAX(1, units_of(s->frame, s->picture.out)), from = INT64_MAX, to = 0;
    // Where only sound is left, the last picture stays
    double only_sound_to = 0;
    if (s->pictures.count == pictures && sounds)
        only_sound_to = seconds_of(sound_heard_at(s, queue_at(&s->sounds, sounds - 1)->packet->pts), s->sound.out);
    if (only_sound_to < shown_to + 0.5) only_sound_to = 0;
    int error = 0;
    for (int i = 0; i < pictures + sounds && error >= 0; i++) {
        struct queue *queue = i < pictures ? &s->pictures : &s->sounds;
        AVPacket *packet = queue_take(queue);
        const struct entry *next = queue_at(queue, 0);
        // The next sound may still be moved when its piece is filled. A length that does not say so makes AVPlayer cut the sound,
        // and what follows comes early
        bool goes_by_next = next && (i < pictures || packet->duration <= 0);
        int64_t length = goes_by_next ? next->packet->dts - packet->dts : packet->duration > 0 ? packet->duration : frame;
        // The last one may have been moved to the beginning of the piece
        if (i < pictures && !next && s->run.has_ended) length = FFMAX(frame / 2, units_of(fmax(shown_to, only_sound_to), s->picture.out) - packet->pts);
        packet->duration = length > 0 ? length : 1;
        if (i >= pictures) facts->sound_to = seconds_of(sound_heard_at(s, packet->pts + packet->duration), s->sound.out);
        if (i < pictures) {
            // Decoding is ahead of showing. The player ends with the last time of decoding, a few pictures too early
            if (!next && s->run.has_ended) packet->duration += FFMAX(0, packet->pts - packet->dts);
            if (i == 0) facts->begins_with_keyframe = packet->flags & AV_PKT_FLAG_KEY;
            from = FFMIN(from, packet->pts);
            to = FFMAX(to, packet->pts + FFMIN(length > 0 ? length : 1, 10 * (int64_t)s->picture.out.den));
        }
        error = write_packet(s, writer, packet);
        av_packet_free(&packet);
    }
    if (error < 0) { close_writer(writer); return fail_av(s, error, PACKAGER_BROKEN, "a packet cannot be written"); }
    facts->pictures = pictures;
    facts->sounds = sounds;
    facts->from = pictures ? seconds_of(from, s->picture.out) : 0;
    facts->to = pictures ? seconds_of(to, s->picture.out) : 0;
    return close_and_flush(s, writer, true);
}

packager_result pieces_write(packager_session *s, int piece, double shown_to, int pictures, int sounds, packager_piece_facts *facts) {
    packager_result result = write_piece(s, piece, shown_to, pictures, sounds, facts);
    if (result != PACKAGER_OK) return result;
    s->run.next = piece + 1;
    s->run.has_given_pictures = s->run.has_given_pictures || pictures;
    bool is_empty = !s->pictures.count && !s->sounds.count && !(s->converts_picture && painter_has_more(s));
    facts->is_last = piece + 1 >= s->places.count || (s->run.has_ended && is_empty);
    if (facts->is_last && (facts->pictures || facts->sounds)) {
        // A little more sound than pictures is usual and does not count
        s->seconds = facts->sound_to > facts->to + 0.5 ? facts->sound_to : facts->to;
        s->has_exact_end = true;
    }
    return PACKAGER_OK;
}

static packager_result make_piece(packager_session *s, int piece, bool alone, packager_piece_facts *facts) {
    packager_result result = PACKAGER_OK;
    bool is_new = !s->run.is_open || s->run.next != piece;
    if (!is_new && alone && s->run.next != s->places.first) {
        while (result == PACKAGER_OK && !s->pictures.count) result = run_read(s);
        if (result < 0) return result;
        is_new = !s->pictures.count || !is_key(queue_at(&s->pictures, 0));
    }
    if (is_new && (result = places_go(s, piece)) != PACKAGER_OK) return result;
    result = read_piece(s, piece);
    if (result < 0) return result;
    if (is_new || piece == s->places.first) trim(s, piece);

    int pictures, sounds;
    pieces_count(s, piece, &pictures, &sounds);
    if (!is_new && !pictures && sounds && !s->pictures.count && s->run.has_given_pictures) {
        // Only sound is left. AVPlayer would end the film with the last picture, so each piece gets it again
        is_new = true;
        if ((result = places_go(s, piece)) != PACKAGER_OK || (result = read_piece(s, piece)) < 0) return result;
        trim(s, piece);
        pieces_count(s, piece, &pictures, &sounds);
    }
    // After the end of the film a jump arrives at the last keyframe
    double start = s->places.starts[piece].time;
    bool is_beyond = s->run.has_ended && !sounds
        && !(pictures && queue_last(&s->pictures, s->picture.out) >= start - s->frame);
    if (!pictures && !sounds) is_beyond = true;
    if (is_beyond) {
        if (s->run.has_ended) {
            double end = end_of_pictures(s, pictures);
            if (end > 0 && end < s->seconds) s->seconds = end;
            s->has_exact_end = true;
            s->run.is_open = false;
            // A player that jumps behind the end waits there for ever, unless it gets something to play
            if (alone && is_new && pictures) {
                result = squeeze(s, piece, pictures);
                if (result == PACKAGER_OK) result = fill_piece(s, piece, start + 1, &pictures, &sounds);
                if (result == PACKAGER_OK) result = write_piece(s, piece, start + 1, pictures, sounds, facts);
                facts->is_last = true;
                if (result != PACKAGER_OK) return result;
            }
            return PACKAGER_END;
        }
        s->run.next = piece + 1;        // a hole in the film
        return fail(s, PACKAGER_BROKEN, "nothing in piece %d", piece);
    }
    double shown_to = end_of_pictures(s, pictures);
    if (is_new && (result = squeeze(s, piece, pictures)) != PACKAGER_OK) return result;
    if ((result = fill_piece(s, piece, shown_to, &pictures, &sounds)) != PACKAGER_OK) return result;
    return pieces_write(s, piece, shown_to, pictures, sounds, facts);
}

/// - Parameter piece: -1 for the header of a converted film.
static packager_result make(packager_session *s, int piece, bool alone, packager_piece_facts *facts) {
    packager_result result = PACKAGER_OK;
    if (s->is_stale && (result = tracks_reopen(s)) == PACKAGER_OK) s->is_stale = false;
    if (result == PACKAGER_OK) result = (s->converts_picture ? converted_make : make_piece)(s, piece, alone, facts);
    if (result < 0) {
        s->run.is_open = false;
        // The reader may have stopped in the middle of anything
        s->is_stale = s->is_stale || (result != PACKAGER_BROKEN && result != PACKAGER_NO_ENCODER) || s->source.failure != PACKAGER_OK;
    }
    return result;
}

packager_result packager_header(packager_session *s, packager_bytes *header) {
    *header = (packager_bytes){0};
    if (!s->header) {
        packager_result result = make(s, -1, false, &(packager_piece_facts){0});
        if (result != PACKAGER_OK) return result < 0 ? result : fail(s, PACKAGER_BROKEN, "no picture in the film");
    }
    header->data = malloc(s->header_count);
    if (!header->data) return fail(s, PACKAGER_NO_MEMORY, "no memory for the header");
    memcpy(header->data, s->header, s->header_count);
    header->count = s->header_count;
    return PACKAGER_OK;
}

packager_result packager_piece(packager_session *s, int piece, bool alone, packager_bytes *bytes, packager_piece_facts *facts) {
    *bytes = (packager_bytes){0};
    *facts = (packager_piece_facts){0};
    if (piece < 0) return fail(s, PACKAGER_NOT_THIS_WAY, "there is no piece %d", piece);
    if (piece >= s->places.count) return PACKAGER_END;
    s->written_count = 0;
    packager_result result = make(s, piece, alone, facts);
    if (result < 0 || !s->written_count) return result;

    size_t start = box_at(s, MKBETAG('m','o','o','f'));
    if (start + 16 > s->written_count) return fail(s, PACKAGER_NO_MEMORY, "the writer gave nothing");
    memmove(s->written, s->written + start, s->written_count - start);
    *bytes = (packager_bytes){s->written, s->written_count - start};
    s->written = NULL;
    s->written_count = s->written_room = 0;
    return result;
}
