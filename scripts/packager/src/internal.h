// Shared by the files of the packager. Nothing here is seen from outside.
#ifndef PACKAGER_INTERNAL_H
#define PACKAGER_INTERNAL_H

#include <libavcodec/avcodec.h>
#include <libavcodec/bsf.h>
#include <libavformat/avformat.h>
#include <libavutil/audio_fifo.h>
#include <libswresample/swresample.h>

#include "Packager.h"

#define NONE AV_NOPTS_VALUE
/// More than this in one piece, or waiting for one, is refused rather than kept in memory.
#define MOST_PIECE_BYTES (160 << 20)

// ---- source.c: the bytes of the film --------------------------------------------------------------------

struct source {
    packager_source outside;
    AVIOContext *io;
    int64_t position;
    /// The first thing that went wrong. FFmpeg's readers hide such errors in places, so it is kept here,
    /// and nothing that was made after it is believed.
    packager_result failure;
};

packager_result source_open(struct source *source, const packager_source *outside);
void source_close(struct source *source);
bool source_is_cancelled(struct source *source);
/// Reads for our own search, beside FFmpeg. Returns the bytes read; fewer only at the end or after a failure.
int source_peek(struct source *source, int64_t offset, uint8_t *buffer, int count);

// ---- queue.c: packets in order --------------------------------------------------------------------------

struct entry {
    AVPacket *packet;   // times in the output's units, counted from the first picture of the film
    int64_t place;      // the time by which it belongs to a piece, in the same units
};
struct queue {
    struct entry *entries;
    int first, count, room;
    int64_t bytes;
};

/// Takes the packet over, also when it fails.
packager_result queue_add(struct queue *queue, AVPacket *packet, int64_t place);
/// Puts it before the entry at `index`.
packager_result queue_put(struct queue *queue, int index, AVPacket *packet, int64_t place);
struct entry *queue_at(const struct queue *queue, int index);
AVPacket *queue_take(struct queue *queue);
void queue_clear(struct queue *queue);
void queue_free(struct queue *queue);

// ---- places.c: where pieces begin, and how to get there -------------------------------------------------

enum way {
    BY_INDEX,       // the container lists its keyframes
    BY_READER,      // it does not, but FFmpeg's reader can go to a time
    BY_SEARCH,      // go to a byte, look at the time there, correct
    BY_SHARE,       // times in the film cannot be trusted: its bytes stand for its time
};
struct mark { int64_t byte; double time; };
struct places {
    enum way way;
    /// Where each piece begins, and whether a keyframe does so by the index.
    struct start { double time; bool has_keyframe; } *starts;
    int count, first, room;
    /// What a search has learned, in order.
    struct mark marks[64];
    int mark_count;
    double keyframe_distance;
};

// ---- The session ----------------------------------------------------------------------------------------

struct track {
    int index;                      // in the reader, -1 for none
    AVRational in, out;             // units of time
    int64_t origin;                 // what the reader calls the first moment of the film, in `out`
    AVCodecParameters *output;      // what goes into the header
};

/// Everything that belongs to one stretch of reading without a jump.
struct run {
    bool is_open;
    int next;                       // the piece that comes next
    bool has_ended;
    bool has_given_pictures;
    bool waits_for_keyframe;
    double anchor;                  // the time to give the first picture, or NAN to believe its own
    int64_t from;                   // sound before this is left out, in units of the sound
    int bad_reads;
    // Pictures
    struct queue early;             // pictures whose place in the decoding order has no time yet
    int64_t last_decoding;
    int64_t delay;                  // between decoding and showing, at the last keyframe
    int64_t keyframe;               // when the last keyframe is shown
    int64_t shift[2];               // pictures, sound: added where times leap
    int64_t last_seen[2];
    int64_t untimed;                // pictures so far, where nothing else tells their times
    // Order of pictures from the pictures themselves, for containers without it
    int64_t order_base;
    int order_first, order_step;
    // Sound
    int64_t next_sound;             // where the next packet belongs when sounds follow each other
    bool has_sound;
};

struct converter {                  // sound.c
    AVCodecContext *decoder, *encoder;
    SwrContext *resampler;
    AVAudioFifo *waiting;
    AVFrame *frame, *block;
    int64_t position;               // of the next sample for the encoder, on the clock of the film
    int64_t next_packet;            // of the next packet from it
    int padding;                    // samples that it adds in front
    bool has_finished;
    int64_t resampler_rate;
    AVChannelLayout resampler_layout;
    int resampler_format;
};

struct packager_session {
    struct source source;
    packager_options options;
    AVFormatContext *reader;
    bool is_stale;                  // the reader stopped in the middle of something
    bool looks_long;                // a little was not enough to describe the tracks
    struct track picture, sound;
    int sound_tracks;
    AVPacket *late_sound;           // the first one of a track that nothing was known about at the beginning, see late.c
    AVCodecParameters *late_track;  // what it is like
    int late_tries;                 // packets of such tracks that were looked at
    bool has_late_sound;
    bool lacks_sound;               // there is a sound track, and nothing was found in it
    enum AVCodecID sound_codec;     // before it is converted
    AVRational rate;                // pictures per second
    double frame;                   // seconds
    AVCodecParserContext *order_parser;     // for containers without times for showing
    bool counts_pictures;           // in AVI, where the first picture in the file is at zero
    bool has_no_times;              // pictures one after the other, without a container
    AVCodecContext *order_context;
    AVBSFContext *sound_filter;     // ADTS to plain AAC
    bool converts_sound;
    struct converter converter;
    AVPacket *silence;              // fill.c
    bool has_no_silence;
    struct places places;
    struct run run;
    struct queue pictures, sounds;
    AVPacket *packet;
    double seconds;
    bool has_exact_end;
    // pieces.c
    uint8_t *written;
    size_t written_count, written_room;
    uint8_t *header;
    size_t header_count;
    char message[240];
};

packager_result fail(packager_session *s, packager_result result, const char *format, ...)
    __attribute__((format(printf, 3, 4)));
/// Turns an error of FFmpeg into a result. A failure of the source comes first, because it causes others.
packager_result fail_av(packager_session *s, int error, packager_result otherwise, const char *what);

// tracks.c
packager_result tracks_open(packager_session *s);
packager_result tracks_reopen(packager_session *s);
/// Takes a sound track for the film.
packager_result tracks_use_sound(packager_session *s, int index);
void tracks_close(packager_session *s);

// late.c
/// Whether nothing is known about this sound track yet, not even how many samples it has in a second.
bool late_is_unknown(const AVStream *stream);
/// Looks at a packet that belongs to neither the picture nor the sound of the film.
void late_note(packager_session *s, const AVPacket *packet);
/// Takes the track that was noted, or looks for one further on in the film. Needs the length of the film.
packager_result late_find(packager_session *s);
/// Goes on until there is a packet of the sound, for headers that are made from one.
packager_result late_find_packet(packager_session *s);

// places.c
packager_result places_find(packager_session *s);
/// Goes to any keyframe near a time.
packager_result places_go_near(packager_session *s, double time);
/// Begins a run at a keyframe from which the pictures of a piece can be decoded.
packager_result places_go(packager_session *s, int piece);
/// How far a keyframe may lie behind the beginning of its piece. An index can hold times of decoding.
double places_tolerance(const packager_session *s, int piece);
void places_free(struct places *places);

// reading.c
void run_begin(packager_session *s, double from);
/// Reads one packet and puts it where it belongs. PACKAGER_END at the end of the film.
packager_result run_read(packager_session *s);
double seconds_of(int64_t time, AVRational unit);
int64_t units_of(double seconds, AVRational unit);

// sound.c
packager_result sound_open(packager_session *s, const AVStream *stream);
void sound_begin(packager_session *s, double from);
packager_result sound_add(packager_session *s, const AVPacket *packet, int64_t time);
packager_result sound_finish(packager_session *s);
void sound_close(struct converter *converter);

// fill.c
/// - Parameter shown_to: the end of the last picture that belongs to the piece.
/// Adds silence and still pictures to the front of the queues, and counts them.
packager_result fill_piece(packager_session *s, int piece, double shown_to, int *pictures, int *sounds);

// pieces.c
/// Reads until every track has something, because some headers need that.
packager_result pieces_make_header(packager_session *s);

#endif
