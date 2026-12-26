// Where the pieces of a film begin, and how to get there.
//
// Where the container lists its keyframes, pieces begin at them. Else they lie on an even grid through the first
// picture that is shown, and a place is found by going to a byte, looking at the time there and correcting.
#include "internal.h"
#include "scan.h"

#include <libavutil/avstring.h>
#include <stdlib.h>

#define MOST_SECONDS 1e6
#define END_BYTES (512 << 10)

void places_free(struct places *places) {
    free(places->starts);
    *places = (struct places){0};
}

static AVStream *picture_stream(const packager_session *s) { return s->reader->streams[s->picture.index]; }

/// On the clock of the film, from a time of a track in the reader.
static double film_seconds(const packager_session *s, int64_t time, const struct track *track) {
    return time == NONE ? NAN : time * av_q2d(track->in) - seconds_of(track->origin, track->out);
}

/// Exact for a key frame that the index lists: its times can be those of decoding.
double places_tolerance(const packager_session *s, int piece) {
    return s->places.starts[piece].has_keyframe ? 0.4 : FFMIN(0.02, s->frame / 2);
}

// ---- The length of the film -----------------------------------------------------------------------------

/// What the header or the metadata says, or 0.
static double stated_length(const packager_session *s) {
    if (s->options.stated_seconds > 0) return s->options.stated_seconds;
    bool is_known = s->reader->duration > 0 && s->reader->duration_estimation_method != AVFMT_DURATION_FROM_BITRATE;
    return is_known ? s->reader->duration / (double)AV_TIME_BASE : 0;
}

/// The time at the very end, from the last bytes of the film. NAN when nothing there has a time.
static packager_result look_at_end(packager_session *s, double *end) {
    *end = NAN;
    int64_t size = s->source.outside.size;
    // What follows the last picture, such as an index, can look like packets with absurd times
    double stated = stated_length(s), most = stated > 0 ? 3 * stated + 600 : MOST_SECONDS;
    for (int64_t back = END_BYTES; isnan(*end); back *= 4) {
        packager_result result = scan_go(s, FFMAX(0, size - back));
        if (result < 0) return result;
        for (int bad = 0; result == PACKAGER_OK && bad < 300;) {
            int error = av_read_frame(s->reader, s->packet);
            if (source_is_cancelled(&s->source)) {
                av_packet_unref(s->packet);
                return fail(s, s->source.failure, "stopped at the end of the film");
            }
            if (error == AVERROR_EOF || (error < 0 && avio_feof(s->reader->pb))) break;
            if (error < 0) { bad++; continue; }
            bool is_picture = s->packet->stream_index == s->picture.index;
            if (is_picture || s->packet->stream_index == s->sound.index) {
                double time = film_seconds(s, s->packet->pts != NONE ? s->packet->pts : s->packet->dts,
                                           is_picture ? &s->picture : &s->sound);
                if (!isnan(time) && time < most) *end = fmax(isnan(*end) ? time : *end, time + (is_picture ? s->frame : 0));
            }
            const AVStream *stream = error >= 0 ? s->reader->streams[s->packet->stream_index] : NULL;
            if (stream && stream->codecpar->codec_type == AVMEDIA_TYPE_AUDIO && s->sound.index < 0 && !s->late_sound && s->packet->size > 0)
                s->late_sound = av_packet_clone(s->packet);
            av_packet_unref(s->packet);
        }
        if (size - back <= 0 || back > (8 << 20)) break;
    }
    return PACKAGER_OK;
}

/// The time of the first keyframe from a byte on.
static packager_result time_at(packager_session *s, int64_t byte, double anchor, double *time) {
    *time = NAN;
    packager_result result = scan_go(s, byte);
    if (result != PACKAGER_OK) return result;
    run_begin(s, 0);
    s->run.anchor = anchor;
    while (s->run.keyframe == NONE) if ((result = run_read(s)) != PACKAGER_OK) break;
    if (s->run.keyframe != NONE) *time = seconds_of(s->run.keyframe, s->picture.out);
    return result < 0 ? result : isnan(*time) ? PACKAGER_END : PACKAGER_OK;
}

/// The length by the size of the film and the bytes of a few seconds in its middle.
static packager_result guess_length(packager_session *s) {
    double time;
    packager_result result = time_at(s, s->source.outside.size / 2, NAN, &time);
    if (result < 0) return result;
    int64_t begin = avio_tell(s->reader->pb);
    double first = s->run.last_seen[0] == NONE ? 0 : seconds_of(s->run.last_seen[0], s->picture.out), last = first;
    while (result == PACKAGER_OK && last - first < 5 && avio_tell(s->reader->pb) - begin < (4 << 20)) {
        if ((result = run_read(s)) < 0) return result;
        if (s->run.last_seen[0] != NONE) last = seconds_of(s->run.last_seen[0], s->picture.out);
    }
    double bytes = avio_tell(s->reader->pb) - begin;
    double rate = last - first > 0.5 && bytes > 0 ? bytes / (last - first) : 250000;
    s->seconds = s->source.outside.size / rate;
    return PACKAGER_OK;
}

/// Without an index the times in the film must grow with its bytes, or else they are of no use.
static packager_result measure(packager_session *s) {
    double stated = stated_length(s), end, middle;
    packager_result result = look_at_end(s, &end);
    if (result < 0) return result;
    // Two recordings in one file: the end says less than half of it. The metadata or the middle tell.
    bool is_trusted = end > 0 && stated > 0 && fabs(end - stated) < stated * 0.1 + 2;
    if (!is_trusted && end > 0) {
        s->places.way = BY_SEARCH;
        result = time_at(s, s->source.outside.size / 2, NAN, &middle);
        if (result < 0) return result;
        // A film that broke off early can have no keyframe there
        is_trusted = result == PACKAGER_END || (middle > end * 0.15 && middle < end * (scan_must(s) ? 1 : 0.85));
    }
    if (is_trusted) {
        s->places.way = BY_SEARCH;
        s->seconds = end;
        s->has_exact_end = true;
        return PACKAGER_OK;
    }
    s->places.way = BY_SHARE;
    s->seconds = stated;
    return stated > 0 ? PACKAGER_OK : guess_length(s);
}

static double index_end(const AVStream *stream, const packager_session *s, const struct track *track, int64_t size,
                        bool *is_cut) {
    double end = 0;
    for (int i = avformat_index_get_entries_count(stream) - 1; i >= 0; i--) {
        const AVIndexEntry *entry = avformat_index_get_entry((AVStream *)stream, i);
        // An upload that broke off: the index promises more than there is
        if (entry->pos >= size || entry->pos + entry->size > size) { *is_cut = true; continue; }
        end = fmax(end, film_seconds(s, entry->timestamp, track));
        if (i < avformat_index_get_entries_count(stream) - 64) break;
    }
    return end;
}

/// Whether the index of the container covers the film. Also finds the length.
static packager_result look_at_index(packager_session *s) {
    if (scan_must(s)) return measure(s);
    AVStream *picture = picture_stream(s);
    bool is_matroska = av_match_name(s->reader->iformat->name, "matroska,webm");
    if (is_matroska) {      // its index is read with the first jump, and most often lies at the end
        const AVIndexEntry *first = avformat_index_get_entry(picture, 0);
        av_seek_frame(s->reader, s->picture.index, first ? first->timestamp : 0, AVSEEK_FLAG_BACKWARD);
        if (source_is_cancelled(&s->source)) return fail(s, s->source.failure, "stopped in the index");
    }
    bool is_cut = false;
    int64_t size = s->source.outside.size;
    int count = avformat_index_get_entries_count(picture);
    double end = index_end(picture, s, &s->picture, size, &is_cut);
    double length = s->reader->duration > 0 && s->reader->duration_estimation_method != AVFMT_DURATION_FROM_BITRATE
        ? s->reader->duration / (double)AV_TIME_BASE : 0;
    bool lists_all = av_match_name(s->reader->iformat->name, "mov,avi");
    if (count > 0 && lists_all) {
        end += s->frame;
        // In AVI the index of plain sound counts bytes
        if (s->sound.index >= 0 && !av_match_name(s->reader->iformat->name, "avi")) {
            double sound = index_end(s->reader->streams[s->sound.index], s, &s->sound, size, &is_cut);
            if (sound > end + 0.5) end = sound;
        }
        // The samples count, not what the header says about them. In a film of fragments the index is only its start.
        if (is_cut || length <= 0 || end > length * 0.9) {
            s->places.way = BY_INDEX;
            s->seconds = end;
            return PACKAGER_OK;
        }
    } else if (count > 1 && length > 0 && (is_cut || length - end < fmax(30, length * 0.1))) {
        s->places.way = BY_INDEX;
        s->seconds = is_cut ? end + s->frame : fmax(length, end + s->frame);
        return PACKAGER_OK;
    }
    if (scan_knows(s)) return measure(s);
    s->places.way = BY_READER;
    double estimate = s->reader->duration > 0 ? s->reader->duration / (double)AV_TIME_BASE : 0;     // by its size
    s->seconds = length > 0 ? length : stated_length(s) > 0 ? stated_length(s) : fmax(estimate, end + s->frame);
    return PACKAGER_OK;
}

// ---- Going to a place -----------------------------------------------------------------------------------

static void remember(struct places *places, int64_t byte, double time) {
    int at = 0;
    while (at < places->mark_count && places->marks[at].byte < byte) at++;
    if (at < places->mark_count && places->marks[at].byte == byte) { places->marks[at].time = time; return; }
    int most = sizeof places->marks / sizeof *places->marks;
    if (places->mark_count == most) return;
    memmove(places->marks + at + 1, places->marks + at, (places->mark_count - at) * sizeof *places->marks);
    places->marks[at] = (struct mark){byte, time};
    places->mark_count++;
}

/// Ends at a keyframe at or before `time`. - Parameter is_rough: any keyframe near it will do.
static packager_result search(packager_session *s, double time, double tolerance, bool is_rough) {
    struct places *places = &s->places;
    double margin = places->keyframe_distance > 0 ? places->keyframe_distance + 0.5 : 1.5;
    for (int round = 0; round < 12; round++) {
        struct mark low = {0, 0}, high = {s->source.outside.size, s->seconds};
        for (int i = 0; i < places->mark_count; i++) {
            struct mark mark = places->marks[i];
            if (mark.time <= time + tolerance && mark.time >= low.time) low = mark;
            if (mark.time > time + tolerance && mark.byte > low.byte && mark.time < high.time) high = mark;
        }
        double aim = is_rough ? time : time - margin;
        int64_t byte = low.byte;
        // After many attempts, or when it is close, reading on from a known place is the sure way
        if (aim > low.time && high.time > low.time && high.byte > low.byte && round < 9)
            byte += (int64_t)((aim - low.time) / (high.time - low.time) * (high.byte - low.byte));
        double found;
        packager_result result = time_at(s, byte, NAN, &found);
        if (result < 0) return result;
        if (result == PACKAGER_END) {       // no keyframe behind this byte
            if (byte == 0) return fail(s, PACKAGER_BROKEN, "no keyframe in the film");
            remember(places, byte, s->seconds + 1);
            is_rough = false;               // the last keyframe is before the place
        } else {
            remember(places, byte, found);
            double early = time - found;
            if (is_rough || byte == 0) return PACKAGER_OK;
            if (early >= -tolerance && (early < fmax(4, 2 * margin) || round > 4 || byte == low.byte)) return PACKAGER_OK;
        }
        if (result == PACKAGER_END || found > time + tolerance) margin = FFMIN(margin * 2, 60);
    }
    return time_at(s, 0, NAN, &(double){0});
}

/// Where pictures are rare, the sound that belongs to them can lie far before them in the file. Then a jump to the
/// picture misses it.
static packager_result look_for_sound(packager_session *s, double time, bool *is_deaf) {
    *is_deaf = false;
    if (s->sound.index < 0) return PACKAGER_OK;
    packager_result result = PACKAGER_OK;
    const struct queue *pictures = s->converts_picture ? &s->run.coded : &s->pictures;
    while (result == PACKAGER_OK && !s->sounds.count && pictures->count) {
        double ahead = seconds_of(queue_at(pictures, pictures->count - 1)->place, s->picture.out) - time;
        if (ahead > 6 || pictures->bytes > (8 << 20)) return PACKAGER_OK;     // a part without sound
        result = run_read(s);
    }
    if (result < 0 || !s->sounds.count) return FFMIN(result, PACKAGER_OK);
    *is_deaf = seconds_of(queue_at(&s->sounds, 0)->place, s->sound.out) > time + 1;
    return PACKAGER_OK;
}

static packager_result go(packager_session *s, double time, double tolerance, bool is_rough) {
    struct places *places = &s->places;
    packager_result result;
    if (places->way == BY_SEARCH) {
        result = search(s, time, tolerance, is_rough);
    } else if (places->way == BY_SHARE) {
        double share = s->seconds > 0 ? av_clipd(time / s->seconds, 0, 1) : 0, found;
        int64_t byte = (int64_t)(share * s->source.outside.size);
        result = time_at(s, byte, time, &found);
        // Behind the last keyframe
        for (int64_t back = s->source.outside.size / 256 + 1; result == PACKAGER_END && byte > 0; back *= 2) {
            byte = FFMAX(0, byte - back);
            result = time_at(s, byte, time, &found);
        }
    } else {
        double earlier = 0;
        for (int round = 0;; round++) {
            double wanted = fmax(0, time - earlier) + tolerance;
            int64_t target = llrint((wanted + seconds_of(s->picture.origin, s->picture.out)) / av_q2d(s->picture.in));
            int error = av_seek_frame(s->reader, s->picture.index, target, AVSEEK_FLAG_BACKWARD);
            if (error < 0 && !source_is_cancelled(&s->source))      // before the first keyframe
                error = avformat_seek_file(s->reader, s->picture.index, INT64_MIN, target, INT64_MAX, 0);
            if (source_is_cancelled(&s->source)) return fail(s, s->source.failure, "stopped while jumping");
            if (error < 0) return fail_av(s, error, PACKAGER_BROKEN, "the reader cannot jump");
            run_begin(s, is_rough ? 0 : time);
            result = PACKAGER_OK;
            while (result == PACKAGER_OK && s->run.keyframe == NONE) result = run_read(s);
            if (result < 0 || is_rough) break;
            bool is_late = s->run.keyframe == NONE || seconds_of(s->run.keyframe, s->picture.out) > time + tolerance;
            bool is_deaf = false;
            if (!is_late && round < 2 && (result = look_for_sound(s, time, &is_deaf)) < 0) return result;
            if (!is_late && !is_deaf) break;
            if (is_late && (earlier >= time || round == 4)) {
                // Before the first keyframe of the film there may be sound
                if ((result = tracks_reopen(s)) != PACKAGER_OK) return result;
                run_begin(s, time);
                while (result == PACKAGER_OK && s->run.keyframe == NONE) result = run_read(s);
                break;
            }
            earlier = earlier ? earlier * 4 : 3;
        }
    }
    if (result < 0) return result;
    if (s->run.keyframe == NONE) return fail(s, PACKAGER_BROKEN, "no keyframe from %.1f s on", time);
    return PACKAGER_OK;
}

packager_result places_go(packager_session *s, int piece) {
    double time = s->places.starts[piece].time;
    packager_result result = go(s, time, places_tolerance(s, piece), false);
    if (result != PACKAGER_OK) return result;
    s->run.next = piece;
    return PACKAGER_OK;
}

// ---- Pieces ---------------------------------------------------------------------------------------------

static bool add_start(struct places *places, double time, bool has_keyframe) {
    if (places->count == places->room) {
        int room = places->room ? places->room * 2 : 256;
        struct start *starts = realloc(places->starts, room * sizeof *starts);
        if (!starts) return false;
        places->starts = starts;
        places->room = room;
    }
    places->starts[places->count++] = (struct start){time, has_keyframe};
    return true;
}

/// Divides what lies between the last start and `end`, without adding `end` itself.
static bool divide(struct places *places, double end, double piece) {
    double begin = places->starts[places->count - 1].time;
    int parts = (int)((end - begin) / piece + 0.01);
    for (int i = 1; i < parts; i++) if (!add_start(places, begin + (end - begin) * i / parts, false)) return false;
    return true;
}

static bool lay_out_by_index(packager_session *s, double shown, double piece) {
    struct places *places = &s->places;
    AVStream *picture = picture_stream(s);
    int count = avformat_index_get_entries_count(picture);
    // What the index calls the time of the shown keyframe
    double delta = 0, nearest = 1;
    for (int i = 0; i < count; i++) {
        const AVIndexEntry *entry = avformat_index_get_entry(picture, i);
        double off = shown - film_seconds(s, entry->timestamp, &s->picture);
        if (entry->flags & AVINDEX_KEYFRAME && fabs(off) < fabs(nearest)) nearest = delta = off;
    }
    bool has_shown = shown < 0.05;      // the film is played from its beginning
    for (int i = 0; i < count; i++) {
        const AVIndexEntry *entry = avformat_index_get_entry(picture, i);
        double time = film_seconds(s, entry->timestamp, &s->picture) + delta;
        if (!(entry->flags & AVINDEX_KEYFRAME) || !(time > -0.05) || time >= s->seconds) continue;
        bool is_shown = !has_shown && time > shown - 0.001;
        double gap = time - places->starts[places->count - 1].time;
        if (time < 0.05) { places->starts[0].has_keyframe = true; continue; }
        if (is_shown && gap < piece * 0.75 && places->count > 1) {
            places->count--;        // the start of playing is more important than the one just before
            gap = time - places->starts[places->count - 1].time;
        }
        if (gap < piece * 0.75 && !is_shown) continue;
        if (gap >= piece * 2 && !divide(places, time, piece)) return false;
        if (is_shown) { has_shown = true; places->first = places->count; }
        if (!add_start(places, time, true)) return false;
    }
    return divide(places, s->seconds, piece);
}

static bool lay_out_evenly(packager_session *s, double shown, double piece) {
    struct places *places = &s->places;
    if (shown > 0.05) {
        int before = (int)(shown / piece - 0.5);
        for (int i = before; i > 0; i--) if (!add_start(places, shown - i * piece, false)) return false;
        places->first = places->count;
        if (!add_start(places, shown, false)) return false;
    }
    // The first piece of a converted film is shorter: the sooner it is done, the sooner there is a picture. With the
    // next one it is still a little more than what a player needs for its start.
    double from = shown;
    if (s->converts_picture && shown + piece * 1.05 < s->seconds) {
        from = shown + piece * 0.55;
        if (!add_start(places, from, false)) return false;
    }
    for (int i = 1; from + i * piece < s->seconds - piece / 2; i++)
        if (!add_start(places, from + i * piece, false)) return false;
    return true;
}

packager_result places_find(packager_session *s) {
    double piece = s->options.piece_seconds > 0 ? av_clipd(s->options.piece_seconds, 0.5, 30) : 2;
    packager_result result = look_at_index(s);
    if (result == PACKAGER_OK) result = tracks_add_late_sound(s);
    if (result != PACKAGER_OK) return result;
    if (!(s->seconds > 0)) s->seconds = piece;
    s->seconds = fmin(s->seconds, MOST_SECONDS);

    double wanted = av_clipd(isfinite(s->options.start) ? s->options.start : 0, 0, s->seconds * 0.98);
    result = go(s, wanted, FFMIN(0.02, s->frame / 2), true);
    // A place without keyframes behind it, for example at the end of a damaged film
    if (result == PACKAGER_BROKEN && wanted > 0) result = go(s, 0, 0.02, true);
    if (result != PACKAGER_OK) return result;
    double shown = fmax(0, seconds_of(s->run.keyframe, s->picture.out));
    if (shown >= s->seconds) s->seconds = shown + piece;

    // The first piece is the one that is shown first, whatever lies before its first picture
    bool is_done = add_start(&s->places, 0, false)
        // Converted pieces have keyframes of their own
        && (s->places.way == BY_INDEX && !s->converts_picture ? lay_out_by_index(s, shown, piece) : lay_out_evenly(s, shown, piece));
    if (!is_done) return fail(s, PACKAGER_NO_MEMORY, "no memory for the list of pieces");
    s->run.next = s->places.first;
    // It was read before anybody knew where the piece begins
    s->run.from = s->sound.index >= 0 ? units_of(s->places.starts[s->places.first].time, s->sound.out) : 0;
    return PACKAGER_OK;
}
