// Gives damaged films to the packager. Every round changes a real one, reads it from a source that sometimes has no
// bytes or is cancelled, and asks for pieces in a wild order. Nothing may crash, hang or say OK without a piece.
//
//     fuzz ROUNDS FIRST_SEED FILE...
//
// It prints the seed before a round that fails or takes too long; `fuzz 1 SEED FILE` repeats it.
#include "../src/internal.h"

#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static uint64_t state;
static uint64_t any(void) { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state; }
static int64_t below(int64_t limit) { return limit > 0 ? (int64_t)(any() % (uint64_t)limit) : 0; }

struct film { uint8_t *data; int64_t size; };
struct pipe {
    struct film film;
    int64_t reads, fails_at;
    packager_result failure;
    bool lies_about_size;
    atomic_bool is_cancelled;
};

static int read_bytes(void *context, int64_t offset, uint8_t *buffer, int count) {
    struct pipe *pipe = context;
    if (pipe->fails_at && ++pipe->reads >= pipe->fails_at) { pipe->fails_at = 0; return pipe->failure; }
    if (offset < 0) abort();
    if (offset >= pipe->film.size) return 0;
    int most = (int)(count < pipe->film.size - offset ? count : pipe->film.size - offset);
    if (most > 4096 && any() % 4 == 0) most = 1 + (int)below(most);     // sources may give less
    memcpy(buffer, pipe->film.data + offset, most);
    return most;
}
static bool is_cancelled(void *context) { return atomic_load(&((struct pipe *)context)->is_cancelled); }

static struct film load(const char *path) {
    FILE *file = fopen(path, "rb");
    if (!file) { perror(path); exit(2); }
    fseek(file, 0, SEEK_END);
    struct film film = {.size = ftell(file)};
    rewind(file);
    film.data = malloc(film.size);
    if (!film.data || fread(film.data, 1, film.size, file) != (size_t)film.size) exit(2);
    fclose(file);
    return film;
}

static struct film damage(struct film whole) {
    struct film film = {malloc(whole.size * 2 + 1), whole.size};
    if (!film.data) exit(2);
    memcpy(film.data, whole.data, whole.size);
    for (int64_t changes = below(4); changes >= 0; changes--) {
        // Most of what decides anything lies at the two ends
        int64_t zone = any() % 3 ? (film.size < 8192 ? film.size : 8192) : film.size;
        int64_t at = any() % 2 ? below(zone) : film.size - 1 - below(zone), count = 1 + below(any() % 2 ? 16 : 4096);
        if (count > film.size - at) count = film.size - at;
        switch (any() % 8) {
            case 0: film.size = 1 + below(film.size); break;                                        // broken off
            case 1: for (int i = 0; i < 1 + below(200); i++) film.data[below(film.size)] = (uint8_t)any(); break;
            case 2: memset(film.data + at, any() % 2 ? 0 : 0xff, count); break;
            case 3: memmove(film.data + at, film.data + below(film.size - count + 1), count); break;
            case 4: memmove(film.data + at, film.data + at + count, film.size - at - count); film.size -= count; break;
            case 5: if (film.size + count <= whole.size * 2) {
                memmove(film.data + at + count, film.data + at, film.size - at);
                film.size += count;
            } break;
            case 6: film.data[at] ^= 1 << any() % 8; break;
            default: for (int64_t i = 0; i < count && i < 8; i++) film.data[at + i] = (uint8_t)any(); break;
        }
        if (film.size < 1) film.size = 1;
    }
    // Its own memory, so that reading behind the end is seen
    uint8_t *exact = malloc(film.size);
    if (!exact) exit(2);
    memcpy(exact, film.data, film.size);
    free(film.data);
    film.data = exact;
    return film;
}

static void *cancel_soon(void *context) {
    usleep((useconds_t)(random() % 3000));
    atomic_store(&((struct pipe *)context)->is_cancelled, true);
    return NULL;
}

static void wants(bool is_true, const char *what, uint64_t seed) {
    if (is_true) return;
    fprintf(stderr, "seed %llu: %s\n", (unsigned long long)seed, what);
    abort();
}

static uint64_t current;
static char current_path[300];
static void one_round(struct film whole, uint64_t seed, int64_t counts[9]) {
    state = seed * 0x9E3779B97F4A7C15 + 1;
    for (int i = 0; i < 5; i++) any();
    struct pipe pipe = {.film = damage(whole), .failure = any() % 2 ? PACKAGER_NEEDS_BYTES : PACKAGER_CANCELLED};
    if (any() % 4 == 0) pipe.fails_at = 1 + below(60);
    packager_source source = {&pipe, pipe.film.size + (any() % 8 ? 0 : below(100000)), read_bytes, is_cancelled};
    packager_options options = {.start = any() % 3 ? below(40) : NAN, .stated_seconds = any() % 2 ? below(100) : 0,
                                .piece_seconds = any() % 4 ? 0 : 0.1 * below(50), .copies_av1 = any() % 2, .converts = any() % 8 != 0};
    pthread_t thread;
    bool has_thread = any() % 8 == 0 && !pthread_create(&thread, NULL, cancel_soon, &pipe);
    packager_session *session = NULL;
    char message[200];
    packager_result result = packager_open(&source, &options, &session, message, sizeof message);
    if (result == PACKAGER_NEEDS_BYTES || (result == PACKAGER_CANCELLED && !has_thread))        // the same call works later
        result = packager_open(&source, &options, &session, message, sizeof message);
    wants((result == PACKAGER_OK) == (session != NULL), "open: session and result differ", seed);
    wants(result == PACKAGER_OK || message[0] || result == PACKAGER_NO_MEMORY, "open: no reason", seed);
    counts[result == PACKAGER_OK ? 0 : -result]++;
    if (session) {
        packager_description film = packager_describe(session);
        wants(film.pieces > 0 && film.first_piece >= 0 && film.first_piece < film.pieces, "pieces make no sense", seed);
        wants(isfinite(film.seconds) && film.seconds > 0 && film.start <= film.seconds, "length makes no sense", seed);
        for (int i = 0; i < film.pieces; i++)
            wants(packager_piece_start(session, i) >= 0 && (!i || packager_piece_start(session, i) > packager_piece_start(session, i - 1)),
                  "pieces are not in order", seed);
        packager_bytes bytes;
        packager_piece_facts facts;
        for (int i = 0; i < 2; i++) {       // a converted picture is needed for it, for which there may be no bytes yet
            result = packager_header(session, &bytes);
            wants((result == PACKAGER_OK) == (bytes.data && bytes.count > 16), "header and result differ", seed);
            wants(result == PACKAGER_OK || film.converts_picture, "no header", seed);
            free(bytes.data);
        }
        for (int i = 0, piece = film.first_piece; i < 6; i++) {
            if (any() % 5 == 0) { pipe.reads = 0; pipe.fails_at = 1 + below(20); }
            if (any() % 12 == 0) packager_rest(session);
            if (any() % 12 == 0) encoder_break(&session->painter, any() % 4 ? 0 : 1 + (int)below(3));
            result = packager_piece(session, piece, any() % 2, &bytes, &facts);
            wants(result != PACKAGER_OK || (bytes.data && bytes.count > 16 && facts.pictures + facts.sounds > 0), "OK without a piece", seed);
            wants(result >= PACKAGER_OK || !bytes.data, "a piece without OK", seed);
            wants(isfinite(facts.from) && isfinite(facts.to), "times make no sense", seed);
            wants(packager_memory(session) >= 0 && packager_memory(session) < (1LL << 31), "absurd memory", seed);
            counts[result >= PACKAGER_OK ? 7 : 8]++;
            free(bytes.data);
            piece = any() % 3 ? piece + 1 : (int)below(film.pieces + 1);
        }
        wants(isfinite(packager_describe(session).seconds), "length makes no sense", seed);
        packager_close(session);
    }
    if (has_thread) pthread_join(thread, NULL);
    free(pipe.film.data);
}

static void *watch(void *context) {
    uint64_t seen = 0;
    for (int same = 0;; sleep(1)) {
        same = current == seen ? same + 1 : 0;
        seen = current;
        if (same < 20) continue;
        fprintf(stderr, "HANGS seed %llu %s\n", (unsigned long long)seen, current_path);
        _exit(3);
    }
    return context;
}

int main(int count, char **arguments) {
    if (count < 4) { fprintf(stderr, "fuzz ROUNDS FIRST_SEED FILE...\n"); return 2; }
    int rounds = atoi(arguments[1]);
    uint64_t first = strtoull(arguments[2], NULL, 10);
    pthread_t watcher;
    pthread_create(&watcher, NULL, watch, NULL);
    for (int i = 3; i < count; i++) {
        struct film whole = load(arguments[i]);
        int64_t counts[9] = {0};
        double slowest = 0;
        snprintf(current_path, sizeof current_path, "%s", arguments[i]);
        const char *name = strrchr(arguments[i], '/');
        for (int round = 0; round < rounds; round++) {
            current = first + round;
            struct timespec a, b;
            clock_gettime(CLOCK_MONOTONIC, &a);
            one_round(whole, current, counts);
            clock_gettime(CLOCK_MONOTONIC, &b);
            double seconds = b.tv_sec - a.tv_sec + (b.tv_nsec - a.tv_nsec) / 1e9;
            if (seconds > 1) fprintf(stderr, "slow, %.1f s: seed %llu %s\n", seconds, (unsigned long long)current, current_path);
            slowest = fmax(slowest, seconds);
        }
        printf("%-28s opened %lld, needs bytes %lld, cancelled %lld, not this way %lld, broken %lld, memory %lld, no encoder %lld; pieces %lld, none %lld; slowest %.2f s\n",
               name ? name + 1 : arguments[i], counts[0], counts[1], counts[2], counts[3], counts[4], counts[5], counts[6], counts[7], counts[8], slowest);
        fflush(stdout);
        free(whole.data);
    }
    return 0;
}
