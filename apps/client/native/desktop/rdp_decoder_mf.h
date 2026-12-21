#ifndef ATERMIUS_RDP_DECODER_MF_H
#define ATERMIUS_RDP_DECODER_MF_H

#include <winpr/wtypes.h>
#include <freerdp/types.h>

#ifdef __cplusplus
extern "C" {
#endif

enum AtermGraphicsMode {
  ATERM_GRAPHICS_LEGACY,
  ATERM_GRAPHICS_AVC420,
  ATERM_GRAPHICS_AVC444,
  ATERM_GRAPHICS_AVC444_SOFTWARE,
  ATERM_GRAPHICS_AUTO,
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

typedef struct AtermGpuDesktop AtermGpuDesktop;
AtermGpuDesktop* aterm_gpu_desktop_new(UINT64 adapter_luid);
void aterm_gpu_desktop_free(AtermGpuDesktop* desktop);
void aterm_gpu_desktop_invalidate(AtermGpuDesktop* desktop);
void* aterm_gpu_desktop_snapshot(AtermGpuDesktop* desktop);
void aterm_mf_texture_scope(AtermGpuDesktop* desktop, UINT32 width, UINT32 height,
                            const RECTANGLE_16* rects, UINT32 count);

UINT32 aterm_mf_probe(void);
void aterm_mf_decode_scope(UINT32 mode, AtermDecoderStats* stats);
// Region rectangles of the RDPGFX AVC command decoded next on this thread, one
// list per H.264 bitstream in decode order (AVC444 can carry two). FreeRDP
// converts only these, so the decoder reads back only their part of each
// picture; whole_rows keeps complete rows (AVC444). Without a scope, or after
// aterm_mf_region_scope_end, whole pictures are read back.
void aterm_mf_region_scope(BOOL whole_rows, const RECTANGLE_16* rects, UINT32 count,
                           const RECTANGLE_16* aux_rects, UINT32 aux_count);
void aterm_mf_region_scope_end(void);

#ifdef __cplusplus
}
#endif

#endif
