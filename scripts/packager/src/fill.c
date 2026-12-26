// Fills what a piece lacks. AVPlayer waits for a long time, or ends, where a piece has only pictures or only sound,
// and in many films one of the two begins later or ends earlier than the other.
#include "internal.h"

#include <libavutil/intreadwrite.h>
#include <libavutil/opt.h>

#define MOST_SECONDS 90

// ---- Silent sound ---------------------------------------------------------------------------------------

struct bits { uint8_t data[64]; int count; };

static void put(struct bits *bits, unsigned value, int count) {
    for (int i = count - 1; i >= 0; i--, bits->count++)
        if (value >> i & 1) bits->data[bits->count / 8] |= 0x80 >> bits->count % 8;
}

/// The arrangement of speakers by the header of AAC. Zero when it is described in another way.
static int speakers_of(const AVCodecParameters *sound) {
    if (sound->extradata_size < 2) return 0;
    uint8_t data[8] = {0};
    memcpy(data, sound->extradata, FFMIN(sound->extradata_size, 8));
    uint64_t header = AV_RB64(data);
    int at = 5;
    if (header >> 59 == 31) at += 6;
    at += (header >> (60 - at) & 15) == 15 ? 28 : 4;
    return header >> (60 - at) & 15;
}

/// A block of AAC in which all frequencies are zero.
static AVPacket *silent_aac(const AVCodecParameters *sound) {
    static const char *const elements[] = {"", "1", "2", "12", "121", "122", "122L", "1222L"};
    enum { ONE = 0, PAIR = 1, LOW = 3, END = 7 };
    int speakers = speakers_of(sound), counts[3] = {0};
    if (speakers < 1 || speakers > 7) return NULL;
    struct bits bits = {0};
    for (const char *element = elements[speakers]; *element; element++) {
        int kind = *element == '1' ? ONE : *element == '2' ? PAIR : LOW;
        put(&bits, kind, 3);
        put(&bits, counts[kind == LOW ? 2 : kind]++, 4);
        if (kind == PAIR) put(&bits, 0, 1);
        // Loudness, shape and content of one channel: nothing
        for (int i = 0; i < (kind == PAIR ? 2 : 1); i++) put(&bits, 0, 8 + 11 + 3);
    }
    put(&bits, END, 3);
    int size = (bits.count + 7) / 8;
    AVPacket *packet = av_packet_alloc();
    if (packet && av_new_packet(packet, size) < 0) av_packet_free(&packet);
    if (packet) memcpy(packet->data, bits.data, size);
    return packet;
}

/// AC-3 is too intricate to write by hand.
static AVPacket *silent_ac3(const AVCodecParameters *sound) {
    const AVCodec *codec = avcodec_find_encoder(sound->codec_id);
    AVCodecContext *encoder = codec ? avcodec_alloc_context3(codec) : NULL;
    AVFrame *frame = av_frame_alloc();
    AVPacket *packet = av_packet_alloc();
    bool is_done = false;
    if (encoder && frame && packet) {
        encoder->sample_rate = sound->sample_rate;
        encoder->sample_fmt = AV_SAMPLE_FMT_FLTP;
        encoder->time_base = (AVRational){1, sound->sample_rate};
        encoder->bit_rate = 64000 * FFMAX(1, sound->ch_layout.nb_channels);
        encoder->flags |= AV_CODEC_FLAG_BITEXACT;
        // Containers tell only the number of speakers. Which of them is of no importance for silence
        av_channel_layout_default(&encoder->ch_layout, FFMAX(1, sound->ch_layout.nb_channels));
        if (avcodec_open2(encoder, codec, NULL) >= 0) {
            frame->format = encoder->sample_fmt;
            frame->nb_samples = encoder->frame_size;
            frame->sample_rate = encoder->sample_rate;
            is_done = av_channel_layout_copy(&frame->ch_layout, &encoder->ch_layout) >= 0 && av_frame_get_buffer(frame, 0) >= 0
                && av_samples_set_silence(frame->extended_data, 0, frame->nb_samples, frame->ch_layout.nb_channels, frame->format) >= 0
                && avcodec_send_frame(encoder, frame) >= 0
                && avcodec_receive_packet(encoder, packet) >= 0;
        }
    }
    if (!is_done) av_packet_free(&packet);
    av_frame_free(&frame);
    avcodec_free_context(&encoder);
    return packet;
}

/// How long a packet lasts, in samples.
static int64_t block_of(const packager_session *s) {
    const AVCodecParameters *sound = s->sound.output;
    if (sound->codec_id != AV_CODEC_ID_AAC) return 1536;
    return sound->frame_size > 0 ? sound->frame_size : 1024;
}

/// Puts silence wherever the first `count` sounds leave the time of the piece without any.
static packager_result fill_sound(packager_session *s, double begin, double end, int *count) {
    int64_t block = block_of(s), time = units_of(begin, s->sound.out), limit = units_of(end, s->sound.out);
    // Damaged times can make a piece hours long
    if (end - begin > MOST_SECONDS) return PACKAGER_OK;
    for (int i = 0; i <= *count; i++) {
        const struct entry *next = i < *count ? queue_at(&s->sounds, i) : NULL;
        int64_t until = next ? FFMIN(next->packet->pts, limit) : limit;
        // Less is only imprecise. But the player leaves out sound before the first packet that it gets after a jump, and
        // some of the next, so there the packets begin at once
        bool is_hole = until - time > (i ? 3 * block : block);
        // One grid for the whole film, so that silence goes on from piece to piece. The converter has the same.
        if (is_hole) time = (time + block - 1) / block * block;
        for (; is_hole && (next ? time + block <= until : time < until); time += block, i++) {
            if (!s->silence) {
                if (s->has_no_silence) return PACKAGER_OK;
                s->silence = s->sound.output->codec_id == AV_CODEC_ID_AAC ? silent_aac(s->sound.output) : silent_ac3(s->sound.output);
                s->has_no_silence = !s->silence;
                if (!s->silence) return PACKAGER_OK;
            }
            AVPacket *packet = av_packet_clone(s->silence);
            if (!packet) return fail(s, PACKAGER_NO_MEMORY, "no memory for silence");
            packet->pts = packet->dts = time;
            packet->duration = block;
            packet->time_base = s->sound.out;
            packet->stream_index = 1;
            packet->flags = AV_PKT_FLAG_KEY;
            if (queue_put(&s->sounds, i, packet, time) != PACKAGER_OK) return fail(s, PACKAGER_NO_MEMORY, "no memory for silence");
            ++*count;
        }
        if (next) time = until + queue_at(&s->sounds, i)->packet->duration;
    }
    return PACKAGER_OK;
}

// ---- Still pictures -------------------------------------------------------------------------------------

/// Before the first picture of the film its first keyframe is shown.
static packager_result fill_pictures(packager_session *s, double begin, int *count) {
    const struct entry *first = queue_at(&s->pictures, 0);
    int64_t time = units_of(begin, s->picture.out);
    if (s->run.has_given_pictures || !first || !(first->packet->flags & AV_PKT_FLAG_KEY) || time >= first->packet->dts) return PACKAGER_OK;
    AVPacket *packet = av_packet_clone(first->packet);
    if (!packet) return fail(s, PACKAGER_NO_MEMORY, "no memory for a still picture");
    packet->pts = packet->dts = time;
    if (queue_put(&s->pictures, 0, packet, time) != PACKAGER_OK) return fail(s, PACKAGER_NO_MEMORY, "no memory for a still picture");
    *count = 1;
    return PACKAGER_OK;
}

packager_result fill_piece(packager_session *s, int piece, double shown_to, int *pictures, int *sounds) {
    double begin = s->places.starts[piece].time;
    // Also when the film breaks off here, whatever its length was said to be
    bool is_final = piece + 1 >= s->places.count
        || (s->run.has_ended && s->pictures.count == *pictures && s->sounds.count == *sounds);
    packager_result result = *pictures ? PACKAGER_OK : fill_pictures(s, begin, pictures);
    if (result != PACKAGER_OK || s->sound.index < 0) return result;
    // The last piece ends where its pictures do
    return fill_sound(s, begin, is_final ? fmax(begin, shown_to) : s->places.starts[piece + 1].time, sounds);
}
