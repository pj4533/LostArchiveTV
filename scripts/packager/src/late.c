// Sound that begins long after the pictures. Its track is only announced at the beginning of the film, or not even that, so
// what it is like has to be found out further on. A film never loses its sound without anybody noticing: when there are
// packets that nobody can make sense of, the film is refused, and when there are none anywhere, `lacks_sound` says so.
#include "internal.h"

/// So many damaged packets are passed over.
#define MOST_TRIES 100
/// The kind of a track in a transport stream that says "anything".
#define PRIVATE_DATA 6
/// How much of the film is read at each place.
#define SECONDS_PER_LOOK 2
#define BYTES_PER_LOOK (3 << 20)

static const double shares[] = {0.5, 0.25, 0.75, 0.125, 0.875};

bool late_is_unknown(const AVStream *stream) {
    const AVCodecParameters *track = stream->codecpar;
    // Some transport streams only show with their first packets what a track is
    if (track->codec_type == AVMEDIA_TYPE_UNKNOWN) return track->codec_id == AV_CODEC_ID_NONE;
    if (track->codec_type == AVMEDIA_TYPE_DATA) return track->codec_id == AV_CODEC_ID_BIN_DATA && track->codec_tag == PRIVATE_DATA;
    return track->codec_type == AVMEDIA_TYPE_AUDIO && (track->sample_rate <= 0 || track->ch_layout.nb_channels <= 0);
}

/// What a packet says about its track. It is kept aside, because the reader writes over what it knows with every packet.
static bool describe(packager_session *s, const AVStream *stream, const AVPacket *packet) {
    AVCodecParameters *track = s->late_track = s->late_track ? s->late_track : avcodec_parameters_alloc();
    if (!track || avcodec_parameters_copy(track, stream->codecpar) < 0) return false;
    if (!late_is_unknown(stream)) return true;
    const AVCodec *codec = avcodec_find_decoder(track->codec_id);
    AVCodecContext *decoder = codec ? avcodec_alloc_context3(codec) : NULL;
    AVFrame *frame = av_frame_alloc();
    bool is_known = decoder && frame && avcodec_parameters_to_context(decoder, track) >= 0 && avcodec_open2(decoder, codec, NULL) >= 0
        && avcodec_send_packet(decoder, packet) >= 0 && avcodec_receive_frame(decoder, frame) >= 0
        && decoder->sample_rate > 0 && decoder->ch_layout.nb_channels > 0 && avcodec_parameters_from_context(track, decoder) >= 0;
    av_frame_free(&frame);
    avcodec_free_context(&decoder);
    return is_known;
}

void late_note(packager_session *s, const AVPacket *packet) {
    if (s->sound.index >= 0 || s->late_sound || packet->size <= 0 || s->late_tries >= MOST_TRIES) return;
    const AVStream *stream = s->reader->streams[packet->stream_index];
    // The others were seen at the beginning, and there was a reason to leave them out
    if (stream->codecpar->codec_type != AVMEDIA_TYPE_AUDIO || stream->discard >= AVDISCARD_ALL) return;
    s->late_tries++;
    if (describe(s, stream, packet)) s->late_sound = av_packet_clone(packet);
}

static packager_result use_noted(packager_session *s) {
    int index = s->late_sound->stream_index;
    av_packet_free(&s->late_sound);
    if (avcodec_parameters_copy(s->reader->streams[index]->codecpar, s->late_track) < 0) return PACKAGER_NO_MEMORY;
    packager_result result = tracks_use_sound(s, index);
    if (result != PACKAGER_OK) return result;
    s->has_late_sound = true;
    s->sound_tracks = FFMAX(1, s->sound_tracks);
    s->sound.origin = av_rescale_q(s->picture.origin, s->picture.out, s->sound.out);
    tracks_note_phase(s);
    for (int i = 0; i < (int)s->reader->nb_streams; i++)
        if (i != s->picture.index && i != index) s->reader->streams[i]->discard = AVDISCARD_ALL;
    return PACKAGER_OK;
}

/// Reads on from the present place until there is sound, or no hope of it here. The end of the film is no failure.
static packager_result read_here(packager_session *s, bool (*is_done)(const packager_session *s)) {
    packager_result result = PACKAGER_OK;
    const struct queue *pictures = pieces_pictures(s);
    while (result == PACKAGER_OK && !is_done(s)) {
        const struct entry *first = queue_at(pictures, 0), *last = queue_at(pictures, pictures->count - 1);
        if (last && seconds_of(last->place - first->place, s->picture.out) > SECONDS_PER_LOOK) break;
        if (pictures->bytes > BYTES_PER_LOOK) break;
        result = run_read(s);
    }
    return FFMIN(result, PACKAGER_OK);
}

static bool has_noted(const packager_session *s) { return s->late_sound != NULL; }
static bool has_packet(const packager_session *s) { return s->sounds.count > 0; }

/// Goes to a few places in the film, the likeliest first.
static packager_result look_around(packager_session *s, int most, bool (*is_done)(const packager_session *s)) {
    for (int i = 0; i < most && !is_done(s); i++) {
        packager_result result = places_go_near(s, s->seconds * shares[i]);
        if (result == PACKAGER_OK) result = read_here(s, is_done);
        // A damaged place says nothing about the others
        if (result < 0 && result != PACKAGER_BROKEN) return result;
    }
    return PACKAGER_OK;
}

packager_result late_find(packager_session *s) {
    if (s->sound.index >= 0) return PACKAGER_OK;
    bool is_announced = false;
    for (int i = 0; i < (int)s->reader->nb_streams; i++) is_announced = is_announced || late_is_unknown(s->reader->streams[i]);
    // Some containers have no list of their tracks. In a silent film of such a kind, one look has to do
    bool has_list = !(s->reader->ctx_flags & AVFMTCTX_NOHEADER);
    if (!s->late_sound && (is_announced || !has_list)) {
        packager_result result = look_around(s, is_announced ? FF_ARRAY_ELEMS(shares) : 1, has_noted);
        if (result != PACKAGER_OK) return result;
    }
    if (s->late_sound) return use_noted(s);
    if (s->late_tries) return fail(s, PACKAGER_NOT_THIS_WAY, "nobody can make sense of its sound");
    s->lacks_sound = s->lacks_sound || is_announced;
    return PACKAGER_OK;
}

packager_result late_find_packet(packager_session *s) {
    packager_result result = look_around(s, FF_ARRAY_ELEMS(shares), has_packet);
    if (result != PACKAGER_OK) return result;
    // The next piece has to go back to its place
    s->run.is_open = false;
    if (!s->sounds.count) {
        s->sound.index = -1;
        s->lacks_sound = true;
    }
    return pieces_pictures(s)->count ? PACKAGER_OK : fail(s, PACKAGER_BROKEN, "no picture in the film");
}
