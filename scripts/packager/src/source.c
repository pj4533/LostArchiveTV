// The bytes of the film, for FFmpeg's readers and for our own search.
#include "internal.h"

#include <libavutil/mem.h>

#define BUFFER_BYTES 32768

bool source_is_cancelled(struct source *source) {
    if (source->failure == PACKAGER_OK && source->outside.is_cancelled
        && source->outside.is_cancelled(source->outside.context))
        source->failure = PACKAGER_CANCELLED;
    return source->failure != PACKAGER_OK;
}

static int read_outside(struct source *source, int64_t offset, uint8_t *buffer, int count) {
    if (source_is_cancelled(source)) return -1;
    if (offset < 0 || offset >= source->outside.size || count <= 0) return 0;
    if (count > source->outside.size - offset) count = (int)(source->outside.size - offset);
    int got = source->outside.read(source->outside.context, offset, buffer, count);
    if (got > count) got = PACKAGER_NEEDS_BYTES;
    if (got < 0) source->failure = got == PACKAGER_CANCELLED ? PACKAGER_CANCELLED : PACKAGER_NEEDS_BYTES;
    return got;
}

static int read_for_reader(void *opaque, uint8_t *buffer, int count) {
    struct source *source = opaque;
    int got = read_outside(source, source->position, buffer, count);
    if (got < 0) return AVERROR_EXIT;
    if (got == 0) return AVERROR_EOF;
    source->position += got;
    return got;
}

static int64_t seek_for_reader(void *opaque, int64_t offset, int whence) {
    struct source *source = opaque;
    if (whence & AVSEEK_SIZE) return source->outside.size;
    switch (whence & ~AVSEEK_FORCE) {
        case SEEK_SET: break;
        case SEEK_CUR: if (av_sat_add64(offset, source->position) == INT64_MAX) return AVERROR(EINVAL);
            offset += source->position; break;
        case SEEK_END: if (av_sat_add64(offset, source->outside.size) == INT64_MAX) return AVERROR(EINVAL);
            offset += source->outside.size; break;
        default: return AVERROR(EINVAL);
    }
    if (offset < 0) return AVERROR(EINVAL);
    source->position = offset;
    return offset;
}

int source_peek(struct source *source, int64_t offset, uint8_t *buffer, int count) {
    int done = 0;
    while (done < count) {
        int got = read_outside(source, offset + done, buffer + done, count - done);
        if (got <= 0) break;
        done += got;
    }
    return done;
}

packager_result source_open(struct source *source, const packager_source *outside) {
    source->outside = *outside;
    source->position = 0;
    source->failure = PACKAGER_OK;
    uint8_t *buffer = av_malloc(BUFFER_BYTES);
    if (!buffer) return PACKAGER_NO_MEMORY;
    source->io = avio_alloc_context(buffer, BUFFER_BYTES, 0, source, read_for_reader, NULL, seek_for_reader);
    if (!source->io) { av_free(buffer); return PACKAGER_NO_MEMORY; }
    return PACKAGER_OK;
}

void source_close(struct source *source) {
    if (!source->io) return;
    av_freep(&source->io->buffer);
    avio_context_free(&source->io);
}
