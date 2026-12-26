// One stretch of reading: packets come from the reader, get their times on the clock of the film, and wait in
// the queues of pictures and sounds.
#include "internal.h"

#include <libavutil/intreadwrite.h>
#include <libavutil/mathematics.h>

/// Times that leap by more than this are another recording, or a counter that began anew.
#define LEAP_SECONDS 5
/// Pictures without a decoding time that are kept until one has it.
#define MOST_EARLY 64
#define MOST_BAD_READS 300
#define MOST_WITHOUT_KEYFRAME 300

double seconds_of(int64_t time, AVRational unit) { return time * av_q2d(unit); }
int64_t units_of(double seconds, AVRational unit) { return llrint(seconds / av_q2d(unit)); }

void run_begin(packager_session *s, double from) {
    queue_clear(&s->pictures);
    queue_clear(&s->sounds);
    queue_clear(&s->run.early);
    queue_clear(&s->run.coded);
    struct queue early = s->run.early, coded = s->run.coded;
    s->run = (struct run){.is_open = true, .waits_for_keyframe = true, .early = early, .coded = coded, .last_decoding = NONE,
                          .keyframe = NONE, .last_seen = {NONE, NONE}, .last_stated_sound = NONE, .real_time = NONE, .order_base = NONE, .anchor = NAN};
    s->run.from = s->sound.index >= 0 ? units_of(from, s->sound.out) : 0;
    if (s->converts_picture) painter_begin(s);
    if (s->sound_filter) av_bsf_flush(s->sound_filter);
    if (s->sound.index >= 0 && s->converts_sound) sound_begin(s, from);
}

/// On the clock of the film. Where the times leap, the film goes on without a hole.
static int64_t film_time(packager_session *s, int64_t time, const struct track *track, int which) {
    int64_t result = av_rescale_q_rnd(time, track->in, track->out, AV_ROUND_NEAR_INF | AV_ROUND_PASS_MINMAX);
    if (result == NONE || result == INT64_MAX) return NONE;
    result = av_sat_sub64(result, track->origin);
    int64_t *shift = s->run.shift, *last = s->run.last_seen;
    // With an index the times are what the index says, holes included
    if (last[which] != NONE && s->places.way != BY_INDEX) {
        double leap = seconds_of(av_sat_sub64(av_sat_add64(result, shift[which]), last[which]), track->out);
        if (fabs(leap) > LEAP_SECONDS) {
            // The other track may have leapt before: then both stay together
            AVRational other_unit = which ? s->picture.out : s->sound.out;
            int64_t other = s->sound.index >= 0 ? av_rescale_q(shift[!which], other_unit, track->out) : 0;
            double with_other = seconds_of(av_sat_sub64(av_sat_add64(result, other), last[which]), track->out);
            shift[which] = fabs(with_other) < 1 && s->sound.index >= 0 ? other
                         : av_sat_sub64(av_sat_add64(last[which], units_of(s->frame, track->out)), result);
        }
    }
    result = av_sat_add64(result, shift[which]);
    // Far outside any film. Sums further on must not overflow.
    if (llabs(result) > (int64_t)(1e6 / av_q2d(track->out))) return NONE;
    last[which] = result;
    return result;
}

// ---- Pictures -------------------------------------------------------------------------------------------

/// A search then knows how far before a place it must look.
static void note_distance(packager_session *s, int64_t keyframe) {
    double distance = seconds_of(keyframe - s->run.keyframe, s->picture.out);
    if (distance > s->places.keyframe_distance) s->places.keyframe_distance = FFMIN(distance, 12);
}

static packager_result queue_picture(packager_session *s, AVPacket *packet) {
    struct run *run = &s->run;
    if (run->last_decoding != NONE && packet->dts <= run->last_decoding) packet->dts = run->last_decoding + 1;
    if (packet->pts < packet->dts) {
        // Readers guess the times of decoding, and learn only from the film how far they are ahead
        packet->dts = packet->pts;
        int64_t next = packet->dts;
        for (int i = s->pictures.count - 1; i >= 0; i--) {
            AVPacket *before = queue_at(&s->pictures, i)->packet;
            if (before->dts < next) break;
            next = before->dts = next - 1;
        }
    }
    run->last_decoding = packet->dts;
    if (packet->flags & AV_PKT_FLAG_KEY) {
        if (run->keyframe != NONE) note_distance(s, packet->pts);
        run->delay = packet->pts - packet->dts;
        run->keyframe = packet->pts;
    }
    return queue_add(&s->pictures, packet, packet->dts + run->delay) == PACKAGER_OK
        ? PACKAGER_OK : fail(s, PACKAGER_NO_MEMORY, "too many pictures for one piece");
}

/// Gives the waiting pictures decoding times that lead up to `next`, one picture apart.
static packager_result settle_early(packager_session *s, int64_t next) {
    struct queue *early = &s->run.early;
    int64_t frame = FFMAX(1, units_of(s->frame, s->picture.out));
    if (next == NONE) {
        // Nothing to go by but the times of showing: the smallest of them, minus the longest wait
        int64_t least = INT64_MAX;
        for (int i = 0; i < early->count; i++) least = FFMIN(least, queue_at(early, i)->packet->pts);
        next = least + (early->count - FFMAX(0, s->picture.output->video_delay)) * frame;
        for (int i = 0; i < early->count; i++) {
            int64_t shown = queue_at(early, i)->packet->pts;
            next = FFMIN(next, shown + (early->count - i) * frame);
        }
    }
    int count = early->count;
    for (int i = 0; i < count; i++) {
        AVPacket *packet = queue_take(early);
        packet->dts = next - (count - i) * frame;
        packager_result result = queue_picture(s, packet);
        if (result != PACKAGER_OK) return result;
    }
    return PACKAGER_OK;
}

/// When a picture is shown, from the number inside it, where only the order of decoding is known.
static void find_order(packager_session *s, AVPacket *packet) {
    struct run *run = &s->run;
    int64_t frame = FFMAX(1, units_of(s->frame, s->picture.out));
    uint8_t *data = NULL;
    int size = 0;
    av_parser_parse2(s->order_parser, s->order_context, &data, &size, packet->data, packet->size, NONE, NONE, 0);
    int number = s->order_parser->output_picture_number;
    if (packet->flags & AV_PKT_FLAG_KEY || run->order_base == NONE) {
        run->order_base = packet->dts;
        run->order_first = number;
        if (!run->order_step) run->order_step = 2;      // two fields in each picture, as almost all encoders count
    } else if (abs(number - run->order_first) % 2) {
        run->order_step = 1;
    }
    packet->pts = run->order_base + (int64_t)(number - run->order_first) / run->order_step * frame;
    int64_t delay = s->picture.output->video_delay * frame;
    if (s->counts_pictures) packet->dts -= delay;
    else packet->pts += delay;
}

/// Notes a keyframe for whoever looks for a place. The picture is decoded when it is needed.
/// - Parameter time: about when it is shown. The packet itself has only the times that the film gives it.
static packager_result keep_coded(packager_session *s, AVPacket *packet, int64_t time, bool is_key) {
    struct run *run = &s->run;
    if (is_key) {
        if (run->keyframe != NONE) note_distance(s, time);
        run->keyframe = time;
    }
    return queue_add(&run->coded, packet, time) == PACKAGER_OK
        ? PACKAGER_OK : fail(s, PACKAGER_NO_MEMORY, "too many pictures for one piece");
}

/// In RealVideo, a picture between two others is stamped with just a moment after the later one. When it is shown is
/// only written inside it, as the distance from that one.
static void correct_real_time(packager_session *s, AVPacket *packet) {
    struct run *run = &s->run;
    const AVCodecParameters *input = s->reader->streams[s->picture.index]->codecpar;
    size_t start = packet->size > 0 ? 1 + 8 * ((size_t)packet->data[0] + 1) : 0;
    if (!start || start + 4 > (size_t)packet->size || packet->pts == NONE) return;
    double rate = 1000;
    uint32_t bits = AV_RB32(packet->data + start), type, stamp, most = 0x1FFF;
    switch (s->picture_codec) {
        case AV_CODEC_ID_RV20: {
            bool is_newer = input->extradata_size >= 8 && ((AV_RB32(input->extradata + 4) >> 20) & 0xFF) >= 2;
            type = bits >> 30;
            stamp = is_newer ? ((bits >> 10) & 0x1FFF) << 2 : ((bits >> 16) & 0xFF) << 7;
            most = 0x7FFF;
            rate = 4000;
            break;
        }
        case AV_CODEC_ID_RV30: type = (bits >> 27) & 3; stamp = (bits >> 7) & most; break;
        case AV_CODEC_ID_RV40: type = (bits >> 29) & 3; stamp = (bits >> 6) & most; break;
        default: return;
    }
    if (type != 3) {
        run->real_time = packet->pts;
        run->real_stamp = stamp;
    } else if (run->real_time != NONE) {
        packet->pts = run->real_time - units_of(((run->real_stamp - stamp) & most) / rate, s->picture.out);
        packet->dts = NONE;
    }
}

static packager_result add_picture(packager_session *s, AVPacket *source) {
    struct run *run = &s->run;
    bool is_key = source->flags & AV_PKT_FLAG_KEY;
    painter_note_palette(&s->painter, source);
    if (run->waits_for_keyframe) {
        // Some films never say which pictures stand alone. Decoders find their way after a while
        if (!is_key && s->converts_picture && ++run->without_keyframe > MOST_WITHOUT_KEYFRAME) is_key = true;
        if (!is_key) return PACKAGER_OK;
        run->waits_for_keyframe = false;
    }
    AVPacket *packet = av_packet_alloc();
    if (!packet) return fail(s, PACKAGER_NO_MEMORY, "no memory for a picture");
    av_packet_move_ref(packet, source);
    if (!s->converts_picture) av_packet_free_side_data(packet);     // decoders need colour tables, for example

    int64_t decoding = packet->dts, showing = packet->pts;
    int64_t frame = FFMAX(1, units_of(s->frame, s->picture.out));
    if (s->has_no_times) {
        decoding = units_of(run->untimed++ * s->frame, s->picture.in);
        showing = NONE;
    }
    if (decoding == NONE && showing == NONE) {
        // A field or a slice that belongs to what came before, or a film without any times
        showing = run->last_seen[0] == NONE ? 0 : run->last_seen[0] + frame;
        run->last_seen[0] = showing;
        packet->pts = showing;
        packet->dts = NONE;
    } else {
        int64_t known = film_time(s, decoding != NONE ? decoding : showing, &s->picture, 0);
        if (known == NONE) { av_packet_free(&packet); return PACKAGER_OK; }
        int64_t ahead = decoding != NONE && showing != NONE
            ? av_rescale_q(av_sat_sub64(showing, decoding), s->picture.in, s->picture.out) : 0;
        if (llabs(ahead) > (int64_t)(60 / av_q2d(s->picture.out))) ahead = 0;
        if (!isnan(run->anchor)) {
            int64_t shift = units_of(run->anchor, s->picture.out) - known - ahead;
            run->shift[0] += shift;
            if (s->sound.index >= 0) run->shift[1] += av_rescale_q(shift, s->picture.out, s->sound.out);
            run->last_seen[0] = known += shift;
            run->anchor = NAN;
        }
        packet->dts = decoding != NONE ? known : NONE;
        packet->pts = known + ahead;
    }
    packet->duration = av_rescale_q(FFMAX(0, packet->duration), s->picture.in, s->picture.out);
    if (packet->duration > 60 / av_q2d(s->picture.out)) packet->duration = 0;
    packet->time_base = s->picture.out;
    packet->stream_index = 0;
    packet->pos = -1;
    if (s->converts_picture) {
        if (showing != NONE) correct_real_time(s, packet);
        int64_t time = packet->pts;
        if (showing == NONE || (s->counts_pictures && decoding != NONE)) packet->pts = NONE;
        return keep_coded(s, packet, time, is_key);
    }
    if (s->order_parser && decoding != NONE && showing == NONE) find_order(s, packet);

    if (packet->dts == NONE) {
        if (s->picture.output->video_delay <= 0) {
            packet->dts = packet->pts;
        } else {
            if (queue_add(&run->early, packet, 0) != PACKAGER_OK) return fail(s, PACKAGER_NO_MEMORY, "too many pictures");
            return run->early.count > MOST_EARLY ? settle_early(s, NONE) : PACKAGER_OK;
        }
    }
    if (run->early.count) {
        packager_result result = settle_early(s, packet->dts);
        if (result != PACKAGER_OK) { av_packet_free(&packet); return result; }
    }
    return queue_picture(s, packet);
}

// ---- Sound ----------------------------------------------------------------------------------------------

/// Samples in a packet, all of which are as long in the kinds that are copied.
static int64_t length_of(packager_session *s, const AVPacket *packet) {
    int length = s->sound.output->frame_size;
    if (length <= 0) length = av_get_audio_frame_duration2(s->sound.output, packet->size);
    if (length <= 0) length = (int)FFMIN(8192, av_rescale_q(FFMAX(0, packet->duration), s->sound.in, s->sound.out));
    return length > 0 ? length : 1024;
}

static packager_result copy_sound(packager_session *s, AVPacket *source, int64_t time) {
    struct run *run = &s->run;
    int64_t length = length_of(s, source);
    // Containers round times to milliseconds. Packets that follow each other are laid end to end.
    if (run->has_sound && llabs(time - run->next_sound) < FFMIN(length / 2, s->sound.out.den / 50)) time = run->next_sound;
    if (run->has_sound && time < run->next_sound) return PACKAGER_OK;      // sound that is there twice
    run->has_sound = true;
    run->next_sound = time + length;
    // The one that began a moment earlier belongs to the piece before
    if (time + s->sound.out.den / 500 < run->from) return PACKAGER_OK;

    AVPacket *packet = av_packet_alloc();
    if (!packet) return fail(s, PACKAGER_NO_MEMORY, "no memory for a sound");
    av_packet_move_ref(packet, source);
    av_packet_free_side_data(packet);
    packet->pts = packet->dts = time;
    packet->duration = length;
    packet->time_base = s->sound.out;
    packet->stream_index = 1;
    packet->pos = -1;
    packet->flags |= AV_PKT_FLAG_KEY;
    return queue_add(&s->sounds, packet, time) == PACKAGER_OK
        ? PACKAGER_OK : fail(s, PACKAGER_NO_MEMORY, "too many sounds for one piece");
}

static packager_result filter_sound(packager_session *s, AVPacket *packet, int64_t time) {
    if (av_bsf_send_packet(s->sound_filter, packet) < 0) return PACKAGER_OK;     // a damaged packet
    while (av_bsf_receive_packet(s->sound_filter, packet) >= 0) {
        size_t size = 0;
        const uint8_t *header = av_packet_get_side_data(packet, AV_PKT_DATA_NEW_EXTRADATA, &size);
        AVCodecParameters *output = s->sound.output;
        if (header && size >= 2 && size < 1024 && output->extradata_size <= 0) {
            av_freep(&output->extradata);
            output->extradata = av_mallocz(size + AV_INPUT_BUFFER_PADDING_SIZE);
            if (!output->extradata) return fail(s, PACKAGER_NO_MEMORY, "no memory for the sound header");
            memcpy(output->extradata, header, size);
            output->extradata_size = (int)size;
        }
        packager_result result = copy_sound(s, packet, time);
        av_packet_unref(packet);
        if (result != PACKAGER_OK) return result;
    }
    return PACKAGER_OK;
}

static packager_result add_sound(packager_session *s, AVPacket *packet) {
    int64_t time = packet->pts != NONE ? packet->pts : packet->dts;
    // Real files give the time of a block of sound to each packet in it
    bool is_same = time != NONE && time == s->run.last_stated_sound;
    if (time != NONE) s->run.last_stated_sound = time;
    if (time == NONE || is_same) {
        if (s->run.last_seen[1] == NONE) return PACKAGER_OK;
        time = s->converts_sound ? NONE : s->run.next_sound;    // it follows what came before
    } else {
        time = film_time(s, time, &s->sound, 1);
        if (time == NONE) return PACKAGER_OK;
        if (!s->converts_sound && s->sound.output->codec_id == AV_CODEC_ID_AAC) {
            if (s->sound.output->extradata_size < 2) sound_look_at(s, packet);
            time += s->sound_is_early_by;
        }
    }
    if (s->converts_sound) return sound_add(s, packet, time);
    return s->sound_filter ? filter_sound(s, packet, time) : copy_sound(s, packet, time);
}

// ---- Reading --------------------------------------------------------------------------------------------

static packager_result finish_run(packager_session *s) {
    s->run.has_ended = true;
    packager_result result = s->run.early.count ? settle_early(s, NONE) : PACKAGER_OK;
    if (result == PACKAGER_OK && s->sound.index >= 0 && s->converts_sound) result = sound_finish(s);
    return result == PACKAGER_OK ? PACKAGER_END : result;
}

packager_result run_read(packager_session *s) {
    if (s->run.has_ended) return PACKAGER_END;
    AVPacket *packet = s->packet;
    int error = av_read_frame(s->reader, packet);
    if (source_is_cancelled(&s->source)) {
        if (error >= 0) av_packet_unref(packet);
        return fail(s, s->source.failure, "stopped while reading");
    }
    if (error < 0) {
        if (error == AVERROR(ENOMEM)) return fail(s, PACKAGER_NO_MEMORY, "no memory while reading");
        // A damaged place is passed over. The end can look like damage, too.
        if (error == AVERROR_EOF || avio_feof(s->reader->pb) || ++s->run.bad_reads > MOST_BAD_READS) return finish_run(s);
        return PACKAGER_OK;
    }
    s->run.bad_reads = 0;
    packager_result result = PACKAGER_OK;
    if (packet->size > 0) {
        if (packet->stream_index == s->picture.index) result = add_picture(s, packet);
        // While the first picture is to get a time of our own, sound before it has none
        else if (packet->stream_index == s->sound.index && isnan(s->run.anchor)) result = add_sound(s, packet);
        else if (packet->stream_index != s->sound.index) late_note(s, packet);
    }
    av_packet_unref(packet);
    return result;
}
