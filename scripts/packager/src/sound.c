// Turns any sound into AAC. The blocks of the encoder lie on one grid for the whole film, so that pieces fit
// together no matter in which order they were made.
#include "internal.h"

#include <libavutil/channel_layout.h>
#include <libavutil/opt.h>
#include <libavutil/samplefmt.h>

#define BLOCK 1024
/// Each block needs the one before it, and the sound of a new encoder takes a moment to settle.
#define BLOCKS_BEFORE 4
/// What Apple's encoder takes: the samples of both channels in turn.
#define FORMAT AV_SAMPLE_FMT_S16
/// Times in containers are rough. Only a difference that somebody could notice is corrected.
#define NOTICEABLE_SECONDS 0.12
/// Less than this is no matter, even when it stays.
#define AUDIBLE_SECONDS 0.03
/// A longer hole is left as a hole.
#define MOST_SILENCE_SECONDS 20

int64_t sound_heard_at(const packager_session *s, int64_t time) {
    return time - s->sound_is_early_by;
}

static const int aac_rates[] = {96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350};

/// Up to 24 bits of a header, from this bit on. Zeros behind its end.
static uint32_t bits_of(const AVCodecParameters *sound, int from, int count) {
    uint32_t bits = 0;
    for (int i = from; i < from + count; i++) {
        int bit = i / 8 < sound->extradata_size ? sound->extradata[i / 8] >> (7 - i % 8) & 1 : 0;
        bits = bits << 1 | (uint32_t)bit;
    }
    return bits;
}

/// HE-AAC is slow AAC with a description of the upper half of the sound. Its header may say so, in front or behind. When it
/// does not, players find out from the packets, and count the silence of the encoder at the slow rate.
void sound_look_at(packager_session *s, const AVPacket *packet) {
    const AVCodecParameters *sound = s->sound.output;
    s->sound_is_early_by = 0;
    if (sound->codec_id != AV_CODEC_ID_AAC) return;
    s->sound_is_early_by = AAC_IS_EARLY_BY;
    if (s->converts_sound) return;
    uint32_t index = 15;
    if (sound->extradata_size >= 2) {
        enum { LOW = 2, SBR = 5, PS = 29, EXTENSION = 0x2B7 };
        uint32_t type = bits_of(sound, 0, 5);
        index = bits_of(sound, 5, 4);
        bool is_said = type == SBR || type == PS
            || (type == LOW && index < 13 && bits_of(sound, 16, 11) == EXTENSION && bits_of(sound, 27, 5) == SBR && bits_of(sound, 32, 1));
        if (is_said) { s->sound_is_early_by = HE_AAC_IS_EARLY_BY; return; }
    } else if (packet && packet->size > 2 && packet->data[0] == 0xFF && (packet->data[1] & 0xF0) == 0xF0) {
        index = packet->data[2] >> 2 & 15;
    }
    if (index < sizeof aac_rates / sizeof *aac_rates && aac_rates[index] * 2 == sound->sample_rate) s->sound_is_early_by *= 2;
}

static int output_rate(int rate) {
    static const int known[] = {48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000};
    for (size_t i = 0; i < sizeof known / sizeof *known; i++) if (known[i] == rate) return rate;
    return rate > 0 && rate < 44100 && rate % 11025 == 0 ? 44100 : 48000;
}

static packager_result open_encoder(packager_session *s, int rate, int channels) {
    struct converter *c = &s->converter;
    const AVCodec *codec = avcodec_find_encoder_by_name("aac_at");
    AVCodecContext *encoder = c->encoder = codec ? avcodec_alloc_context3(codec) : NULL;
    if (!encoder) return fail(s, PACKAGER_NO_MEMORY, "no memory for the sound encoder");
    encoder->sample_rate = rate;
    encoder->sample_fmt = FORMAT;
    encoder->time_base = (AVRational){1, rate};
    encoder->bit_rate = channels * FFMIN(80000, rate * 3);
    encoder->flags |= AV_CODEC_FLAG_GLOBAL_HEADER | AV_CODEC_FLAG_BITEXACT;
    encoder->thread_count = 1;
    av_channel_layout_default(&encoder->ch_layout, channels);
    int error = avcodec_open2(encoder, codec, NULL);
    if (error < 0) return fail_av(s, error, PACKAGER_NOT_THIS_WAY, "the sound encoder cannot be opened");
    c->padding = encoder->initial_padding;
    return PACKAGER_OK;
}

packager_result sound_open(packager_session *s, const AVStream *stream) {
    struct converter *c = &s->converter;
    const AVCodecParameters *input = stream->codecpar;
    const AVCodec *codec = avcodec_find_decoder(input->codec_id);
    if (!codec) return fail(s, PACKAGER_NOT_THIS_WAY, "no decoder for %s", avcodec_get_name(input->codec_id));
    c->decoder = avcodec_alloc_context3(codec);
    c->frame = av_frame_alloc();
    c->block = av_frame_alloc();
    if (!c->decoder || !c->frame || !c->block || avcodec_parameters_to_context(c->decoder, input) < 0)
        return fail(s, PACKAGER_NO_MEMORY, "no memory for the sound decoder");

    int rate = output_rate(input->sample_rate), channels = FFMIN(2, input->ch_layout.nb_channels);
    c->decoder->pkt_timebase = (AVRational){1, rate};
    c->decoder->thread_count = 1;
    int error = avcodec_open2(c->decoder, codec, NULL);
    if (error < 0) return fail_av(s, error, PACKAGER_NOT_THIS_WAY, "the sound decoder cannot be opened");
    packager_result result = open_encoder(s, rate, channels);
    if (result != PACKAGER_OK) return result;

    c->waiting = av_audio_fifo_alloc(FORMAT, channels, rate);
    c->block->format = FORMAT;
    c->block->nb_samples = BLOCK;
    c->block->sample_rate = rate;
    s->sound.output = avcodec_parameters_alloc();
    if (!c->waiting || !s->sound.output || av_channel_layout_copy(&c->block->ch_layout, &c->encoder->ch_layout) < 0
        || av_frame_get_buffer(c->block, 0) < 0 || avcodec_parameters_from_context(s->sound.output, c->encoder) < 0)
        return fail(s, PACKAGER_NO_MEMORY, "no memory for the sound");
    return PACKAGER_OK;
}

void sound_close(struct converter *c) {
    avcodec_free_context(&c->decoder);
    avcodec_free_context(&c->encoder);
    swr_free(&c->resampler);
    av_channel_layout_uninit(&c->resampler_layout);
    if (c->waiting) av_audio_fifo_free(c->waiting);
    av_frame_free(&c->frame);
    av_frame_free(&c->block);
    *c = (struct converter){0};
}

/// What comes out of the encoder next begins at this block of the grid. Its first packets are later than what it is
/// given by the silence that it adds, which is not a whole number of blocks. The player undoes that.
static void set_position(packager_session *s, int64_t block) {
    struct converter *c = &s->converter;
    c->next_packet = block * BLOCK;
    c->position = c->next_packet + c->padding - AAC_IS_EARLY_BY;
}

void sound_begin(packager_session *s, double from) {
    struct converter *c = &s->converter;
    avcodec_flush_buffers(c->decoder);
    swr_free(&c->resampler);
    av_audio_fifo_reset(c->waiting);
    // After its end an encoder stays at its end, and a new one is opened with the first sound
    if (c->has_finished) avcodec_free_context(&c->encoder);
    else if (c->encoder) avcodec_flush_buffers(c->encoder);
    c->has_finished = c->is_placed = false;
    c->strays = 0;
    set_position(s, (int64_t)ceil(from * s->sound.out.den / BLOCK - 1e-6) - BLOCKS_BEFORE);
}

static packager_result take_packets(packager_session *s) {
    for (;;) {
        AVPacket *packet = av_packet_alloc();
        if (!packet) return fail(s, PACKAGER_NO_MEMORY, "no memory for a sound");
        if (avcodec_receive_packet(s->converter.encoder, packet) < 0) { av_packet_free(&packet); return PACKAGER_OK; }
        // Counted here, because FFmpeg's own times are wrong after a flush
        packet->pts = s->converter.next_packet;
        s->converter.next_packet += BLOCK;
        if (packet->pts < s->run.from) { av_packet_free(&packet); continue; }
        av_packet_free_side_data(packet);
        packet->dts = packet->pts;
        packet->duration = BLOCK;
        packet->time_base = s->sound.out;
        packet->stream_index = 1;
        if (queue_add(&s->sounds, packet, packet->pts) != PACKAGER_OK)
            return fail(s, PACKAGER_NO_MEMORY, "too many sounds for one piece");
    }
}

/// - Parameter all: also what is less than a block, at the end of the film.
static packager_result encode(packager_session *s, bool all) {
    struct converter *c = &s->converter;
    if (!c->encoder) {
        packager_result result = open_encoder(s, s->sound.out.den, c->block->ch_layout.nb_channels);
        if (result != PACKAGER_OK) return result;
    }
    int waiting;
    while ((waiting = av_audio_fifo_size(c->waiting)) >= BLOCK || (all && waiting > 0)) {
        if (av_frame_make_writable(c->block) < 0) return fail(s, PACKAGER_NO_MEMORY, "no memory for a sound");
        int count = av_audio_fifo_read(c->waiting, (void **)c->block->extended_data, FFMIN(waiting, BLOCK));
        if (count <= 0) break;
        if (count < BLOCK)
            av_samples_set_silence(c->block->extended_data, count, BLOCK - count, c->block->ch_layout.nb_channels, FORMAT);
        c->block->pts = c->position;
        c->position += BLOCK;
        int error = avcodec_send_frame(c->encoder, c->block);
        if (error < 0) return fail_av(s, error, PACKAGER_NO_MEMORY, "the sound cannot be encoded");
        packager_result result = take_packets(s);
        if (result != PACKAGER_OK) return result;
    }
    return PACKAGER_OK;
}

static packager_result add_silence(packager_session *s, int64_t count) {
    struct converter *c = &s->converter;
    AVFrame *silence = c->block;
    while (count > 0) {
        int part = (int)FFMIN(count, BLOCK);
        if (av_frame_make_writable(silence) < 0) return fail(s, PACKAGER_NO_MEMORY, "no memory for silence");
        av_samples_set_silence(silence->extended_data, 0, part, silence->ch_layout.nb_channels, FORMAT);
        if (av_audio_fifo_write(c->waiting, (void **)silence->extended_data, part) < part)
            return fail(s, PACKAGER_NO_MEMORY, "no memory for silence");
        count -= part;
        packager_result result = encode(s, false);
        if (result != PACKAGER_OK) return result;
    }
    return PACKAGER_OK;
}

/// Follows the sound when its kind changes in the middle of the film.
static packager_result open_resampler(packager_session *s, const AVFrame *frame) {
    struct converter *c = &s->converter;
    if (c->resampler && c->resampler_rate == frame->sample_rate && c->resampler_format == frame->format
        && !av_channel_layout_compare(&c->resampler_layout, &frame->ch_layout)) return PACKAGER_OK;
    swr_free(&c->resampler);
    AVChannelLayout layout = {0};
    if (frame->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC) av_channel_layout_default(&layout, frame->ch_layout.nb_channels);
    else if (av_channel_layout_copy(&layout, &frame->ch_layout) < 0) return fail(s, PACKAGER_NO_MEMORY, "no memory");
    int error = swr_alloc_set_opts2(&c->resampler, &s->sound.output->ch_layout, FORMAT, s->sound.out.den,
                                    &layout, frame->format, frame->sample_rate, 0, NULL);
    av_channel_layout_uninit(&layout);
    if (error >= 0) error = swr_init(c->resampler);
    if (error < 0) { swr_free(&c->resampler); return PACKAGER_OK; }     // a damaged frame, which is left out
    c->resampler_rate = frame->sample_rate;
    c->resampler_format = frame->format;
    if (av_channel_layout_copy(&c->resampler_layout, &frame->ch_layout) < 0) return fail(s, PACKAGER_NO_MEMORY, "no memory");
    return PACKAGER_OK;
}

/// Containers are not exact, so a small distance means nothing. But one that stays is an error, as after the first
/// packet of WMA, of which decoders leave out a part.
static int64_t lasting(struct converter *c, int64_t off, int rate) {
    bool is_same = c->strays && (off > 0) == (c->least_stray > 0);
    if (llabs(off) < AUDIBLE_SECONDS * rate) { c->strays = 0; return 0; }
    c->least_stray = is_same && llabs(c->least_stray) < llabs(off) ? c->least_stray : off;
    c->strays = is_same ? c->strays + 1 : 1;
    if (c->strays < 4) return 0;
    c->strays = 0;
    return c->least_stray;
}

static packager_result add_frame(packager_session *s, AVFrame *frame) {
    struct converter *c = &s->converter;
    if (frame->nb_samples <= 0 || frame->sample_rate <= 0 || frame->ch_layout.nb_channels <= 0) return PACKAGER_OK;
    packager_result result = open_resampler(s, frame);
    if (result != PACKAGER_OK || !c->resampler) return result;

    int channels = s->sound.output->ch_layout.nb_channels, rate = s->sound.out.den;
    int room = swr_get_out_samples(c->resampler, frame->nb_samples);
    uint8_t *samples = NULL;
    if (room <= 0) return PACKAGER_OK;
    if (av_samples_alloc(&samples, NULL, channels, room, FORMAT, 0) < 0)
        return fail(s, PACKAGER_NO_MEMORY, "no memory for a sound");
    int count = swr_convert(c->resampler, &samples, room, (const uint8_t *const *)frame->extended_data, frame->nb_samples);

    int64_t due = c->position + av_audio_fifo_size(c->waiting), time = frame->best_effort_timestamp;
    // Some decoders forget the time, or only the first of several frames has it
    if (time == NONE && !c->is_placed) time = c->first_time;
    if (!c->is_placed) c->first_time = time == NONE ? NONE : time + count;
    int64_t off = time == NONE ? 0 : time - due;
    int skipped = 0;
    s->run.has_sound = true;
    // The first one that is heard after a jump is laid exactly where it belongs, for all others follow it
    if (c->is_placed && llabs(off) < NOTICEABLE_SECONDS * rate) off = time == NONE ? 0 : lasting(c, off, rate);
    if (off > MOST_SILENCE_SECONDS * (int64_t)rate) {
        // What waits is less than a block. It and what the encoder still holds lie before the hole.
        av_audio_fifo_reset(c->waiting);
        if (c->encoder) avcodec_flush_buffers(c->encoder);
        set_position(s, time / BLOCK - BLOCKS_BEFORE);
        off = time - c->position;
    }
    if (off > 0) result = add_silence(s, off);
    else skipped = (int)FFMIN(-off, FFMAX(count, 0));
    if (result == PACKAGER_OK && count > skipped) {
        c->is_placed = true;
        void *rest = samples + skipped * channels * sizeof(int16_t);
        if (av_audio_fifo_write(c->waiting, &rest, count - skipped) < count - skipped)
            result = fail(s, PACKAGER_NO_MEMORY, "no memory for a sound");
    }
    av_freep(&samples);
    return result == PACKAGER_OK ? encode(s, false) : result;
}

static packager_result decode(packager_session *s, const AVPacket *packet) {
    struct converter *c = &s->converter;
    int error = avcodec_send_packet(c->decoder, packet);
    if (error == AVERROR(ENOMEM)) return fail(s, PACKAGER_NO_MEMORY, "no memory for decoding sound");
    packager_result result = PACKAGER_OK;       // damaged packets are left out
    while (result == PACKAGER_OK && avcodec_receive_frame(c->decoder, c->frame) >= 0) {
        result = add_frame(s, c->frame);
        av_frame_unref(c->frame);
        if (source_is_cancelled(&s->source)) return fail(s, s->source.failure, "stopped while decoding sound");
    }
    return result;
}

packager_result sound_add(packager_session *s, const AVPacket *packet, int64_t time) {
    AVPacket *copy = av_packet_clone(packet);
    if (!copy) return fail(s, PACKAGER_NO_MEMORY, "no memory for a sound");
    copy->pts = copy->dts = time;
    copy->duration = 0;
    if (!s->run.has_sound) s->converter.first_time = time;
    packager_result result = decode(s, copy);
    av_packet_free(&copy);
    return result;
}

packager_result sound_finish(packager_session *s) {
    packager_result result = decode(s, NULL);
    if (result == PACKAGER_OK) result = encode(s, true);
    if (result != PACKAGER_OK) return result;
    s->converter.has_finished = true;
    if (!s->converter.encoder) return PACKAGER_OK;
    int error = avcodec_send_frame(s->converter.encoder, NULL);
    return error == AVERROR(ENOMEM) ? fail(s, PACKAGER_NO_MEMORY, "no memory for the end of the sound") : take_packets(s);
}
