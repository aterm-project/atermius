#ifndef ATERMIUS_RDP_DECODER_MF_H
#define ATERMIUS_RDP_DECODER_MF_H

#include <winpr/wtypes.h>

#ifdef __cplusplus
extern "C" {
#endif

enum AtermGraphicsMode {
  ATERM_GRAPHICS_LEGACY,
  ATERM_GRAPHICS_AVC420,
  ATERM_GRAPHICS_AVC444,
  ATERM_GRAPHICS_AVC444_SOFTWARE,
};

enum AtermDecoderBackend {
  ATERM_DECODER_NONE,
  ATERM_DECODER_MF_SOFTWARE,
  ATERM_DECODER_MF_DXVA,
  ATERM_DECODER_MF_GPU_SURFACE,
};

typedef struct {
  UINT32 backend, hardware_frames, software_frames, other_gpu_frames;
  UINT32 error, hardware_init_error;
} AtermDecoderStats;

UINT32 aterm_mf_probe(void);
void aterm_mf_decode_scope(UINT32 mode, AtermDecoderStats* stats);

#ifdef __cplusplus
}
#endif

#endif
