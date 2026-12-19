#include <stdio.h>
#include <string.h>

#include <freerdp/codec/h264.h>
#include <freerdp/codec/color.h>
#include "rdp_decoder_mf.h"

// Baseline Annex B, 128x96 I420, neutral chroma. The P-frame needs the IDR.
static const BYTE idr[] = {
  0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xc0, 0x0b, 0xda, 0x08, 0x36, 0x84,
  0x00, 0x00, 0x03, 0x00, 0x04, 0x00, 0x00, 0x03, 0x01, 0xe2, 0x3c, 0x50,
  0xaa, 0x80, 0x00, 0x00, 0x00, 0x01, 0x68, 0xce, 0x0f, 0xc8, 0x00, 0x00,
  0x01, 0x65, 0x88, 0x84, 0x3a, 0x26, 0x28, 0x00, 0x08, 0x8c, 0xc9, 0xc9,
  0xc9, 0xc9, 0xc9, 0xc9, 0xc9, 0xd7, 0x5d, 0x75, 0xd7, 0x5d, 0x75, 0xd7,
  0x5d, 0x75, 0xd7, 0x5d, 0x75, 0xd7, 0x5d, 0x75, 0xd7, 0x5d, 0x75, 0xd7,
  0x5d, 0x75, 0xd7, 0x5d, 0x75, 0xd7, 0x5d, 0x75, 0xd7, 0x5d, 0x75, 0xe0,
};
static const BYTE predicted[] = {
  0x00, 0x00, 0x00, 0x01, 0x41, 0x9a, 0x20, 0x7a, 0x89, 0xc5, 0x00, 0x01,
  0x17, 0xec, 0x4f, 0x89, 0xf1, 0x3e, 0x27, 0xc4, 0xf8, 0x9f, 0x13, 0xe7,
  0xf3, 0xf9, 0xfc, 0xfe, 0x7f, 0x3f, 0x9f, 0xcf, 0xe7, 0xf3, 0xf9, 0xfc,
  0xfe, 0x7f, 0x3f, 0x9f, 0xcf, 0xe7, 0xf3, 0xf9, 0xfc, 0xfe, 0x7f, 0x3f,
  0x9f, 0xcf, 0xe7, 0xf3, 0xf9, 0xfc, 0xfe, 0x7f, 0x3f, 0x9f, 0xcf, 0xe7,
  0xf3, 0xf9, 0xfc, 0xfe, 0x7f, 0x3f, 0x9f, 0xcf, 0xe0,
};

enum { WIDTH = 128, HEIGHT = 96, STRIDE = WIDTH * 4 };
static BYTE pixels[STRIDE * HEIGHT];
static const RECTANGLE_16 full = {0, 0, WIDTH, HEIGHT};
static const RECTANGLE_16 center = {32, 16, 96, 80};

static BOOL read_luma(UINT32 x, UINT32 y, BYTE minimum, BYTE maximum) {
  const BYTE* pixel = &pixels[y * STRIDE + x * 4];
  return pixel[0] >= minimum && pixel[0] <= maximum &&
         pixel[1] >= minimum && pixel[1] <= maximum &&
         pixel[2] >= minimum && pixel[2] <= maximum;
}

static BOOL test_decode(UINT32 mode, UINT32 codec, BOOL require_hardware) {
  BOOL ok = FALSE;
  AtermDecoderStats stats = {0};
  H264_CONTEXT* decoder = h264_context_new(FALSE);
  if (!decoder || !h264_context_reset(decoder, WIDTH, HEIGHT)) goto done;
  memset(pixels, 0, sizeof(pixels));
  aterm_mf_decode_scope(mode, &stats);

  if (codec == RDPGFX_CODECID_AVC420) {
    if (avc420_decompress(decoder, idr, sizeof(idr), pixels, PIXEL_FORMAT_BGRA32,
                          STRIDE, WIDTH, HEIGHT, &full, 1) < 0 ||
        !read_luma(1, 1, 35, 85))
      goto done;
    if (avc420_decompress(decoder, predicted, sizeof(predicted), pixels, PIXEL_FORMAT_BGRA32,
                          STRIDE, WIDTH, HEIGHT, &center, 1) < 0)
      goto done;
  } else {
    if (avc444_decompress(decoder, 1, &full, 1, idr, sizeof(idr), NULL, 0, NULL, 0,
                          pixels, PIXEL_FORMAT_BGRA32, STRIDE, WIDTH, HEIGHT, codec) < 0 ||
        !read_luma(1, 1, 35, 85))
      goto done;
    if (avc444_decompress(decoder, 1, &center, 1, predicted, sizeof(predicted), NULL, 0, NULL, 0,
                          pixels, PIXEL_FORMAT_BGRA32, STRIDE, WIDTH, HEIGHT, codec) < 0)
      goto done;
  }

  ok = read_luma(1, 1, 35, 85) && read_luma(48, 48, 160, 215) &&
       stats.hardware_frames + stats.software_frames + stats.other_gpu_frames == 2 &&
       !stats.error && (!require_hardware || stats.hardware_frames == 2) &&
       (mode != ATERM_GRAPHICS_AVC444_SOFTWARE || stats.software_frames == 2);

done:
  aterm_mf_decode_scope(ATERM_GRAPHICS_LEGACY, NULL);
  h264_context_free(decoder);
  printf("mode=%u codec=0x%x backend=%u dxva=%u software=%u other_gpu=%u "
         "mf=0x%08x d3d=0x%08x outer=%u center=%u %s\n",
         mode, codec, stats.backend, stats.hardware_frames, stats.software_frames,
         stats.other_gpu_frames, stats.error, stats.hardware_init_error,
         pixels[4 * (WIDTH + 1)], pixels[4 * (48 * WIDTH + 48)], ok ? "PASS" : "FAIL");
  return ok;
}

int main(int argc, char** argv) {
  const BOOL require_hardware = argc == 2 && strcmp(argv[1], "--require-dxva") == 0;
  if (argc != 1 && !require_hardware) return 2;
  const UINT32 probe = aterm_mf_probe();
  if (probe) {
    fprintf(stderr, "Media Foundation probe failed: 0x%08x\n", probe);
    return 1;
  }

  BOOL ok = TRUE;
  ok &= test_decode(ATERM_GRAPHICS_AVC444_SOFTWARE, RDPGFX_CODECID_AVC420, FALSE);
  ok &= test_decode(ATERM_GRAPHICS_AVC444_SOFTWARE, RDPGFX_CODECID_AVC444, FALSE);
  ok &= test_decode(ATERM_GRAPHICS_AVC444_SOFTWARE, RDPGFX_CODECID_AVC444v2, FALSE);
  ok &= test_decode(ATERM_GRAPHICS_AVC420, RDPGFX_CODECID_AVC420, require_hardware);
  ok &= test_decode(ATERM_GRAPHICS_AUTO, RDPGFX_CODECID_AVC420, require_hardware);
  ok &= test_decode(ATERM_GRAPHICS_AUTO, RDPGFX_CODECID_AVC444, require_hardware);
  ok &= test_decode(ATERM_GRAPHICS_AUTO, RDPGFX_CODECID_AVC444v2, require_hardware);
  return ok ? 0 : 1;
}
