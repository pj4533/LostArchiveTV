// Packages a film from the command line, for trying the C code on a Mac.
//   film FILE [START] [FOLDER]     with a folder: also writes the header, the pieces and a list that plays
#include "../src/internal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

struct file { FILE *file; int64_t end; long reads; int64_t bytes; int jumps; };

static int read_file(void *context, int64_t offset, uint8_t *buffer, int count) {
    struct file *f = context;
    if (llabs(offset - f->end) > (256 << 10)) f->jumps++;
    if (fseeko(f->file, offset, SEEK_SET)) return PACKAGER_NEEDS_BYTES;
    int got = (int)fread(buffer, 1, count, f->file);
    f->end = offset + got; f->bytes += got; f->reads++;
    return got;
}

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }

static void save(const char *folder, const char *name, const void *data, size_t count) {
    char path[1024];
    snprintf(path, sizeof path, "%s/%s", folder, name);
    FILE *file = fopen(path, "wb");
    if (file) { fwrite(data, 1, count, file); fclose(file); }
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: film FILE [START] [FOLDER]\n"); return 2; }
    struct file f = {.file = fopen(argv[1], "rb")};
    struct stat about;
    if (!f.file || stat(argv[1], &about)) { perror(argv[1]); return 2; }
    packager_source source = {.context = &f, .size = about.st_size, .read = read_file};
    packager_options options = {.start = argc > 2 ? atof(argv[2]) : 0, .stated_seconds = getenv("STATED") ? atof(getenv("STATED")) : 0,
                                .copies_av1 = !getenv("NO_AV1"), .converts = !getenv("COPY")};
    char message[200];
    packager_session *s;
    double begun = now();
    packager_result result = packager_open(&source, &options, &s, message, sizeof message);
    if (result != PACKAGER_OK) { printf("%s: refused %d, %s\n", argv[1], result, message); return 1; }
    packager_description d = packager_describe(s);
    printf("%s: %s %s %dx%d %.3g/s, sound %s (%s, %d tracks), %.3f s%s, start %.3f, piece %d of %d, by %s; opened in %.3f s, %lld kB, %d jumps\n",
           strrchr(argv[1], '/') ? strrchr(argv[1], '/') + 1 : argv[1], d.container, d.picture, d.width, d.height, d.pictures_per_second,
           *d.sound ? d.sound : d.lacks_sound ? "MISSING" : "none", d.copies_sound ? "copied" : "converted", d.sound_tracks, d.seconds, d.has_exact_end ? " exactly" : "", d.start,
           d.first_piece, d.pieces, d.places, now() - begun, f.bytes / 1000, f.jumps);
    const char *folder = argc > 3 ? argv[3] : NULL;
    packager_bytes bytes;
    if (packager_header(s, &bytes) != PACKAGER_OK) return 1;
    if (folder) { mkdir(folder, 0755); save(folder, "init.mp4", bytes.data, bytes.count); }
    free(bytes.data);

    char path[1024];
    snprintf(path, sizeof path, "%s/film.m3u8", folder ? folder : "");
    FILE *list = fopen(folder ? path : "/dev/null", "wb");
    if (!list) { perror(path); return 1; }
    double longest = 0;
    for (int i = 0; i < d.pieces; i++) longest = fmax(longest, packager_piece_start(s, i + 1) - packager_piece_start(s, i));
    fprintf(list, "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-TARGETDURATION:%d\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MAP:URI=\"init.mp4\"\n", (int)ceil(longest));
    if (folder && getenv("ALONE")) {        // every piece as after a jump, too
        for (int i = d.pieces - 1; i >= 0; i--) {
            packager_piece_facts facts;
            char name[40];
            snprintf(name, sizeof name, "alone%d.m4s", i);
            if (packager_piece(s, i, true, &bytes, &facts) >= PACKAGER_OK) save(folder, name, bytes.data, bytes.count);
            free(bytes.data);
        }
    }
    // First the start, then the end, then all in order: each way of getting to a piece
    for (int step = -3; step < d.pieces; step++) {
        int i = step == -3 ? d.first_piece : step == -2 ? d.pieces - 1 : step == -1 ? d.pieces / 2 : step;
        packager_piece_facts facts;
        // As when the app was in the background
        if (getenv("BREAK") && step % 3 == 0) encoder_break(&s->painter, 0);
        if (getenv("BREAK") && step % 3 == 1) packager_rest(s);
        double at = now();
        int64_t before = f.bytes; int jumps = f.jumps;
        result = packager_piece(s, i, step < 0, &bytes, &facts);
        if (step < 6 || result != PACKAGER_OK || step > d.pieces - 3)
            printf("  %s%d at %.3f: %d, %zu bytes, %d pictures %.3f-%.3f%s, %d sounds%s; %.0f ms, %lld kB, %d jumps %s\n", step < 0 ? "jump to " : "", i, packager_piece_start(s, i), result,
                   bytes.count, facts.pictures, facts.from, facts.to, facts.begins_with_keyframe ? " key" : "", facts.sounds, facts.is_last ? ", last" : "",
                   (now() - at) * 1000, (f.bytes - before) / 1000, f.jumps - jumps, result < 0 ? packager_message(s) : "");
        char name[40];
        snprintf(name, sizeof name, step < 0 ? "alone%d.m4s" : "%d.m4s", i);
        if (folder && result >= PACKAGER_OK) save(folder, name, bytes.data, bytes.count);
        // Behind the end the pieces are empty, as a list has them that was written before the end was known
        if (step >= 0 && result >= PACKAGER_OK)
            fprintf(list, "#EXTINF:%.6f,\n%d.m4s\n", fmax(1, packager_piece_start(s, i + 1) - packager_piece_start(s, i)), i);
        free(bytes.data);
    }
    fprintf(list, "#EXT-X-ENDLIST\n");
    fclose(list);
    d = packager_describe(s);
    printf("  in the end %.3f s%s, %lld kB read\n", d.seconds, d.has_exact_end ? " exactly" : "", f.bytes / 1000);
    packager_close(s);
    fclose(f.file);
    return 0;
}
