#include "Packager.h"

#include <pthread.h>
#include <stdio.h>

#include <dav1d/dav1d.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/bprint.h>

static char *text = "";

static void write_text(void) {
    AVBPrint out;
    av_bprint_init(&out, 0, AV_BPRINT_SIZE_UNLIMITED);
    av_bprintf(&out, "FFmpeg %s\nlicence: %s\nconfigure: %s\ndav1d %s\n", av_version_info(),
               avcodec_license(), avcodec_configuration(), dav1d_version());

    void *place = NULL;
    av_bprintf(&out, "readers:");
    for (const AVInputFormat *reader; (reader = av_demuxer_iterate(&place));)
        av_bprintf(&out, " %s", reader->name);

    place = NULL;
    av_bprintf(&out, "\ndecoders:");
    for (const AVCodec *codec; (codec = av_codec_iterate(&place));)
        if (av_codec_is_decoder(codec)) av_bprintf(&out, " %s", codec->name);

    place = NULL;
    av_bprintf(&out, "\nencoders:");
    for (const AVCodec *codec; (codec = av_codec_iterate(&place));)
        if (av_codec_is_encoder(codec)) av_bprintf(&out, " %s", codec->name);

    char *finished = NULL;
    // Without memory for a few kilobytes the text stays empty, which callers read as "unknown".
    if (av_bprint_finalize(&out, &finished) >= 0 && finished) text = finished;
}

const char *packager_configuration(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, write_text);
    return text;
}
