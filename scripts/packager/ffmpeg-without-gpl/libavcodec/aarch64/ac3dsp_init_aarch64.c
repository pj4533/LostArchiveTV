/* Changed for LostArchiveTV, December 2026. The original of FFmpeg 9.1 is under the GPL, although
 * FFmpeg builds it without --enable-gpl. This one leaves FFmpeg's own C functions in place, which
 * do the same work a little slower. */
#include "libavutil/attributes.h"
#include "libavcodec/ac3dsp.h"

av_cold void ff_ac3dsp_init_aarch64(AC3DSPContext *c) {}
