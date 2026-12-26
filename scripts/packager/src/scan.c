#include "scan.h"

#include <libavutil/avstring.h>
#include <libavutil/intreadwrite.h>

#define WINDOW 65536
/// Clusters of a Matroska film can be this large.
#define MOST_SCANNED (12 << 20)

static bool is_container(const packager_session *s, const char *names) {
    return av_match_name(s->reader->iformat->name, names);
}

bool scan_must(const packager_session *s) {
    // FFmpeg's search in RealMedia only accepts keyframes with a certain number, which many films do not have
    return is_container(s, "rm");
}

bool scan_knows(const packager_session *s) {
    // These find their way from any byte by themselves
    return scan_must(s) || is_container(s, "mpegts,mpeg,mpegvideo,h264,hevc,m4v") || is_container(s, "flv") || is_container(s, "matroska,webm");
}

/// Three Flash tags in a row, each of which states its size before and after its data.
static bool is_flash_tag(const uint8_t *data, int count) {
    int at = 0;
    for (int tag = 0; tag < 3; tag++) {
        if (at + 15 > count) return tag > 0;        // the window ends; one whole tag must do
        if (data[at] != 8 && data[at] != 9 && data[at] != 18) return false;
        if (AV_RB24(data + at + 8)) return false;
        int size = AV_RB24(data + at + 1);
        if (at + 15 + size > count) return tag > 0;
        if (AV_RB32(data + at + 11 + size) != (uint32_t)size + 11) return false;
        at += 15 + size;
        if (at == count) return true;
    }
    return true;
}

/// A number whose first byte says how long it is. Returns its length, or 0.
static int read_size(const uint8_t *data, int count, uint64_t *size) {
    if (count < 1 || !data[0]) return 0;
    int length = 8 - av_log2(data[0]);
    if (length > count) return 0;
    *size = data[0] & (0xff >> length);
    for (int i = 1; i < length; i++) *size = *size << 8 | data[i];
    return length;
}

/// A Matroska cluster, which begins with its time.
static bool is_cluster(const uint8_t *data, int count, int64_t *time) {
    uint64_t size;
    if (count < 32 || AV_RB32(data) != 0x1F43B675) return false;
    int at = 4, length = read_size(data + at, count - at, &size);
    if (!length) return false;
    at += length;
    for (int i = 0; i < 4 && at < 20; i++) {        // a checksum, a position or the size of the last one may come first
        int identifier = data[at++];
        length = read_size(data + at, count - at, &size);
        if (!length || size > 8 || at + length + (int)size > count) return false;
        at += length;
        if (identifier == 0xE7) {
            *time = 0;
            for (uint64_t k = 0; k < size; k++) *time = (int64_t)((uint64_t)*time << 8 | data[at + k]);
            return *time >= 0 && *time < INT64_MAX / 4;
        }
        at += (int)size;
    }
    return false;
}

/// The first beginning from `byte` on, or -1.
static int64_t find(packager_session *s, int64_t byte, bool is_flash, int64_t *time) {
    // A tag is recognised by the ones after it, so more than the window is read
    int room = is_flash ? 8 * WINDOW : 2 * WINDOW, held = 0;
    int64_t found = -1, begin = byte;
    uint8_t *data = av_malloc(room);
    if (!data) { s->source.failure = PACKAGER_NO_MEMORY; return -1; }
    while (found < 0 && begin - byte < MOST_SCANNED) {
        // In steps, so that a beginning close by needs few bytes
        int got = source_peek(&s->source, begin + held, data + held, FFMIN(WINDOW, room - held));
        if (s->source.failure != PACKAGER_OK) break;
        held += got;
        bool is_end = got == 0;
        int checked = 0;
        for (; checked + (is_end ? 16 : 32) <= held && found < 0; checked++) {
            const uint8_t *at = data + checked;
            if (is_flash) {
                if (at[0] != 8 && at[0] != 9 && at[0] != 18) continue;
                int size = AV_RB24(at + 1);
                // Its end lies further on: read more before judging, if there is room for it
                if (!AV_RB24(at + 8) && !is_end && checked + 15 + size > held && 15 + size < room / 2) break;
                if (is_flash_tag(at, held - checked)) found = begin + checked;
            } else if (at[0] == 0x1F && is_cluster(at, held - checked, time)) {
                found = begin + checked;
            }
        }
        if (is_end) break;
        if (checked > 0) {
            memmove(data, data + checked, held - checked);
            begin += checked;
            held -= checked;
        } else if (held == room) {
            memmove(data, data + 1, --held);
            begin++;
        }
    }
    av_free(data);
    return found;
}

packager_result scan_go(packager_session *s, int64_t byte) {
    AVFormatContext *reader = s->reader;
    bool is_flash = is_container(s, "flv"), is_matroska = is_container(s, "matroska,webm");
    int64_t time = 0, found = byte;
    if (is_flash || is_matroska) {
        found = find(s, byte, is_flash, &time);
        if (s->source.failure != PACKAGER_OK) return fail(s, s->source.failure, "stopped while searching");
        if (found < 0) return PACKAGER_END;
    }
    int error;
    if (is_matroska) {
        // The reader goes to places in its index only, so this becomes one
        AVStream *picture = reader->streams[s->picture.index];
        error = av_add_index_entry(picture, found, time, 0, 0, AVINDEX_KEYFRAME);
        if (error >= 0) error = av_seek_frame(reader, s->picture.index, time, AVSEEK_FLAG_BACKWARD);
    } else {
        error = av_seek_frame(reader, -1, found, AVSEEK_FLAG_BYTE);
    }
    if (source_is_cancelled(&s->source)) return fail(s, s->source.failure, "stopped while searching");
    return error < 0 ? fail_av(s, error, PACKAGER_BROKEN, "the reader cannot go to a byte") : PACKAGER_OK;
}
