// Shared by the files of the packager. Nothing here is seen from outside.
#ifndef PACKAGER_INTERNAL_H
#define PACKAGER_INTERNAL_H

#include <libavcodec/avcodec.h>
#include <libavcodec/bsf.h>
#include <libavfilter/avfilter.h>
#include <libavformat/avformat.h>
#include <libavutil/audio_fifo.h>
#include <libswresample/swresample.h>

#include "Packager.h"

#define NONE AV_NOPTS_VALUE
/// More than this in one piece, or waiting for one, is refused rather than kept in memory.
#define MOST_PIECE_BYTES (160 << 20)
/// How far to read on for a track that has nothing at this place.
#define PATIENCE_SECONDS 6
#define MOST_AHEAD_BYTES (32 << 20)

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
void queue_remove(struct queue *queue, int index);
struct entry *queue_at(const struct queue *queue, int index);
/// The place of the last one in seconds, or minus infinity.
double queue_last(const struct queue *queue, AVRational unit);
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
    int without_keyframe;           // pictures that were passed over while waiting
    double anchor;                  // the time to give the first picture, or NAN to believe its own
    int64_t from;                   // sound before this is left out, in units of the sound
    int bad_reads;
    // Pictures
    struct queue coded;             // pictures that wait to be decoded, when they are converted
    struct queue early;             // pictures whose place in the decoding order has no time yet
    int64_t last_decoding;
    int64_t delay;                  // between decoding and showing, at the last keyframe
    int64_t keyframe;               // when the last keyframe is shown
    int64_t shift[2];               // pictures, sound: added where times leap
    int64_t last_seen[2];
    int64_t untimed;                // pictures so far, where nothing else tells their times
    int64_t real_time;              // of the newest picture on which others can rest, in RealVideo
    uint32_t real_stamp;            // what is written inside it
    int64_t last_stated_sound;      // as the container says it
    // Order of pictures from the pictures themselves, for containers without it
    int64_t order_base;
    int order_first, order_step;
    // Sound
    int64_t next_sound;             // where the next packet belongs when sounds follow each other
    int64_t sound_at;               // where the next one goes in the pieces, see fill.c. NONE after a jump
    bool has_sound;
};

struct converter {                  // sound.c
/// Apple's players take the first 2112 samples of every AAC sound for the silence of an encoder, when nothing is said about
/// it, and in fragments nothing that is said helps. So they play each packet earlier than it is stated by this.
#define AAC_IS_EARLY_BY 2112
/// The same for HE-AAC, when its header says that it is that: twice as much, and what the decoder needs for the upper half.
#define HE_AAC_IS_EARLY_BY 5186
    AVCodecContext *decoder, *encoder;
    SwrContext *resampler;
    AVAudioFifo *waiting;
    AVFrame *frame, *block;
    int strays;                     // sounds in a row that are off to the same side
    int64_t least_stray;
    bool is_placed;                 // some sound was heard since the last jump
    int64_t first_time;             // of the next sound, until one was heard
    int64_t position;               // of the next sample for the encoder, on the clock of the film
    int64_t next_packet;            // of the next packet from it
    int padding;                    // samples that it adds in front
    bool has_finished;
    int64_t resampler_rate;
    AVChannelLayout resampler_layout;
    int resampler_format;
};

// What the encoder is told about colours, and what pictures are turned into.
struct colours {
    enum AVColorSpace matrix;
    enum AVColorPrimaries primaries;
    enum AVColorTransferCharacteristic transfer;
};

struct encoder;
struct painter {                    // painter.c, shape.c, encoder.c
    AVCodecContext *decoder;        // NULL while it rests
    bool has_opened;                // once before, so that the film is known to be good for it
    struct encoder *encoder;        // the same
    int refusals;                   // so many encoders are not to be had. For tests
    struct SwsContext *scaler;
    AVFrame *turned;
    int width, height;              // of what comes out. 0 until the first picture
    struct colours colours;
    // Half pictures
    bool is_interlaced;
    AVFilterGraph *graph;
    AVFilterContext *graph_in, *graph_out;
    int graph_width, graph_height, graph_format;
    bool has_filter_ended;
    // One stretch of decoding without a jump
    AVFrame *frame;
    AVFrame *last;                  // the newest picture that is in a piece, or before it
    AVFrame *held;                  // the first one of the next piece
    uint8_t palette[1024];          // the newest one, for the kinds that have one
    bool has_palette;
    bool has_fed;                   // the decoder is no longer new
    bool has_sent_end, has_ended;
    int64_t time;                   // of the newest decoded picture
    int late;                       // pictures in a row that were not newer than the one before
    int fruitless;                  // packets since the last picture
    int64_t fruitless_bytes;
    // The piece that is being made
    int piece;
    int64_t begin, end;
    bool has_drawn, is_done;
    int64_t drawn;                  // time of the last picture that was encoded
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
    int64_t sound_phase;            // when a first packet of the sound belongs, see fill.c. NONE until that is known
    int64_t sound_is_early_by;      // AAC only, see AAC_IS_EARLY_BY
    AVPacket *header_sound;         // the first one, for the header of a converted film
    int busiest_picture, busiest_sound;     // the tracks with the most packets, where these were counted, else -1
    enum AVCodecID picture_codec, sound_codec;      // before they are converted
    bool converts_picture;
    struct painter painter;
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
/// Notes when the first packet of the sound belongs, where the container says it.
void tracks_note_phase(packager_session *s);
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
/// The time at which the player plays what is stated for this time, in units of the sound.
int64_t sound_heard_at(const packager_session *s, int64_t time);
/// Finds out how much too early the player will play this sound. Packets of ADTS say it themselves, before there is a header.
void sound_look_at(packager_session *s, const AVPacket *packet);
packager_result sound_open(packager_session *s, const AVStream *stream);
void sound_begin(packager_session *s, double from);
packager_result sound_add(packager_session *s, const AVPacket *packet, int64_t time);
packager_result sound_finish(packager_session *s);
void sound_close(struct converter *converter);

// fill.c
/// - Parameter shown_to: the end of the last picture that belongs to the piece.
/// Adds silence and still pictures to the front of the queues, and counts them.
packager_result fill_piece(packager_session *s, int piece, double shown_to, int *pictures, int *sounds);

// painter.c: pictures that are converted
/// PACKAGER_NOT_THIS_WAY when there is no decoder.
packager_result painter_open(packager_session *s);
void painter_close(packager_session *s);
/// Lets go of everything large. The next piece begins as after a jump.
void painter_rest(packager_session *s);
/// Readers tell the colours of a film once, but decoders need them after each jump.
void painter_note_palette(struct painter *painter, const AVPacket *packet);
void painter_begin(packager_session *s);
packager_result painter_set_piece(packager_session *s, int piece, double begin, double end);
/// One picture further. `painter.is_done` when all of the piece are drawn.
packager_result painter_step(packager_session *s, bool *needs_packet);
/// Decodes until the piece has its first picture, and puts it into the queue of pictures.
packager_result painter_first_picture(packager_session *s);
/// Puts all pictures of the piece into the queue. A piece without a picture of its own gets the last one before it.
/// - Parameter shown_to: until when the last one stays.
packager_result painter_finish(packager_session *s, double shown_to);
/// Whether pictures come after this piece.
bool painter_has_more(const packager_session *s);
/// When the last picture that was decoded ends.
int64_t painter_end(const packager_session *s);
int64_t painter_bytes(const packager_session *s);

// shape.c: size, direction and colours of what comes out
void shape_choose(packager_session *s, AVFrame *frame, int *width, int *height);
int shape_draw(packager_session *s, AVFrame *frame, uint8_t *const planes[2], const int lines[2], int width, int height);
void shape_close(struct painter *painter);
struct colours colours_of(const AVFrame *frame);

// encoder.c
/// Encodes a picture. PACKAGER_NOT_THIS_WAY when it is of a kind that cannot be drawn.
packager_result encoder_draw(packager_session *s, AVFrame *frame, int64_t time, bool is_key);
/// Waits for all of them and puts them into the queue of pictures.
packager_result encoder_finish(packager_session *s);
void encoder_close(struct painter *painter);
/// Throws away what a piece that was interrupted has left in the encoder. The next piece would get it.
void encoder_discard(struct painter *painter);
/// The contents of the box `avcC`, once a picture was encoded.
const uint8_t *encoder_parameters(const struct painter *painter, size_t *count);
int64_t encoder_bytes(const struct painter *painter);
/// Does what the system does to an encoder when the app goes to the background, and refuses so many new ones. For tests.
void encoder_break(struct painter *painter, int refusals);

// converted.c
/// - Parameter piece: -1 for the header only.
packager_result converted_make(packager_session *s, int piece, bool alone, packager_piece_facts *facts);

// pieces.c
double pieces_end(const packager_session *s, int piece);
/// How many packets at the front of each queue belong to the piece.
void pieces_count(const packager_session *s, int piece, int *pictures, int *sounds);
void pieces_drop_sound_before(packager_session *s, double start);
/// Writes the packets at the front of the queues, and notes what follows from this for the film.
packager_result pieces_write(packager_session *s, int piece, double shown_to, int pictures, int sounds, packager_piece_facts *facts);
/// The pictures in the order in which they were read, before they are converted.
const struct queue *pieces_pictures(const packager_session *s);
/// Reads until there is what the header needs of every track. Afterwards the film can be anywhere. In a converted film
/// this comes before the first picture is encoded, or a search for late sound would throw that away.
packager_result pieces_find_sound(packager_session *s);
/// Needs a picture as it goes into the pieces.
packager_result pieces_make_header(packager_session *s);

#endif
