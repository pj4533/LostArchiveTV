// Turns drawn pictures into H.264 with the encoder of the system. FFmpeg's own way to it hands over pictures without
// ever waiting, so that a whole piece of them piles up, and it cannot be used again after its end.
#include "internal.h"

#include <VideoToolbox/VideoToolbox.h>
#include <dispatch/dispatch.h>
#include <libavutil/intreadwrite.h>
#include <pthread.h>

/// Pictures that the encoder holds at a time. More only cost memory.
#define MOST_WAITING 16
/// Nothing takes this long. An encoder that says nothing for so long never will.
#define MOST_SECONDS 10
/// Bits for each dot. The bytes only go from memory to the player, so there is no reason to be sparing.
#define BITS_PER_DOT 0.25
#define LEAST_BITS 2000000
#define MOST_BITS 15000000

struct encoder {
    VTCompressionSessionRef session;
    int width, height;
    int64_t clock, last_time;       // its own times always go forward, whatever is encoded after a jump
    // Filled on threads of the system
    pthread_mutex_t lock;
    pthread_cond_t changed;
    int waiting;
    OSStatus failure;
    bool has_no_memory;
    AVPacket *done[MOST_WAITING * 2];
    int done_count;
    uint8_t *parameters;            // the box `avcC`
    size_t parameters_count;
    bool has_changed;               // a later picture came with other parameters
    // Finishing happens on a queue, because nothing can make the system return from it
    dispatch_queue_t queue;
    bool is_finishing, is_stuck;
    bool is_abandoned;              // whoever finishes also cleans up
};

static packager_result lost(packager_session *s, OSStatus status, const char *what) {
    return fail(s, PACKAGER_NO_ENCODER, "%s: %d", what, (int)status);
}

// ---- What comes out -------------------------------------------------------------------------------------

static bool is_same(const uint8_t *one, size_t one_count, const uint8_t *other, size_t other_count) {
    return one_count == other_count && !memcmp(one, other, one_count);
}

static void keep_parameters(struct encoder *e, CMFormatDescriptionRef format) {
    if (!format) return;
    CFDictionaryRef atoms = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
    CFDataRef box = atoms ? CFDictionaryGetValue(atoms, CFSTR("avcC")) : NULL;
    if (!box || CFGetTypeID(box) != CFDataGetTypeID() || CFDataGetLength(box) < 7) return;
    if (e->parameters) {
        e->has_changed = e->has_changed || !is_same(e->parameters, e->parameters_count, CFDataGetBytePtr(box), (size_t)CFDataGetLength(box));
        return;
    }
    e->parameters_count = (size_t)CFDataGetLength(box);
    e->parameters = av_mallocz(e->parameters_count + AV_INPUT_BUFFER_PADDING_SIZE);
    if (e->parameters) memcpy(e->parameters, CFDataGetBytePtr(box), e->parameters_count);
    else e->has_no_memory = true;       // without them nobody could tell whether the header fits
}

static bool is_keyframe(CMSampleBufferRef sample) {
    CFArrayRef all = CMSampleBufferGetSampleAttachmentsArray(sample, false);
    CFDictionaryRef about = all && CFArrayGetCount(all) ? CFArrayGetValueAtIndex(all, 0) : NULL;
    CFBooleanRef depends = about ? CFDictionaryGetValue(about, kCMSampleAttachmentKey_NotSync) : NULL;
    return !depends || !CFBooleanGetValue(depends);
}

static AVPacket *packet_from(CMSampleBufferRef sample, int64_t time) {
    CMBlockBufferRef bytes = CMSampleBufferGetDataBuffer(sample);
    size_t count = bytes ? CMBlockBufferGetDataLength(bytes) : 0;
    AVPacket *packet = count && count < MOST_PIECE_BYTES ? av_packet_alloc() : NULL;
    if (!packet) return NULL;
    if (av_new_packet(packet, (int)count) < 0 || CMBlockBufferCopyDataBytes(bytes, 0, count, packet->data)) av_packet_free(&packet);
    if (!packet) return NULL;
    packet->pts = packet->dts = time;
    if (is_keyframe(sample)) packet->flags |= AV_PKT_FLAG_KEY;
    return packet;
}

/// - Parameter picture: the time of the picture on the clock of the film.
static void take(void *context, void *picture, OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample) {
    struct encoder *e = context;
    AVPacket *packet = status == noErr && sample ? packet_from(sample, (int64_t)(intptr_t)picture) : NULL;
    pthread_mutex_lock(&e->lock);
    if (status != noErr) e->failure = status;
    else if (sample && !packet) e->has_no_memory = true;
    if (packet) {
        if (packet->flags & AV_PKT_FLAG_KEY) keep_parameters(e, CMSampleBufferGetFormatDescription(sample));
        if (e->done_count < (int)(sizeof e->done / sizeof *e->done)) e->done[e->done_count++] = packet;
        else { av_packet_free(&packet); e->has_no_memory = true; }
    }
    e->waiting--;
    pthread_cond_signal(&e->changed);
    pthread_mutex_unlock(&e->lock);
}

static struct timespec deadline(void) {
    struct timespec until;
    clock_gettime(CLOCK_REALTIME, &until);
    until.tv_sec += MOST_SECONDS;
    return until;
}

/// Moves what is done into the queue of the session, and waits until the encoder holds at most `most` pictures.
static packager_result collect(packager_session *s, int most) {
    struct encoder *e = s->painter.encoder;
    packager_result result = PACKAGER_OK;
    pthread_mutex_lock(&e->lock);
    for (;;) {
        for (int i = 0; i < e->done_count; i++) {
            AVPacket *packet = e->done[i];
            packet->time_base = s->picture.out;
            packet->stream_index = 0;
            packet->pos = -1;
            if (result != PACKAGER_OK) av_packet_free(&packet);
            else if (queue_add(&s->pictures, packet, packet->pts) != PACKAGER_OK) result = fail(s, PACKAGER_NO_MEMORY, "no memory for encoded pictures");
        }
        e->done_count = 0;
        if (result != PACKAGER_OK) break;
        if (e->failure) { result = lost(s, e->failure, "the encoder stopped"); break; }
        if (e->has_no_memory) { result = fail(s, PACKAGER_NO_MEMORY, "no memory for an encoded picture"); break; }
        if (e->waiting <= most) break;
        struct timespec until = deadline();
        if (pthread_cond_timedwait(&e->changed, &e->lock, &until)) { result = lost(s, 0, "the encoder says nothing"); break; }
    }
    pthread_mutex_unlock(&e->lock);
    return result;
}

// ---- The encoder ----------------------------------------------------------------------------------------

static void set_number(VTCompressionSessionRef session, CFStringRef key, double value) {
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberDoubleType, &value);
    if (!number) return;
    VTSessionSetProperty(session, key, number);
    CFRelease(number);
}

static CFStringRef matrix_name(enum AVColorSpace matrix) {
    switch (matrix) {
        case AVCOL_SPC_BT709: return kCVImageBufferYCbCrMatrix_ITU_R_709_2;
        case AVCOL_SPC_BT2020_NCL: return kCVImageBufferYCbCrMatrix_ITU_R_2020;
        case AVCOL_SPC_SMPTE240M: return kCVImageBufferYCbCrMatrix_SMPTE_240M_1995;
        default: return kCVImageBufferYCbCrMatrix_ITU_R_601_4;
    }
}

static CFStringRef primaries_name(enum AVColorPrimaries primaries) {
    switch (primaries) {
        case AVCOL_PRI_BT470BG: return kCVImageBufferColorPrimaries_EBU_3213;
        case AVCOL_PRI_SMPTE170M: return kCVImageBufferColorPrimaries_SMPTE_C;
        case AVCOL_PRI_BT2020: return kCVImageBufferColorPrimaries_ITU_R_2020;
        case AVCOL_PRI_SMPTE432: return kCVImageBufferColorPrimaries_P3_D65;
        default: return kCVImageBufferColorPrimaries_ITU_R_709_2;
    }
}

static CFStringRef transfer_name(enum AVColorTransferCharacteristic transfer) {
    switch (transfer) {
        case AVCOL_TRC_SMPTE2084: return kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ;
        case AVCOL_TRC_ARIB_STD_B67: return kCVImageBufferTransferFunction_ITU_R_2100_HLG;
        default: return kCVImageBufferTransferFunction_ITU_R_709_2;
    }
}

static CFDictionaryRef buffer_wishes(int width, int height) {
    int kind = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    const void *keys[] = {kCVPixelBufferPixelFormatTypeKey, kCVPixelBufferWidthKey, kCVPixelBufferHeightKey, kCVPixelBufferIOSurfacePropertiesKey};
    const void *values[] = {CFNumberCreate(NULL, kCFNumberIntType, &kind), CFNumberCreate(NULL, kCFNumberIntType, &width),
                            CFNumberCreate(NULL, kCFNumberIntType, &height),
                            CFDictionaryCreate(NULL, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks)};
    CFDictionaryRef wishes = CFDictionaryCreate(NULL, keys, values, 4, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    for (int i = 0; i < 4; i++) if (values[i]) CFRelease(values[i]);
    return wishes;
}

static void destroy(struct encoder *e) {
    if (e->session) {
        VTCompressionSessionInvalidate(e->session);
        CFRelease(e->session);
    }
    if (e->queue) dispatch_release(e->queue);
    for (int i = 0; i < e->done_count; i++) av_packet_free(&e->done[i]);
    av_free(e->parameters);
    pthread_cond_destroy(&e->changed);
    pthread_mutex_destroy(&e->lock);
    av_free(e);
}

static void finish_on_queue(void *context) {
    struct encoder *e = context;
    OSStatus status = VTCompressionSessionCompleteFrames(e->session, kCMTimeInvalid);
    pthread_mutex_lock(&e->lock);
    if (status && !e->failure) e->failure = status;
    e->is_finishing = false;
    bool is_abandoned = e->is_abandoned;
    pthread_cond_broadcast(&e->changed);
    pthread_mutex_unlock(&e->lock);
    if (is_abandoned) destroy(e);
}

/// Waits until the encoder has given everything out. Nothing calls back after this.
/// - Returns: false when it never does. Then it is only good for `encoder_close`.
static bool finish(struct encoder *e) {
    pthread_mutex_lock(&e->lock);
    if (!e->is_finishing) {
        e->is_finishing = true;
        dispatch_async_f(e->queue, e, finish_on_queue);
    }
    struct timespec until = deadline();
    while (e->is_finishing && !e->is_stuck) e->is_stuck = pthread_cond_timedwait(&e->changed, &e->lock, &until);
    bool is_finished = !e->is_finishing;
    pthread_mutex_unlock(&e->lock);
    return is_finished;
}

void encoder_close(struct painter *painter) {
    struct encoder *e = painter->encoder;
    if (!e) return;
    painter->encoder = NULL;
    if (e->session && !finish(e)) {
        // It is still in the hands of the system. If that ever returns, the rest is done there
        pthread_mutex_lock(&e->lock);
        bool is_stuck = e->is_abandoned = e->is_finishing;
        pthread_mutex_unlock(&e->lock);
        if (is_stuck) return;
    }
    destroy(e);
}

void encoder_discard(struct painter *painter) {
    struct encoder *e = painter->encoder;
    if (!e || (!e->waiting && !e->done_count)) return;      // only the thread of the session makes them more
    if (!finish(e)) { encoder_close(painter); return; }
    pthread_mutex_lock(&e->lock);
    for (int i = 0; i < e->done_count; i++) av_packet_free(&e->done[i]);
    e->done_count = 0;
    pthread_mutex_unlock(&e->lock);
}

static packager_result open_encoder(packager_session *s) {
    struct painter *painter = &s->painter;
    if (painter->refusals > 0) { painter->refusals--; return lost(s, 0, "no encoder, for a test"); }
    struct encoder *e = painter->encoder = av_mallocz(sizeof *e);
    if (!e) return fail(s, PACKAGER_NO_MEMORY, "no memory for the encoder");
    pthread_mutex_init(&e->lock, NULL);
    pthread_cond_init(&e->changed, NULL);
    e->queue = dispatch_queue_create("PackagerEncoder", NULL);
    e->width = painter->width;
    e->height = painter->height;
    CFDictionaryRef wishes = buffer_wishes(e->width, e->height);
    OSStatus status = VTCompressionSessionCreate(NULL, e->width, e->height, kCMVideoCodecType_H264, NULL, wishes, NULL, take, e, &e->session);
    if (wishes) CFRelease(wishes);
    if (status) { encoder_close(painter); return lost(s, status, "no encoder"); }

    double rate = fmin(60, fmax(5, 1 / s->frame));
    double bits = fmin(MOST_BITS, fmax(LEAST_BITS, BITS_PER_DOT * e->width * e->height * rate));
    VTCompressionSessionRef session = e->session;
    // Not all encoders know all of these, and none of them is needed
    VTSessionSetProperty(session, kVTCompressionPropertyKey_RealTime, kCFBooleanFalse);
    VTSessionSetProperty(session, kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel);
    // Pictures come out in the order in which they are shown. Each piece can then begin at any of them.
    VTSessionSetProperty(session, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);
    VTSessionSetProperty(session, kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue);
    set_number(session, kVTCompressionPropertyKey_ExpectedFrameRate, rate);
    set_number(session, kVTCompressionPropertyKey_AverageBitRate, bits);
    set_number(session, kVTCompressionPropertyKey_MaxKeyFrameInterval, 100000);
    VTSessionSetProperty(session, kVTCompressionPropertyKey_ColorPrimaries, primaries_name(painter->colours.primaries));
    VTSessionSetProperty(session, kVTCompressionPropertyKey_TransferFunction, transfer_name(painter->colours.transfer));
    VTSessionSetProperty(session, kVTCompressionPropertyKey_YCbCrMatrix, matrix_name(painter->colours.matrix));
    status = VTCompressionSessionPrepareToEncodeFrames(session);
    if (status) { encoder_close(painter); return lost(s, status, "the encoder does not begin"); }
    return PACKAGER_OK;
}

packager_result encoder_draw(packager_session *s, AVFrame *frame, int64_t time, bool is_key) {
    struct painter *painter = &s->painter;
    packager_result result = painter->encoder ? collect(s, MOST_WAITING - 1) : open_encoder(s);
    if (result != PACKAGER_OK) return result;
    struct encoder *e = painter->encoder;

    CVPixelBufferPoolRef pool = VTCompressionSessionGetPixelBufferPool(e->session);
    CVPixelBufferRef buffer = NULL;
    if (!pool) return lost(s, kVTInvalidSessionErr, "the encoder is gone");
    CVReturn made = CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &buffer);
    if (made || !buffer) return fail(s, PACKAGER_NO_MEMORY, "no memory for a picture to encode: %d", (int)made);
    int error = AVERROR(ENOMEM);
    if (!CVPixelBufferLockBaseAddress(buffer, 0)) {
        uint8_t *planes[2] = {CVPixelBufferGetBaseAddressOfPlane(buffer, 0), CVPixelBufferGetBaseAddressOfPlane(buffer, 1)};
        int lines[2] = {(int)CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), (int)CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)};
        if (planes[0] && planes[1]) error = shape_draw(s, frame, planes, lines, e->width, e->height);
        CVPixelBufferUnlockBaseAddress(buffer, 0);
    }
    if (error < 0) {
        CVPixelBufferRelease(buffer);
        return error == AVERROR(ENOMEM) ? fail(s, PACKAGER_NO_MEMORY, "no memory for drawing") : PACKAGER_NOT_THIS_WAY;
    }
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, primaries_name(painter->colours.primaries), kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, transfer_name(painter->colours.transfer), kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, matrix_name(painter->colours.matrix), kCVAttachmentMode_ShouldPropagate);

    int64_t frame_units = FFMAX(1, units_of(s->frame, s->picture.out)), step = time - e->last_time;
    if (step <= 0 || step > 10 * (int64_t)s->picture.out.den) step = frame_units;
    e->clock += step;
    e->last_time = time;
    const void *key = kVTEncodeFrameOptionKey_ForceKeyFrame, *yes = kCFBooleanTrue;
    CFDictionaryRef wishes = is_key ? CFDictionaryCreate(NULL, &key, &yes, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks) : NULL;
    pthread_mutex_lock(&e->lock);
    e->waiting++;
    pthread_mutex_unlock(&e->lock);
    OSStatus status = VTCompressionSessionEncodeFrame(e->session, buffer, CMTimeMake(e->clock, s->picture.out.den), kCMTimeInvalid,
                                                      wishes, (void *)(intptr_t)time, NULL);
    if (wishes) CFRelease(wishes);
    CVPixelBufferRelease(buffer);
    if (status) {
        pthread_mutex_lock(&e->lock);
        e->waiting--;
        pthread_mutex_unlock(&e->lock);
        return lost(s, status, "the encoder refuses a picture");
    }
    return PACKAGER_OK;
}

packager_result encoder_finish(packager_session *s) {
    struct encoder *e = s->painter.encoder;
    if (!e) return PACKAGER_OK;
    if (!finish(e)) return lost(s, 0, "the encoder does not finish");
    packager_result result = collect(s, 0);
    if (result != PACKAGER_OK) return result;
    // The player has the header. What was encoded with other parameters would be noise to it
    const AVCodecParameters *output = s->picture.output;
    bool is_other = s->header && e->parameters && !is_same(e->parameters, e->parameters_count, output->extradata, (size_t)output->extradata_size);
    return e->has_changed || is_other ? lost(s, 0, "the encoder is of another kind than the first one") : PACKAGER_OK;
}

const uint8_t *encoder_parameters(const struct painter *painter, size_t *count) {
    *count = painter->encoder ? painter->encoder->parameters_count : 0;
    return *count ? painter->encoder->parameters : NULL;
}

int64_t encoder_bytes(const struct painter *painter) {
    const struct encoder *e = painter->encoder;
    return e ? (int64_t)e->width * e->height * 3 / 2 * MOST_WAITING : 0;
}

void encoder_break(struct painter *painter, int refusals) {
    painter->refusals = refusals;
    if (painter->encoder && painter->encoder->session) VTCompressionSessionInvalidate(painter->encoder->session);
}
