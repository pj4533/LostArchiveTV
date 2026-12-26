// Opens the film and chooses the picture and the sound to use.
#include "internal.h"

#include <libavutil/avstring.h>
#include <libavutil/pixdesc.h>

static int interrupted(void *opaque) {
    return source_is_cancelled(opaque);
}

static packager_result open_reader(packager_session *s) {
    packager_result result = source_open(&s->source, &s->source.outside);
    if (result != PACKAGER_OK) return fail(s, result, "no memory for the source");

    // By content only: names and server types are often wrong
    const AVInputFormat *format = NULL;
    int error = av_probe_input_buffer2(s->source.io, &format, "", NULL, 0, 0);
    if (error < 0) return fail_av(s, error, PACKAGER_NOT_THIS_WAY, "unknown container");
    if (s->source.failure != PACKAGER_OK) return fail(s, s->source.failure, "no bytes while looking at the container");

    AVFormatContext *reader = s->reader = avformat_alloc_context();
    if (!reader) return fail(s, PACKAGER_NO_MEMORY, "no memory for the reader");
    reader->pb = s->source.io;
    reader->flags |= AVFMT_FLAG_CUSTOM_IO;
    reader->interrupt_callback = (AVIOInterruptCB){interrupted, &s->source};
    // The length by the times in the film costs several jumps there; `places.c` does it with one
    reader->skip_estimate_duration_from_pts = 1;
    reader->probesize = s->looks_long ? 10000000 : 1000000;
    reader->max_analyze_duration = s->looks_long ? 10000000 : 1500000;
    reader->max_streams = 200;
    error = avformat_open_input(&s->reader, "", format, NULL);
    if (error < 0) return fail_av(s, error, PACKAGER_BROKEN, "the container cannot be opened");
    return PACKAGER_OK;
}

static void close_reader(packager_session *s) {
    if (s->reader) avformat_close_input(&s->reader);
    source_close(&s->source);
}

static bool is_cover(const AVStream *stream) {
    return stream->disposition & (AV_DISPOSITION_ATTACHED_PIC | AV_DISPOSITION_TIMED_THUMBNAILS);
}

static bool copies_picture(const packager_session *s, const AVCodecParameters *picture) {
    const AVPixFmtDescriptor *format = av_pix_fmt_desc_get(picture->format);
    bool is_usual = !format || (format->log2_chroma_w == 1 && format->log2_chroma_h == 1 && format->comp[0].depth == 8);
    switch (picture->codec_id) {
        case AV_CODEC_ID_H264: {
            // The profile in the header counts, even when no picture was looked at
            int profile = picture->extradata_size > 4 && picture->extradata[0] == 1 ? picture->extradata[1]
                                                                                    : picture->profile & 0xff;
            return profile > 0 && profile <= AV_PROFILE_H264_HIGH && is_usual;
        }
        case AV_CODEC_ID_HEVC: return true;
        case AV_CODEC_ID_AV1: return s->options.copies_av1;
        default: return false;
    }
}

static bool copies_sound(const AVCodecParameters *sound) {
    switch (sound->codec_id) {
        case AV_CODEC_ID_AC3:
        case AV_CODEC_ID_EAC3: return true;
        case AV_CODEC_ID_AAC:
            return sound->ch_layout.nb_channels > 0
                && (sound->profile == AV_PROFILE_AAC_LOW || sound->profile == AV_PROFILE_AAC_HE
                    || sound->profile == AV_PROFILE_AAC_HE_V2 || sound->profile == AV_PROFILE_UNKNOWN);
        default: return false;
    }
}

/// Whether there is anything to hear in a track, as far as the container tells.
static bool has_content(const AVStream *sound, const AVStream *picture) {
    if (sound->codecpar->sample_rate <= 0 || sound->codecpar->ch_layout.nb_channels <= 0) return false;
    // Some AVI films announce a sound track that is a few packets long. Jumps go wrong because of it.
    double length = sound->duration > 0 ? sound->duration * av_q2d(sound->time_base) : 0;
    double film = picture->duration > 0 ? picture->duration * av_q2d(picture->time_base) : 0;
    return !(length > 0 && film > 20 && length < film * 0.02);
}

static packager_result describe_tracks(packager_session *s) {
    int error = avformat_find_stream_info(s->reader, NULL);
    if (s->source.failure != PACKAGER_OK || error == AVERROR(ENOMEM))
        return fail_av(s, error, PACKAGER_BROKEN, "the tracks cannot be read");
    return PACKAGER_OK;
}

/// Whether everything that is needed is known about the picture and about all sound.
static bool is_described(const packager_session *s) {
    if (s->picture.index < 0) return false;
    for (unsigned i = 0; i < s->reader->nb_streams; i++) {
        const AVCodecParameters *track = s->reader->streams[i]->codecpar;
        if (track->codec_type == AVMEDIA_TYPE_AUDIO && track->codec_id != AV_CODEC_ID_NONE && track->sample_rate <= 0) return false;
    }
    const AVStream *stream = s->reader->streams[s->picture.index];
    const AVCodecParameters *picture = stream->codecpar;
    // Without a picture nobody knows how far decoding is ahead of showing
    return stream->start_time != NONE && (picture->extradata_size > 0 || !copies_picture(s, picture));
}

/// RealMedia can announce the same film for many speeds of a line and hold only one of them. What the tracks say about
/// themselves is all alike, so their packets are counted.
static packager_result count_packets(packager_session *s) {
    int counts[200] = {0}, most = FFMIN((int)s->reader->nb_streams, 200);
    for (int i = 0; i < 1000 && avio_tell(s->reader->pb) < (1 << 20); i++) {
        int error = av_read_frame(s->reader, s->packet);
        if (source_is_cancelled(&s->source)) { av_packet_unref(s->packet); return fail(s, s->source.failure, "stopped while counting"); }
        if (error == AVERROR_EOF || avio_feof(s->reader->pb)) break;
        if (error < 0) continue;
        if (s->packet->stream_index < most) counts[s->packet->stream_index]++;
        av_packet_unref(s->packet);
    }
    s->busiest_picture = s->busiest_sound = -1;
    for (int i = 0; i < most; i++) {
        int kind = s->reader->streams[i]->codecpar->codec_type;
        int *best = kind == AVMEDIA_TYPE_VIDEO ? &s->busiest_picture : kind == AVMEDIA_TYPE_AUDIO ? &s->busiest_sound : NULL;
        if (best && counts[i] && (*best < 0 || counts[i] > counts[*best])) *best = i;
    }
    close_reader(s);
    packager_result result = open_reader(s);
    return result == PACKAGER_OK ? describe_tracks(s) : result;
}

/// Reads until the tracks are described, first a little and then more.
static packager_result look_at_tracks(packager_session *s) {
    for (;;) {
        packager_result result = describe_tracks(s);
        if (result != PACKAGER_OK) return result;
        // The longest film track comes first, a cover picture after every film track
        int picture = av_find_best_stream(s->reader, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
        bool is_film = picture >= 0 && !is_cover(s->reader->streams[picture]) && s->reader->streams[picture]->codecpar->width > 0;
        s->picture.index = is_film ? picture : -1;
        if (s->looks_long || is_described(s)) break;
        // FFmpeg describes the tracks of a reader only once
        s->looks_long = true;
        close_reader(s);
        if ((result = open_reader(s)) != PACKAGER_OK) return result;
    }
    if (s->picture.index < 0) return fail(s, PACKAGER_NOT_THIS_WAY, "%s without a picture track", s->reader->iformat->name);
    if (strcmp(s->reader->iformat->name, "rm") || s->reader->nb_streams < 3) return PACKAGER_OK;
    packager_result result = count_packets(s);
    if (result == PACKAGER_OK && s->busiest_picture >= 0 && s->busiest_picture < (int)s->reader->nb_streams) s->picture.index = s->busiest_picture;
    return result;
}

/// The bytes that ADTS packets repeat in front of each go into the header.
static packager_result open_filter(packager_session *s, const AVStream *stream) {
    int error = av_bsf_alloc(av_bsf_get_by_name("aac_adtstoasc"), &s->sound_filter);
    if (error >= 0) error = avcodec_parameters_copy(s->sound_filter->par_in, stream->codecpar);
    if (error >= 0) {
        s->sound_filter->time_base_in = stream->time_base;
        error = av_bsf_init(s->sound_filter);
    }
    return error < 0 ? fail_av(s, error, PACKAGER_NOT_THIS_WAY, "sound filter") : PACKAGER_OK;
}

static packager_result use_sound(packager_session *s, int index) {
    AVStream *stream = s->reader->streams[index];
    packager_result result = PACKAGER_OK;
    s->converts_sound = !copies_sound(stream->codecpar);
    if (s->converts_sound) {
        result = sound_open(s, stream);
    } else {
        s->sound.output = avcodec_parameters_alloc();
        if (!s->sound.output || avcodec_parameters_copy(s->sound.output, stream->codecpar) < 0) return PACKAGER_NO_MEMORY;
        if (stream->codecpar->codec_id == AV_CODEC_ID_AAC && stream->codecpar->extradata_size < 2) result = open_filter(s, stream);
    }
    if (result != PACKAGER_OK) {
        avcodec_parameters_free(&s->sound.output);
        av_bsf_free(&s->sound_filter);
        sound_close(&s->converter);
        return result;
    }
    s->sound.index = index;
    s->sound_codec = stream->codecpar->codec_id;
    s->sound.in = stream->time_base;
    s->sound.out = (AVRational){1, s->sound.output->sample_rate};
    return PACKAGER_OK;
}

static packager_result choose_sound(packager_session *s) {
    const AVStream *picture = s->reader->streams[s->picture.index];
    int best = s->busiest_sound >= 0 && s->busiest_sound < (int)s->reader->nb_streams ? s->busiest_sound
             : av_find_best_stream(s->reader, AVMEDIA_TYPE_AUDIO, -1, s->picture.index, NULL, 0);
    int refused = -1;
    for (int i = -1; i < (int)s->reader->nb_streams; i++) {
        int index = i < 0 ? best : i;       // the best one first, then the others
        if (index < 0 || (i >= 0 && i == best)) continue;
        const AVStream *stream = s->reader->streams[index];
        if (stream->codecpar->codec_type != AVMEDIA_TYPE_AUDIO) continue;
        s->sound_tracks++;
        if (s->sound.index >= 0 || !has_content(stream, picture)) continue;
        packager_result result = use_sound(s, index);
        if (result == PACKAGER_NO_MEMORY) return result;
        if (result != PACKAGER_OK) refused = index;
    }
    // A film never loses its sound without anybody noticing
    if (s->sound.index < 0 && refused >= 0) {
        char reason[sizeof s->message];
        av_strlcpy(reason, s->message, sizeof reason);
        return fail(s, PACKAGER_NOT_THIS_WAY, "no way for its sound, %s: %s",
                    avcodec_get_name(s->reader->streams[refused]->codecpar->codec_id), reason);
    }
    return PACKAGER_OK;
}

/// What a packet of sound says about its track, where the reader never looked at one.
static bool describe_sound(AVStream *stream, const AVPacket *packet) {
    AVCodecParameters *track = stream->codecpar;
    if (track->sample_rate > 0 && track->ch_layout.nb_channels > 0) return true;
    const AVCodec *codec = avcodec_find_decoder(track->codec_id);
    AVCodecContext *decoder = codec ? avcodec_alloc_context3(codec) : NULL;
    AVFrame *frame = av_frame_alloc();
    bool is_known = decoder && frame && avcodec_parameters_to_context(decoder, track) >= 0 && avcodec_open2(decoder, codec, NULL) >= 0
        && avcodec_send_packet(decoder, packet) >= 0 && avcodec_receive_frame(decoder, frame) >= 0
        && avcodec_parameters_from_context(track, decoder) >= 0 && track->sample_rate > 0 && track->ch_layout.nb_channels > 0;
    av_frame_free(&frame);
    avcodec_free_context(&decoder);
    return is_known;
}

packager_result tracks_add_late_sound(packager_session *s) {
    AVPacket *packet = s->late_sound;
    if (!packet || s->sound.index >= 0) return PACKAGER_OK;
    int index = packet->stream_index;
    bool is_known = describe_sound(s->reader->streams[index], packet);
    av_packet_free(&s->late_sound);
    if (!is_known) return PACKAGER_OK;
    packager_result result = use_sound(s, index);
    if (result != PACKAGER_OK) return result;
    s->has_late_sound = true;
    s->sound_tracks++;
    s->sound.origin = av_rescale_q(s->picture.origin, s->picture.out, s->sound.out);
    s->reader->streams[index]->discard = AVDISCARD_DEFAULT;
    return PACKAGER_OK;
}

/// The first jump would miss the colours, which come with the first packet.
static packager_result look_for_palette(packager_session *s) {
    int bits = s->reader->streams[s->picture.index]->codecpar->bits_per_coded_sample;
    if (bits < 1 || bits > 8) return PACKAGER_OK;
    bool is_found = false;
    for (int i = 0; i < 50 && !is_found; i++) {
        int error = av_read_frame(s->reader, s->packet);
        if (error < 0) break;
        is_found = s->packet->stream_index == s->picture.index;
        if (is_found) painter_note_palette(&s->painter, s->packet);
        av_packet_unref(s->packet);
    }
    return source_is_cancelled(&s->source) ? fail(s, s->source.failure, "stopped at the colours") : PACKAGER_OK;
}

static packager_result use_picture(packager_session *s) {
    AVStream *stream = s->reader->streams[s->picture.index];
    AVCodecParameters *picture = stream->codecpar;
    s->picture_codec = picture->codec_id;
    s->converts_picture = s->options.converts && (!copies_picture(s, picture) || picture->extradata_size <= 0);
    if (!s->converts_picture && !copies_picture(s, picture)) {
        const char *profile = avcodec_profile_name(picture->codec_id, picture->profile);
        const char *format = av_get_pix_fmt_name(picture->format);
        return fail(s, PACKAGER_NOT_THIS_WAY, "its pictures must be converted: %s %s %s", avcodec_get_name(picture->codec_id),
                    profile ? profile : "", format ? format : "");
    }
    if (!s->converts_picture && picture->extradata_size <= 0)
        return fail(s, PACKAGER_NOT_THIS_WAY, "%s without its parameters", avcodec_get_name(picture->codec_id));

    AVCodecParameters *output = s->picture.output = avcodec_parameters_alloc();
    if (!output || avcodec_parameters_copy(output, picture) < 0) return fail(s, PACKAGER_NO_MEMORY, "no memory");
    // Not "hev1" or "avc3": with those AVPlayer shows no picture
    output->codec_tag = picture->codec_id == AV_CODEC_ID_HEVC ? MKTAG('h','v','c','1')
                      : picture->codec_id == AV_CODEC_ID_AV1 ? MKTAG('a','v','0','1') : MKTAG('a','v','c','1');
    if (stream->sample_aspect_ratio.num > 0) output->sample_aspect_ratio = stream->sample_aspect_ratio;

    s->picture.in = stream->time_base;
    // A multiple of the container's own unit keeps times exact. Fine enough for `squeeze` in pieces.c.
    int den = stream->time_base.den;
    bool is_usable = stream->time_base.num == 1 && den >= 100 && den <= 1000000;
    s->picture.out = (AVRational){1, is_usable ? den * ((90000 + den - 1) / den) : 90000};
    s->rate = stream->avg_frame_rate.num > 0 && stream->avg_frame_rate.den > 0 ? stream->avg_frame_rate : stream->r_frame_rate;
    double rate = s->rate.num > 0 && s->rate.den > 0 ? av_q2d(s->rate) : 0;
    s->frame = rate >= 0.1 && rate <= 1000 ? 1 / rate : 1 / 25.0;

    // Some containers, such as AVI, know when a picture is decoded, not when it is shown
    s->counts_pictures = !strcmp(s->reader->iformat->name, "avi");
    if (s->converts_picture) {
        packager_result result = look_for_palette(s);
        return result == PACKAGER_OK ? painter_open(s) : result;
    }
    if (picture->codec_id == AV_CODEC_ID_H264 && picture->video_delay > 0) {
        s->order_parser = av_parser_init(picture->codec_id);
        s->order_context = avcodec_alloc_context3(avcodec_find_decoder(picture->codec_id));
        if (!s->order_parser || !s->order_context || avcodec_parameters_to_context(s->order_context, picture) < 0)
            return fail(s, PACKAGER_NO_MEMORY, "no memory for the order of pictures");
        s->order_parser->flags |= PARSER_FLAG_COMPLETE_FRAMES;
    }
    return PACKAGER_OK;
}

static void leave_out_others(packager_session *s) {
    for (int i = 0; i < (int)s->reader->nb_streams; i++)
        if (i != s->picture.index && i != s->sound.index) s->reader->streams[i]->discard = AVDISCARD_ALL;
}

/// The film begins with its first picture, unless sound comes clearly before it. The few milliseconds by which
/// encoded sound begins early hold nothing.
static void find_origin(packager_session *s) {
    AVStream *picture = s->reader->streams[s->picture.index];
    double first = picture->start_time != NONE ? seconds_of(picture->start_time, picture->time_base) : INFINITY;
    if (s->sound.index >= 0) {
        AVStream *sound = s->reader->streams[s->sound.index];
        double heard = sound->start_time != NONE ? seconds_of(sound->start_time, sound->time_base) : first;
        if (heard < first - 0.5) first = heard;
    }
    if (!isfinite(first)) first = 0;
    s->picture.origin = units_of(first, s->picture.out);
    s->sound.origin = s->sound.index >= 0 ? units_of(first, s->sound.out) : 0;
}

packager_result tracks_open(packager_session *s) {
    packager_result result = open_reader(s);
    if (result == PACKAGER_OK) result = look_at_tracks(s);
    if (result == PACKAGER_OK) result = use_picture(s);
    if (result == PACKAGER_OK) result = choose_sound(s);
    if (result != PACKAGER_OK) return result;
    leave_out_others(s);
    find_origin(s);
    return PACKAGER_OK;
}

/// After a failure in the middle, the reader is in an unknown state. A new one reads the same bytes again,
/// which are most likely still at hand.
packager_result tracks_reopen(packager_session *s) {
    close_reader(s);
    packager_result result = open_reader(s);
    if (result != PACKAGER_OK) return result;
    if ((result = describe_tracks(s)) != PACKAGER_OK) return result;
    // The reader meets a late track again when it gets there
    int most = s->has_late_sound ? s->picture.index : FFMAX(s->picture.index, s->sound.index);
    if (most >= (int)s->reader->nb_streams
        || s->reader->streams[s->picture.index]->codecpar->codec_id != s->picture_codec)
        return fail(s, PACKAGER_BROKEN, "the film changed while it was read");
    leave_out_others(s);
    return PACKAGER_OK;
}

void tracks_close(packager_session *s) {
    close_reader(s);
    avcodec_parameters_free(&s->picture.output);
    avcodec_parameters_free(&s->sound.output);
    av_bsf_free(&s->sound_filter);
    if (s->order_parser) av_parser_close(s->order_parser);
    avcodec_free_context(&s->order_context);
    sound_close(&s->converter);
    av_packet_free(&s->late_sound);
}
