// Packets that wait for their piece.
#include "internal.h"

#include <stdlib.h>
#include <string.h>

struct entry *queue_at(const struct queue *queue, int index) {
    return index >= 0 && index < queue->count ? &queue->entries[queue->first + index] : NULL;
}

packager_result queue_add(struct queue *queue, AVPacket *packet, int64_t place) {
    if (queue->bytes + packet->size > MOST_PIECE_BYTES) { av_packet_free(&packet); return PACKAGER_NO_MEMORY; }
    if (queue->first + queue->count == queue->room) {
        if (queue->first > queue->room / 2) {
            memmove(queue->entries, queue->entries + queue->first, queue->count * sizeof *queue->entries);
            queue->first = 0;
        } else {
            int room = queue->room ? queue->room * 2 : 64;
            struct entry *entries = realloc(queue->entries, room * sizeof *entries);
            if (!entries) { av_packet_free(&packet); return PACKAGER_NO_MEMORY; }
            queue->entries = entries;
            queue->room = room;
        }
    }
    queue->entries[queue->first + queue->count++] = (struct entry){packet, place};
    queue->bytes += packet->size;
    return PACKAGER_OK;
}

packager_result queue_put(struct queue *queue, int index, AVPacket *packet, int64_t place) {
    packager_result result = queue_add(queue, packet, place);
    if (result != PACKAGER_OK) return result;
    struct entry *entries = queue->entries + queue->first, added = entries[queue->count - 1];
    memmove(entries + index + 1, entries + index, (queue->count - 1 - index) * sizeof *entries);
    entries[index] = added;
    return PACKAGER_OK;
}

void queue_remove(struct queue *queue, int index) {
    struct entry *entry = queue_at(queue, index);
    if (!entry) return;
    queue->bytes -= entry->packet->size;
    av_packet_free(&entry->packet);
    memmove(entry, entry + 1, (--queue->count - index) * sizeof *entry);
}

double queue_last(const struct queue *queue, AVRational unit) {
    const struct entry *last = queue_at(queue, queue->count - 1);
    return last ? seconds_of(last->place, unit) : -INFINITY;
}

AVPacket *queue_take(struct queue *queue) {
    if (!queue->count) return NULL;
    AVPacket *packet = queue->entries[queue->first++].packet;
    if (--queue->count == 0) queue->first = 0;
    queue->bytes -= packet->size;
    return packet;
}

void queue_clear(struct queue *queue) {
    for (AVPacket *packet; (packet = queue_take(queue));) av_packet_free(&packet);
}

void queue_free(struct queue *queue) {
    queue_clear(queue);
    free(queue->entries);
    *queue = (struct queue){0};
}
