// What a phone does and a film cannot: no memory at any moment, and an encoder that never answers. Every film given must be
// one that is converted. After each trouble the next call has to work as if nothing had happened.
//
//     trouble FILE...         LEAST=1: also the smallest allocations of the main thread fail, which FFmpeg's writer does not bear
//
// These functions of the system are replaced by our own for everything that is linked into this program.
#include "../src/internal.h"

#include <VideoToolbox/VideoToolbox.h>
#include <dlfcn.h>
#include <errno.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

/// Smaller pieces of memory are never missing on a phone.
static size_t least = 1000;
static atomic_long allocations, fails_at;
/// Whether memory is missing on the threads of the encoder and the decoder instead of the one that asks for pieces.
static atomic_bool fails_elsewhere;
static pthread_t worker;
static atomic_bool hangs;

static bool is_missing(size_t size) {
    bool is_elsewhere = !pthread_equal(pthread_self(), worker);
    // The encoder's thread only makes packets, and those of a small film are small
    return fails_at && size >= (is_elsewhere ? 0 : least) && is_elsewhere == fails_elsewhere && atomic_fetch_add(&allocations, 1) + 1 == fails_at;
}

// All of FFmpeg's memory comes from these two, the bytes of packets from the second one
int posix_memalign(void **result, size_t alignment, size_t size) {
    if (is_missing(size)) return ENOMEM;
    *result = aligned_alloc(alignment, (size + alignment - 1) / alignment * alignment);
    return *result ? 0 : ENOMEM;
}

void *realloc(void *old, size_t size) {
    if (is_missing(size)) return NULL;
    malloc_zone_t *zone = old ? malloc_zone_from_ptr(old) : NULL;
    return malloc_zone_realloc(zone ? zone : malloc_default_zone(), old, size);
}

OSStatus VTCompressionSessionCompleteFrames(VTCompressionSessionRef session, CMTime until) {
    static OSStatus (*theirs)(VTCompressionSessionRef, CMTime);
    if (!theirs) theirs = (OSStatus (*)(VTCompressionSessionRef, CMTime))dlsym(RTLD_NEXT, "VTCompressionSessionCompleteFrames");
    while (atomic_load(&hangs)) usleep(10000);
    return theirs(session, until);
}

static int read_file(void *context, int64_t offset, uint8_t *buffer, int count) {
    if (fseeko(context, offset, SEEK_SET)) return PACKAGER_NEEDS_BYTES;
    return (int)fread(buffer, 1, count, context);
}

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }

static void wants(bool is_true, const char *file, const char *what, long number, const packager_session *s) {
    if (is_true) return;
    printf("%s: %s (allocation %ld): %s\n", file, what, number, s ? packager_message(s) : "");
    exit(1);
}

static packager_session *film(FILE *file, const char *path) {
    fseeko(file, 0, SEEK_END);
    packager_source source = {.context = file, .size = ftello(file), .read = read_file};
    packager_options options = {.converts = true};
    char message[200];
    packager_session *s;
    packager_result result = packager_open(&source, &options, &s, message, sizeof message);
    if (result == PACKAGER_OK && packager_describe(s).converts_picture) return s;
    printf("%s: not a film to convert: %s\n", path, result == PACKAGER_OK ? "" : message);
    exit(2);
}

static packager_result piece(packager_session *s, int number, bool alone, packager_piece_facts *facts) {
    packager_bytes bytes;
    packager_result result = packager_piece(s, number, alone, &bytes, facts);
    free(bytes.data);
    return result;
}

/// No memory, at one moment after the other. Then the film is not to blame, and the same call works, without a rest in between.
static long without_memory(packager_session *s, const char *path, const packager_piece_facts *usual, bool is_elsewhere, long *refused) {
    packager_piece_facts facts;
    long number = 1, moments = 0;
    fails_elsewhere = is_elsewhere;
    for (long step = 1;; number += step, moments++) {
        packager_rest(s);
        allocations = 0;
        fails_at = number;
        packager_result result = piece(s, 1, true, &facts);
        bool is_over = allocations < number;
        fails_at = 0;
        wants(result == PACKAGER_OK || result == PACKAGER_NO_MEMORY || result == PACKAGER_NO_ENCODER, path, "a film is blamed for missing memory", number, s);
        *refused += result != PACKAGER_OK;
        if (result != PACKAGER_OK) {
            wants(piece(s, 1, true, &facts) == PACKAGER_OK, path, is_elsewhere ? "nothing works after missing memory on another thread" : "nothing works after missing memory", number, s);
            wants(facts.pictures == usual->pictures && facts.sounds == usual->sounds, path, "another piece after missing memory", number, s);
        }
        if (is_over) return moments;
        if (moments % 200 == 199) step *= 2;
    }
}

/// The same while the header is made, which happens once in a session.
static long without_memory_at_first(FILE *file, const char *path, const packager_piece_facts *usual) {
    packager_piece_facts facts;
    fails_elsewhere = true;
    for (long number = 1;; number++) {
        packager_session *s = film(file, path);
        allocations = 0;
        fails_at = number;
        packager_bytes header = {0};
        packager_result result = packager_header(s, &header);
        free(header.data);
        bool is_over = allocations < number || number == 30;
        fails_at = 0;
        wants(result == PACKAGER_OK || result == PACKAGER_NO_MEMORY || result == PACKAGER_NO_ENCODER, path, "a new film is blamed for missing memory", number, s);
        wants(piece(s, 1, true, &facts) == PACKAGER_OK, path, "a new film does not begin after missing memory", number, s);
        wants(facts.pictures == usual->pictures && facts.sounds == usual->sounds, path, "another first piece after missing memory", number, s);
        packager_close(s);
        if (is_over) return number;
    }
}

int main(int argc, char **argv) {
    worker = pthread_self();
    if (getenv("LEAST")) least = (size_t)atol(getenv("LEAST"));
    for (int i = 1; i < argc; i++) {
        FILE *file = fopen(argv[i], "rb");
        if (!file) { perror(argv[i]); return 2; }
        packager_piece_facts usual, facts;
        packager_session *s = film(file, argv[i]);
        wants(piece(s, 1, true, &usual) == PACKAGER_OK, argv[i], "no piece", 0, s);

        long refused = 0, elsewhere = 0, moments = without_memory(s, argv[i], &usual, false, &refused);
        moments += without_memory(s, argv[i], &usual, true, &elsewhere);
        wants(elsewhere > 0, argv[i], "memory was never missing on another thread", 0, s);
        moments += without_memory_at_first(file, argv[i], &usual);

        // The system never comes back from finishing
        atomic_store(&hangs, true);
        double begun = now();
        wants(piece(s, 2, true, &facts) == PACKAGER_NO_ENCODER, argv[i], "an encoder that hangs", 0, s);
        double seconds = now() - begun;
        wants(seconds < 60, argv[i], "it takes too long", 0, s);
        atomic_store(&hangs, false);
        wants(piece(s, 2, true, &facts) == PACKAGER_OK, argv[i], "nothing works after an encoder that hung", 0, s);

        // Another kind of encoder than the one that the player knows from the header
        AVCodecParameters *known = s->picture.output;
        known->extradata[known->extradata_size - 1] ^= 1;
        wants(piece(s, 1, true, &facts) == PACKAGER_NO_ENCODER, argv[i], "pieces that do not fit the header", 0, s);
        known->extradata[known->extradata_size - 1] ^= 1;
        wants(piece(s, 1, true, &facts) == PACKAGER_OK, argv[i], "nothing works after another encoder", 0, s);
        packager_close(s);
        fclose(file);
        printf("%s: %ld moments without memory, %ld refused; gave up on the encoder after %.0f s\n", argv[i], moments, refused, seconds);
    }
    sleep(1);       // what was abandoned cleans up
    return 0;
}
