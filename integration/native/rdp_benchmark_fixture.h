// Included by the FreeRDP sample server prepared by prepare_rdp_benchmark.py.
#include <freerdp/server/rdpgfx.h>
#include <x264.h>

struct BenchState {
  RdpgfxServerContext* gfx;
  x264_t* encoder;
  x264_picture_t picture;
  UINT16 width, height, codec, previous_x, previous_y;
  UINT32 revision;
  BOOL ready;
};

static UINT16 bench_min(UINT16 a, UINT16 b) { return a < b ? a : b; }
static UINT16 bench_max(UINT16 a, UINT16 b) { return a > b ? a : b; }

static BYTE bench_pixel(UINT16 x, UINT16 y, UINT16 left, UINT16 top, UINT16 tag, BOOL full)
{
	if (y < 16 && x < 160)
		return (tag & (1u << (x / 16))) ? 224 : 32;
	if (full)
		return (BYTE)(36 + ((x / 32 + y / 32 + tag) % 16) * 12);
	if (x >= left && x < left + 1200 && y >= top && y < top + 720)
		return (BYTE)(100 + (((x - left) / 32 + (y - top) / 32) % 8) * 14);
	return (BYTE)(38 + (x / 64 + y / 64) % 15);
}

static BOOL bench_legacy(freerdp_peer* client, RECTANGLE_16 region, UINT16 left, UINT16 top,
                         UINT16 tag, BOOL full)
{
	testPeerContext* context = (testPeerContext*)client->context;
	const UINT16 w = region.right - region.left, h = region.bottom - region.top;
	BYTE* pixels = malloc((size_t)w * h * 3);
	if (!pixels)
		return FALSE;
	for (UINT16 y = 0; y < h; y++) {
		for (UINT16 x = 0; x < w; x++) {
			const BYTE v = bench_pixel(x + region.left, y + region.top, left, top, tag, full);
			memset(pixels + ((size_t)y * w + x) * 3, v, 3);
		}
	}
	wStream* data = test_peer_stream_init(context);
	SURFACE_BITS_COMMAND cmd = {0};
	BOOL ok = FALSE;
	if (freerdp_settings_get_bool(client->context->settings, FreeRDP_RemoteFxCodec) &&
	    stream_surface_bits_supported(client->context->settings)) {
		rfx_context_set_pixel_format(context->rfx_context, PIXEL_FORMAT_RGB24);
		const RFX_RECT rect = {.width = w, .height = h};
		ok = rfx_compose_message(context->rfx_context, data, &rect, 1, pixels, w, h, w * 3u);
		cmd.bmp.codecID = (UINT16)freerdp_settings_get_uint32(client->context->settings, FreeRDP_RemoteFxCodecId);
		cmd.cmdType = CMDTYPE_STREAM_SURFACE_BITS;
	} else if (nsc_context_set_parameters(context->nsc_context, NSC_COLOR_FORMAT, PIXEL_FORMAT_RGB24)) {
		ok = nsc_compose_message(context->nsc_context, data, pixels, w, h, w * 3u);
		cmd.bmp.codecID = (UINT16)freerdp_settings_get_uint32(client->context->settings, FreeRDP_NSCodecId);
		cmd.cmdType = CMDTYPE_SET_SURFACE_BITS;
	}
	free(pixels);
	if (!ok)
		return FALSE;
	cmd.destLeft = region.left;
	cmd.destTop = region.top;
	cmd.destRight = region.right;
	cmd.destBottom = region.bottom;
	cmd.bmp.width = w;
	cmd.bmp.height = h;
	cmd.bmp.bpp = 32;
	cmd.bmp.bitmapDataLength = (UINT32)Stream_GetPosition(data);
	cmd.bmp.bitmapData = Stream_Buffer(data);
	rdpUpdate* update = client->context->update;
	test_peer_begin_frame(client);
	ok = update->SurfaceBits(update->context, &cmd);
	test_peer_end_frame(client);
	return ok;
}

static BOOL bench_frame(freerdp_peer* client, UINT16 tag, BOOL full)
{
	testPeerContext* context = (testPeerContext*)client->context;
	struct BenchState* b = context->benchmark;
	const UINT16 left = (UINT16)(32 + (tag % 72) * 8);
	const UINT16 top = (UINT16)(96 + (tag % 24) * 8);
	const RECTANGLE_16 all = {0, 0, b->width, b->height};
	const BOOL complete = full || b->revision == 0;
	const RECTANGLE_16 moved = {bench_min(left, b->previous_x), bench_min(top, b->previous_y),
	                           bench_max(left, b->previous_x) + 1200, bench_max(top, b->previous_y) + 720};
	const RECTANGLE_16 marker = {0, 0, 160, 16};
	b->previous_x = left;
	b->previous_y = top;
	++b->revision;
	if (!b->gfx) {
		// Send the marker last so the client measures a completed picture.
		return bench_legacy(client, complete ? all : moved, left, top, tag, full) &&
		       (complete || bench_legacy(client, marker, left, top, tag, full));
	}

	for (UINT16 y = 0; y < b->height; y++) {
		BYTE* row = b->picture.img.plane[0] + (size_t)y * b->picture.img.i_stride[0];
		for (UINT16 x = 0; x < b->width; x++)
			row[x] = bench_pixel(x, y, left, top, tag, full);
	}
	b->picture.i_pts = b->revision;
	x264_nal_t* nals = NULL;
	int count = 0;
	x264_picture_t output;
	const int bytes = x264_encoder_encode(b->encoder, &nals, &count, &b->picture, &output);
	if (bytes <= 0 || !count)
		return FALSE;

	RECTANGLE_16 regions[] = {complete ? all : moved, marker};
	RDPGFX_H264_QUANT_QUALITY quant[2] = {0};
	RDPGFX_AVC420_BITMAP_STREAM stream = {
		.meta = {.numRegionRects = complete ? 1u : 2u, .regionRects = regions, .quantQualityVals = quant},
		.length = (UINT32)bytes, .data = nals[0].p_payload
	};
	RDPGFX_AVC444_BITMAP_STREAM avc444 = {.LC = 1, .bitstream = {stream}};
	RDPGFX_SURFACE_COMMAND command = {
		.surfaceId = 1, .codecId = b->codec, .format = PIXEL_FORMAT_BGRX32,
		.right = b->width, .bottom = b->height, .width = b->width, .height = b->height,
		.length = (UINT32)bytes, .extra = b->codec == RDPGFX_CODECID_AVC420 ? (void*)&stream : (void*)&avc444
	};
	RDPGFX_START_FRAME_PDU start = {.frameId = b->revision};
	RDPGFX_END_FRAME_PDU end = {.frameId = b->revision};
	return b->gfx->SurfaceFrameCommand(b->gfx, &command, &start, &end) == CHANNEL_RC_OK;
}

static UINT bench_caps(RdpgfxServerContext* gfx, const RDPGFX_CAPS_ADVERTISE_PDU* offer)
{
	testPeerContext* context = (testPeerContext*)gfx->rdpcontext;
	struct BenchState* b = context->benchmark;
	const RDPGFX_CAPSET* cap = NULL;
	const RDPGFX_CAPSET* avc420 = NULL;
	const char* mode = getenv("ATERMIUS_RDP_BENCH");
	const BOOL force_avc420 = mode && strcmp(mode, "avc420") == 0;
	for (UINT16 i = 0; i < offer->capsSetCount; i++) {
		const RDPGFX_CAPSET* p = &offer->capsSets[i];
		if (!force_avc420 && p->version >= RDPGFX_CAPVERSION_102 &&
		    p->version <= RDPGFX_CAPVERSION_107 &&
		    !(p->flags & RDPGFX_CAPS_FLAG_AVC_DISABLED) && (!cap || p->version > cap->version))
			cap = p;
		if (p->version == RDPGFX_CAPVERSION_81 && (p->flags & RDPGFX_CAPS_FLAG_AVC420_ENABLED))
			avc420 = p;
	}
	b->codec = cap ? RDPGFX_CODECID_AVC444v2 : RDPGFX_CODECID_AVC420;
	if (!cap) cap = avc420;
	if (!cap)
		return ERROR_NOT_SUPPORTED;
	fprintf(stderr, "fixture: 8.1 AVC420=%d selected=0x%x flags=0x%x codec=0x%x autodetect=%d multitransport=%d\n",
	        avc420 != NULL, cap->version, cap->flags, b->codec,
	        freerdp_settings_get_bool(gfx->rdpcontext->settings, FreeRDP_NetworkAutoDetect),
	        freerdp_settings_get_bool(gfx->rdpcontext->settings, FreeRDP_SupportMultitransport));
	RDPGFX_CAPSET selected = *cap;
	RDPGFX_CAPS_CONFIRM_PDU confirm = {.capsSet = &selected};
	MONITOR_DEF monitor = {.right = b->width - 1, .bottom = b->height - 1, .flags = 1};
	RDPGFX_RESET_GRAPHICS_PDU reset = {.width = b->width, .height = b->height,
	                                  .monitorCount = 1, .monitorDefArray = &monitor};
	RDPGFX_CREATE_SURFACE_PDU surface = {.surfaceId = 1, .width = b->width, .height = b->height,
	                                    .pixelFormat = GFX_PIXEL_FORMAT_XRGB_8888};
	RDPGFX_MAP_SURFACE_TO_OUTPUT_PDU map = {.surfaceId = 1};
	UINT rc = gfx->CapsConfirm(gfx, &confirm);
	if (!rc) rc = gfx->ResetGraphics(gfx, &reset);
	if (!rc) rc = gfx->CreateSurface(gfx, &surface);
	if (!rc) rc = gfx->MapSurfaceToOutput(gfx, &map);
	if (rc) return rc;

	x264_param_t param;
	if (x264_param_default_preset(&param, "ultrafast", "zerolatency") < 0)
		return ERROR_INTERNAL_ERROR;
	param.i_width = b->width;
	param.i_height = b->height;
	param.i_fps_num = 30;
	param.i_fps_den = 1;
	param.b_repeat_headers = 1;
	param.b_annexb = 1;
	param.vui.b_fullrange = 1;
	param.i_threads = 2;
	if (x264_param_apply_profile(&param, "baseline") < 0 ||
	    x264_picture_alloc(&b->picture, X264_CSP_I420, b->width, b->height) < 0)
		return ERROR_INTERNAL_ERROR;
	for (int plane = 1; plane <= 2; plane++)
		memset(b->picture.img.plane[plane], 128, (size_t)b->picture.img.i_stride[plane] * (b->height / 2));
	b->encoder = x264_encoder_open(&param);
	if (!b->encoder) return ERROR_INTERNAL_ERROR;
	b->ready = TRUE;
	return bench_frame(gfx->rdpcontext->peer, 0, FALSE) ? CHANNEL_RC_OK : ERROR_INTERNAL_ERROR;
}

static BOOL bench_start(freerdp_peer* peer)
{
	testPeerContext* context = (testPeerContext*)peer->context;
	struct BenchState* b = calloc(1, sizeof(*b));
	if (!b) return FALSE;
	context->benchmark = b;
	const UINT32 w = freerdp_settings_get_uint32(peer->context->settings, FreeRDP_DesktopWidth);
	const UINT32 h = freerdp_settings_get_uint32(peer->context->settings, FreeRDP_DesktopHeight);
	if (w != 1920 || h != 1080) return FALSE;
	b->width = (UINT16)w;
	b->height = (UINT16)h;
	b->ready = !freerdp_settings_get_bool(peer->context->settings, FreeRDP_SupportGraphicsPipeline);
	return !b->ready || bench_frame(peer, 0, FALSE);
}

static BOOL bench_open(freerdp_peer* peer)
{
	testPeerContext* c = (testPeerContext*)peer->context;
	struct BenchState* b = c->benchmark;
	if (!b || b->ready || b->gfx) return TRUE;
	b->gfx = rdpgfx_server_context_new(c->vcm);
	if (!b->gfx) return FALSE;
	b->gfx->rdpcontext = peer->context;
	b->gfx->CapsAdvertise = bench_caps;
	return b->gfx->Open(b->gfx);
}

static void bench_free(testPeerContext* context)
{
	struct BenchState* b = context->benchmark;
	if (!b) return;
	if (b->gfx) rdpgfx_server_context_free(b->gfx);
	if (b->encoder) x264_encoder_close(b->encoder);
	if (b->picture.img.plane[0]) x264_picture_clean(&b->picture);
	free(b);
}
