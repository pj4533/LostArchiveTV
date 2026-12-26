// Fills what a piece lacks. AVPlayer waits for a long time, or ends, where a piece has only pictures or only sound,
// and in many films one of the two begins later or ends earlier than the other.
#include "internal.h"

#include <libavutil/intreadwrite.h>
#include <libavutil/opt.h>

#define MOST_SECONDS 90
/// Sound that is early is noticed sooner than sound that is late. Only packets of more than twice this length are ever later than that.
#define MOST_EARLY_SECONDS 0.032
/// So many packets have to agree that the sound is not where it belongs.
#define LOOKS 4

// ---- Silent sound ---------------------------------------------------------------------------------------

struct bits { uint8_t data[256]; int count; };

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
///
/// In HE-AAC each element is followed by what is needed for the upper half of its sound. It consists of zeros here, which mean "no
/// loudness" and "as before", and of more of them than any film needs. Without it Apple's decoder now and then loses a block where
/// silence and sound meet, and everything behind it comes 43 ms early.
static AVPacket *silent_aac(const AVCodecParameters *sound, bool has_upper_half) {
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
        if (has_upper_half && kind != LOW) {
            enum { FILL = 6, UPPER_HALF = 13, BYTES = 30 };
            put(&bits, FILL, 3);
            put(&bits, 15, 4);
            put(&bits, BYTES - 14, 8);
            put(&bits, UPPER_HALF, 4);
            bits.count += BYTES * 8 - 4;
        }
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

/// The beginning of the first packet from this moment on. When nothing is missing in a film, all its packets begin on this grid,
/// and so do those after a hole, moved by less than a packet. So pieces fit together, whatever the order in which they are made.
static int64_t on_grid(const packager_session *s, int64_t time, int64_t length) {
    int64_t first = s->converts_sound || s->sound_phase == NONE ? 0 : s->sound_phase + s->sound_is_early_by;
    int64_t past = (time - first) % length;
    return past > 0 ? time - past + length : time - past;
}

/// By how much the sound from this packet on would be early if it were played at `at`. In recordings of broadcasts the times of
/// single packets are off. Only what stays is a hole, or sound that is there twice.
static int64_t distance(const packager_session *s, int index, int64_t at) {
    int64_t least = 0;
    for (int i = 0; i < LOOKS; i++) {
        const struct entry *entry = queue_at(&s->sounds, index + i);
        if (!entry) break;
        int64_t off = entry->packet->pts - at;
        if (i && (off > 0) != (least > 0)) return 0;
        if (!i || llabs(off) < llabs(least)) least = off;
        at += entry->packet->duration;
    }
    return least;
}

static packager_result put_silence(packager_session *s, int index, int64_t time, int64_t length) {
    AVPacket *packet = av_packet_clone(s->silence);
    if (!packet) return fail(s, PACKAGER_NO_MEMORY, "no memory for silence");
    packet->pts = packet->dts = time;
    packet->duration = length;
    packet->time_base = s->sound.out;
    packet->stream_index = 1;
    packet->flags = AV_PKT_FLAG_KEY;
    return queue_put(&s->sounds, index, packet, time) == PACKAGER_OK ? PACKAGER_OK : fail(s, PACKAGER_NO_MEMORY, "no memory for silence");
}

/// Lays the first `count` sounds one right after the other, with silence where there is none.
///
/// AVPlayer plays packets like that in any case, whatever their times say. What was left of a hole would make all sound behind it
/// come early, and the next hole still more, up to the next jump. So nothing is left: the sound itself is moved by less than a
/// packet, and the next hole gets a packet more or less of silence, so that the errors do not add up.
static packager_result fill_sound(packager_session *s, double begin, double end, int *count) {
    int64_t block = block_of(s), from = units_of(begin, s->sound.out), limit = units_of(end, s->sound.out), *at = &s->run.sound_at;
    int64_t early = FFMIN(block / 2, (int64_t)(MOST_EARLY_SECONDS * s->sound.out.den)), late = block - early, slack = block / 16;
    // Damaged times can make a piece hours long
    bool can_fill = end - begin <= MOST_SECONDS && !s->has_no_silence;
    for (int i = 0;; i++) {
        // The first one behind the piece says where the silence in front of it ends
        struct entry *next = queue_at(&s->sounds, i);
        bool is_here = i < *count;
        if (*at == NONE) {
            *at = on_grid(s, from, block);
            // The player leaves out sound before the first packet that it gets after a jump, and some of the next, so the packets
            // begin at once
            int64_t first = next ? on_grid(s, next->packet->pts - early, FFMAX(1, FFMIN(block, next->packet->duration))) : *at;
            if (first < *at || (next && !can_fill)) *at = first;
        }
        int64_t off = next ? distance(s, i, *at) : limit - *at;
        if (next && off < -late - slack) {
            if (!is_here) break;
            queue_remove(&s->sounds, i--);
            --*count;
            continue;
        }
        if (next) off = off > early + slack ? off - early : 0;
        for (int64_t missing = off > 0 ? (off + block - 1) / block : 0; missing > 0 && (is_here || *at < limit); missing--) {
            if (can_fill && !s->silence) {
                s->silence = s->sound.output->codec_id == AV_CODEC_ID_AAC ? silent_aac(s->sound.output, s->sound_is_early_by > AAC_IS_EARLY_BY) : silent_ac3(s->sound.output);
                can_fill = s->silence;
                s->has_no_silence = !can_fill;
            }
            if (!can_fill) { *at += missing * block; break; }
            packager_result result = put_silence(s, i, *at, block);
            if (result != PACKAGER_OK) return result;
            *at += block;
            ++*count;
            i++;
        }
        if (!is_here) break;
        AVPacket *packet = queue_at(&s->sounds, i)->packet;
        packet->pts = packet->dts = *at;
        *at += packet->duration;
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
