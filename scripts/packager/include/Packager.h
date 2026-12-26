// The C side of the packager. This is all that Swift sees of it.
#ifndef PACKAGER_H
#define PACKAGER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// The licence of FFmpeg as it was built, its configure line, the versions, and every reader and
/// decoder inside, one kind per line. The text lives as long as the app.
const char *packager_configuration(void);

// ---- Films ----------------------------------------------------------------------------------------------
//
// A session reads one film, in whatever container it comes, and gives it out as an MP4 header and numbered
// pieces (fragments) that begin at known times. Pictures and sound that every iPhone plays are copied. Other
// pictures become H.264 with the encoder of the system, if that is allowed, and other sound becomes AAC.
//
// One thread at a time may use a session. Sessions know nothing of each other.

typedef enum packager_result {
    PACKAGER_OK = 0,
    /// The film ends before this piece. `packager_description.seconds` now says where.
    PACKAGER_END = 1,
    /// `read` had no bytes for now. The same call works later; nothing is known against the film.
    PACKAGER_NEEDS_BYTES = -1,
    /// `is_cancelled` said yes, or `read` did. The same call works later.
    PACKAGER_CANCELLED = -2,
    /// The film was read properly and cannot be packaged this way: no reader knows the container, or
    /// the pictures or the sound would have to be decoded by something that is not here.
    PACKAGER_NOT_THIS_WAY = -3,
    /// A container that is known, with contents that make no sense.
    PACKAGER_BROKEN = -4,
    PACKAGER_NO_MEMORY = -5,
    /// The system gives no encoder now, or took it away, as it does in the background. The same call works later.
    PACKAGER_NO_ENCODER = -6,
} packager_result;

/// Where the bytes come from. The functions are only called during a call for the session, on its thread.
typedef struct packager_source {
    void *context;
    /// Size of the film in bytes. It must be known.
    int64_t size;
    /// Puts up to `count` bytes from `offset` on into `buffer` and returns how many. It may take its time.
    /// Returns 0 when the film turns out to end there, else PACKAGER_NEEDS_BYTES or PACKAGER_CANCELLED.
    int (*read)(void *context, int64_t offset, uint8_t *buffer, int count);
    /// Asked often. May answer from what another thread has set.
    bool (*is_cancelled)(void *context);
} packager_source;

typedef struct packager_options {
    /// Where playing is to begin, in seconds. The session moves it to a keyframe near it.
    double start;
    /// Length by the metadata, or 0. Only used where the film itself does not say.
    double stated_seconds;
    /// Usual length of a piece, or 0 for 2 seconds.
    double piece_seconds;
    /// Copy AV1. Only for devices that decode it.
    bool copies_av1;
    /// Convert pictures that cannot be copied. Else such a film is PACKAGER_NOT_THIS_WAY.
    bool converts;
} packager_options;

typedef struct packager_description {
    const char *container;
    const char *picture;
    const char *sound;          // "" when the film has none
    /// Of a film whose pictures are converted: the size in the film, and once there is a header, of what comes out.
    int width, height;
    bool converts_picture;
    double pictures_per_second; // 0 when unknown
    int sound_tracks;           // all of them; one is used
    bool copies_sound;
    /// There is a sound track, and nothing was found in it wherever the film was looked at. It plays without sound.
    bool lacks_sound;
    /// Length of the film. Becomes exact when the end is reached.
    double seconds;
    bool has_exact_end;
    /// The time of the first picture of `first_piece`, near the wanted start.
    double start;
    int first_piece;
    int pieces;
    /// How places are found: "index", "reader", "search" or "share", for the log.
    const char *places;
} packager_description;

/// Memory that the caller releases with `free`.
typedef struct packager_bytes {
    uint8_t *data;
    size_t count;
} packager_bytes;

typedef struct packager_piece_facts {
    /// Times of the first picture and of the end of the last one, or 0 without pictures.
    double from, to;
    /// The end of the last sound, or 0 without sound.
    double sound_to;
    int pictures, sounds;
    /// The first picture can be decoded by itself.
    bool begins_with_keyframe;
    /// Nothing comes after this piece.
    bool is_last;
} packager_piece_facts;

typedef struct packager_session packager_session;

/// Reads what is needed to describe the film and to find the start. `session` is only set with PACKAGER_OK.
/// - Parameter message: room for a line for the log, or NULL.
packager_result packager_open(const packager_source *source, const packager_options *options,
                              packager_session **session, char *message, size_t message_size);
void packager_close(packager_session *session);

packager_description packager_describe(const packager_session *session);
/// The time at which a piece begins. The number of pieces gives the end of the film, which can come to lie before the
/// last pieces when it is found.
double packager_piece_start(const packager_session *session, int piece);

/// `ftyp` and `moov`. Always the same bytes for a session.
/// When pictures are converted, the first call decodes and encodes one, so it can take as long and fail like a piece.
packager_result packager_header(packager_session *session, packager_bytes *header);

/// `moof` and `mdat` of a piece. In order they need no jumps.
/// - Parameter alone: the piece must be playable without the one before it. Where a piece begins between two
///   keyframes, it then also has the pictures from the keyframe on, for decoding, in the moment before its beginning.
///   Give these to a player that jumps, and only then: they are larger.
/// - Returns: PACKAGER_END behind the end of the film. With `alone` there can be bytes then: the last picture, silent.
packager_result packager_piece(packager_session *session, int piece, bool alone, packager_bytes *bytes,
                               packager_piece_facts *facts);

/// Lets go of decoder, encoder and their pictures, which take most of the memory. The next piece brings them back.
/// For a film that is not being watched, and when the app leaves the screen.
void packager_rest(packager_session *session);
/// About how many bytes the session holds for converting. What the encoder of the system needs for itself is not in it.
int64_t packager_memory(const packager_session *session);

/// For tests: the system takes the encoder away, as it does in the background, and gives none the next times.
void packager_lose_encoder(packager_session *session, int refusals);

/// What went wrong last, for the log.
const char *packager_message(const packager_session *session);

#endif
