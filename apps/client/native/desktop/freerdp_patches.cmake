# Small, auditable FreeRDP 3.33.0 source patches, applied once to the pinned
# tarball (see CMakeLists.txt PATCH_COMMAND). Each patch is idempotent and
# fails loudly if upstream text changed.
if(NOT FREERDP_SOURCE)
  message(FATAL_ERROR "FREERDP_SOURCE is required")
endif()

function(atermius_patch file old new)
  set(path "${FREERDP_SOURCE}/${file}")
  file(READ "${path}" code)
  string(FIND "${code}" "${new}" already)
  if(NOT already EQUAL -1)
    return()
  endif()
  string(FIND "${code}" "${old}" found)
  if(found EQUAL -1)
    message(FATAL_ERROR "FreeRDP ${file} changed; review the Atermius patch")
  endif()
  string(REPLACE "${old}" "${new}" code "${code}")
  file(WRITE "${path}" "${code}")
endfunction()

# 1. rdpecam on Windows: no V4L requirement. The capture HAL is provided by
#    atermius_rdp (camera_mf.c, Media Foundation) through the addin provider.
atermius_patch(channels/rdpecam/client/CMakeLists.txt
  "if(NOT ANDROID AND NOT APPLE)\n  find_package(V4L)"
  "if(NOT ANDROID AND NOT APPLE AND NOT WIN32)\n  find_package(V4L)")

# 2. rdpecam passthrough without FFmpeg. When the camera already produces the
#    negotiated format (MJPG/YUY2/NV12...), samples are copied unchanged, which
#    FreeRDP's own converter also does. Only the unused codec context setup
#    required FFmpeg; skip it for passthrough.
atermius_patch(channels/rdpecam/client/encoding.c
  "BOOL ecam_encoder_context_init(CameraDeviceStream* stream)\n{\n\tif (!ecam_init_video_context(stream))\n\t\treturn FALSE;"
  "BOOL ecam_encoder_context_init(CameraDeviceStream* stream)\n{\n\t/* atermius: raw/MJPG passthrough needs no codec context */\n\tif ((ecamToVideoFormat(streamInputFormat(stream)) != FREERDP_VIDEO_FORMAT_NONE) &&\n\t    (streamInputFormat(stream) == streamOutputFormat(stream)))\n\t\treturn TRUE;\n\n\tif (!ecam_init_video_context(stream))\n\t\treturn FALSE;")
atermius_patch(channels/rdpecam/client/encoding.c
  "\tif (!ecam_encoder_context_init(stream))\n\t\treturn FALSE;\n\n\treturn freerdp_video_sample_convert("
  "\tif (!ecam_encoder_context_init(stream))\n\t\treturn FALSE;\n\n\t/* atermius: passthrough without a codec context */\n\tif ((inputFormat != FREERDP_VIDEO_FORMAT_NONE) && (inputFormat == outputFormat))\n\t{\n\t\tif (!Stream_EnsureRemainingCapacity(output, srcSize))\n\t\t\treturn FALSE;\n\t\tStream_Write(output, srcData, srcSize);\n\t\treturn TRUE;\n\t}\n\n\treturn freerdp_video_sample_convert(")

# 3. POSIX directory enumeration omits . and ..: an empty directory has no
#    FindFirstFile result. It must still be removed (RDPDR DeleteDirectory).
atermius_patch(winpr/libwinpr/path/path.c
  "\t\tdir = FindFirstFileA(path_slash, &findFileData);\n\n\t\tif (dir == INVALID_HANDLE_VALUE)\n\t\t\tgoto fail;"
  "\t\tdir = FindFirstFileA(path_slash, &findFileData);\n\n\t\tif (dir == INVALID_HANDLE_VALUE)\n\t\t{\n\t\t\tconst DWORD error = GetLastError();\n\t\t\tif ((error == ERROR_NO_MORE_FILES) || (error == ERROR_FILE_NOT_FOUND))\n\t\t\t\tret = winpr_RemoveDirectory(lpPathName);\n\t\t\tgoto fail;\n\t\t}")

# 4. Report native touch only after the server SC_READY and our CS_READY.
#    ChannelConnected precedes that handshake; GetVersion is initialized to
#    V300 even before negotiation, so it cannot be used as a readiness flag.
atermius_patch(include/freerdp/client/rdpei.h
  "\t\tUINT32 clientFeaturesMask;"
  "\t\tUINT32 clientFeaturesMask;\n\t\t/* atermius: optional callback after the RDPEI ready handshake */\n\t\tpcRdpeiResumeTouch Ready;")
atermius_patch(channels/rdpei/client/rdpei_main.c
  "\t\t\tbreak;\n\n\t\tcase EVENTID_SUSPEND_TOUCH:"
  "\t\t\t/* atermius: both ready PDUs succeeded */\n\t\t\tIFCALLRET(rdpei->context->Ready, error, rdpei->context);\n\t\t\tif (error)\n\t\t\t\treturn error;\n\t\t\tbreak;\n\n\t\tcase EVENTID_SUSPEND_TOUCH:")

# 5. Show the engine each NLA token the server sends, before WinPR or native
#    SSPI consumes it. atermius_rdp.c (atermius_note_nla_token) reads the
#    Windows version from the NTLM challenge in it, so a Host can show its
#    system; all of the logic lives there, this is only the call.
atermius_patch(libfreerdp/core/nla.c
  "WINPR_ATTR_NODISCARD\nstatic int nla_client_recv_nego_token(rdpNla* nla)\n{\n\tcredssp_auth_take_input_buffer(nla->auth, &nla->negoToken);"
  "/* atermius: defined by the embedding engine (atermius_rdp.c) */\nextern void atermius_note_nla_token(const BYTE* data, size_t length);\n\nWINPR_ATTR_NODISCARD\nstatic int nla_client_recv_nego_token(rdpNla* nla)\n{\n\tatermius_note_nla_token((const BYTE*)nla->negoToken.pvBuffer, nla->negoToken.cbBuffer);\n\tcredssp_auth_take_input_buffer(nla->auth, &nla->negoToken);")

# 6. Android playback (rdpsnd "opensles") must neither abort the app nor end the
#    session. Upstream WINPR_ASSERTs every OpenSL ES result (verbose asserts
#    abort the process), and a failed Open or SetVolume becomes a channel error
#    that disconnects (rdpsnd_main.c). A player that does not open is logged and
#    leaves a silent device: Play drops the waves, which rdpsnd still confirms,
#    and the next format change opens it again. The player is always 16-bit
#    (openSLPlayOpen), but FormatSupported accepts 8-bit PCM and the DSP
#    copies PCM unconverted, so upstream played 8-bit waves as noise at double
#    speed: PlayEx widens unsigned 8-bit samples to signed 16-bit and drops
#    other PCM depths, as Play drops waves it cannot take (empty, odd size).
atermius_patch(channels/rdpsnd/client/opensles/opensl_io.c
  "WINPR_ASSERT(!result);"
  "(void)result; /* atermius: the result is returned, not asserted */")
atermius_patch(channels/rdpsnd/client/opensles/rdpsnd_opensles.c
  "\topensles->stream = android_OpenAudioDevice(opensles->rate, opensles->channels, 20);\n\tWINPR_ASSERT(opensles->stream);\n\n\tif (!opensles->stream)\n\t\tWLog_ERR(TAG, \"android_OpenAudioDevice failed\");\n\telse\n\t\trdpsnd_opensles_set_volume(device, opensles->volume);\n\n\treturn rdpsnd_opensles_set_format(device, format, latency);\n}"
  "\t/* atermius: store the format (without a stream, set_format opens nothing), open the\n\t * player once at its rate and channels, and stay silent if it does not open */\n\t(void)rdpsnd_opensles_set_format(device, format, latency);\n\topensles->stream = android_OpenAudioDevice(opensles->rate, opensles->channels, 20);\n\tif (!opensles->stream)\n\t\tWLog_ERR(TAG, \"android_OpenAudioDevice failed (%\" PRIu32 \" Hz, %\" PRIu32 \" channels), no sound\",\n\t\t         opensles->rate, opensles->channels);\n\telse\n\t\t(void)rdpsnd_opensles_set_volume(device, opensles->volume);\n\n\treturn opensles->stream != NULL;\n}")
atermius_patch(channels/rdpsnd/client/opensles/rdpsnd_opensles.c
  "\tif (opensles->stream)\n\t{\n\t\tif (0 == opensles->volume)\n\t\t\treturn android_SetOutputMute(opensles->stream, true);\n\t\telse\n\t\t{\n\t\t\tconst int max = android_GetOutputVolumeMax(opensles->stream);\n\t\t\tconst int vol = rdpsnd_opensles_volume_to_millibel(value & 0xFFFF, max);\n\n\t\t\tif (!android_SetOutputMute(opensles->stream, false))\n\t\t\t\treturn FALSE;\n\n\t\t\tif (!android_SetOutputVolume(opensles->stream, vol))\n\t\t\t\treturn FALSE;\n\t\t}\n\t}\n\n\treturn TRUE;"
  "\t/* atermius: a volume the player refuses is logged, not returned as a failure */\n\tif (opensles->stream)\n\t{\n\t\tBOOL applied = FALSE;\n\t\tif (0 == opensles->volume)\n\t\t\tapplied = android_SetOutputMute(opensles->stream, true);\n\t\telse\n\t\t{\n\t\t\tconst int max = android_GetOutputVolumeMax(opensles->stream);\n\t\t\tconst int vol = rdpsnd_opensles_volume_to_millibel(value & 0xFFFF, max);\n\n\t\t\tapplied = android_SetOutputMute(opensles->stream, false) &&\n\t\t\t          android_SetOutputVolume(opensles->stream, vol);\n\t\t}\n\t\tif (!applied)\n\t\t\tWLog_WARN(TAG, \"volume 0x%08\" PRIx32 \" not applied\", value);\n\t}\n\n\treturn TRUE;")
atermius_patch(channels/rdpsnd/client/opensles/rdpsnd_opensles.c
  "\tWINPR_ASSERT(0 == size % 2);\n\tWINPR_ASSERT(size > 0);\n\tWINPR_ASSERT(src.b);\n\tret = android_AudioOut(opensles->stream, src.s, size / 2);"
  "\t/* atermius: the size comes from the server; drop what the 16-bit player cannot take */\n\tif (!src.b || (size < 2) || ((size % 2) != 0) || (size / 2 > INT32_MAX))\n\t{\n\t\tWLog_DBG(TAG, \"dropped a wave of %\" PRIuz \" bytes\", size);\n\t\treturn 0;\n\t}\n\tret = android_AudioOut(opensles->stream, src.s, (int)(size / 2));")
atermius_patch(channels/rdpsnd/client/opensles/rdpsnd_opensles.c
  "static void rdpsnd_opensles_start(rdpsndDevicePlugin* device)\n{"
  "/* atermius: rdpsnd passes every wave here with the format it was sent in: PCM unchanged\n * (supported or copied by the DSP), other formats decoded to 16-bit PCM. The player is\n * 16-bit: widen unsigned 8-bit PCM and drop other PCM depths. */\nstatic UINT rdpsnd_opensles_play_ex(rdpsndDevicePlugin* device, const AUDIO_FORMAT* format,\n                                    const BYTE* data, size_t size)\n{\n\tif (!format || (format->wFormatTag != WAVE_FORMAT_PCM) || (format->wBitsPerSample == 16))\n\t\treturn rdpsnd_opensles_play(device, data, size);\n\n\tif ((format->wBitsPerSample != 8) || !data || (size == 0) || (size > INT32_MAX / 2))\n\t{\n\t\tWLog_DBG(TAG, \"dropped a %\" PRIu16 \"-bit wave of %\" PRIuz \" bytes\", format->wBitsPerSample,\n\t\t         size);\n\t\treturn 0;\n\t}\n\n\tINT16* wide = (INT16*)calloc(size, sizeof(INT16));\n\tif (!wide)\n\t\treturn 0;\n\tfor (size_t i = 0; i < size; i++)\n\t\twide[i] = (INT16)(((INT32)data[i] - 128) * 256);\n\tconst UINT latency = rdpsnd_opensles_play(device, (const BYTE*)wide, size * sizeof(INT16));\n\tfree(wide);\n\treturn latency;\n}\n\nstatic void rdpsnd_opensles_start(rdpsndDevicePlugin* device)\n{")
atermius_patch(channels/rdpsnd/client/opensles/rdpsnd_opensles.c
  "\topensles->device.Play = rdpsnd_opensles_play;\n"
  "\topensles->device.Play = rdpsnd_opensles_play;\n\topensles->device.PlayEx = rdpsnd_opensles_play_ex; /* atermius: see above */\n")

# 7. The microphone (audin "opensles") must not end the session either. A
#    recorder that does not open (no RECORD_AUDIO permission, input busy) is
#    reported in the Open Reply PDU ([MS-RDPEAI] 2.2.2.4, Result) and the channel
#    stays, so the server may open it again later; upstream returned an error
#    that drops the channel. The recorder starts inside android_OpenRecDevice,
#    so its callback target is set first, and it is destroyed before the
#    buffers it fills are freed.
atermius_patch(channels/audin/client/audin_main.c
  "\tif (!audin_open_device(audin, callback))\n\t{\n\t\taudin->format = nullptr;\n\t\treturn ERROR_INTERNAL_ERROR;\n\t}\n\n\tif ((error = audin_send_format_change_pdu(audin, callback, initialFormat)))"
  "\tif (!audin_open_device(audin, callback))\n\t{\n\t\t/* atermius: answer with a failure Result and keep the channel and the session */\n\t\tWLog_Print(audin->log, WLOG_ERROR, \"microphone not opened, the session continues without it\");\n\t\taudin->format = nullptr;\n\t\treturn audin_send_open_reply_pdu(audin, callback, 0x80004005 /* E_FAIL */);\n\t}\n\n\tif ((error = audin_send_format_change_pdu(audin, callback, initialFormat)))")
atermius_patch(channels/audin/client/audin_main.c
  "\t\tif (!audin_open_device(audin, callback))\n\t\t{\n\t\t\taudin->format = nullptr;\n\t\t\treturn ERROR_INTERNAL_ERROR;\n\t\t}"
  "\t\tif (!audin_open_device(audin, callback))\n\t\t{\n\t\t\t/* atermius: as for Open, the session continues without the microphone */\n\t\t\tWLog_Print(audin->log, WLOG_ERROR, \"microphone not reopened, the session continues without it\");\n\t\t\taudin->format = nullptr;\n\t\t\treturn CHANNEL_RC_OK;\n\t\t}")
atermius_patch(channels/audin/client/opensles/audin_opensl_es.c
  "\tif (!(opensles->stream = android_OpenRecDevice("
  "\t/* atermius: recording starts inside android_OpenRecDevice, whose first buffer can\n\t * come back before it returns */\n\topensles->receive = receive;\n\topensles->user_data = user_data;\n\n\tif (!(opensles->stream = android_OpenRecDevice(")
atermius_patch(channels/audin/client/opensles/opensl_io.c
  "\topensles_queue_element_free(p->next);\n\topensles_queue_element_free(p->prep);\n\topenSLDestroyEngine(p);"
  "\t/* atermius: destroy the recorder (no callback runs after that) before its buffers */\n\topenSLDestroyEngine(p);\n\topensles_queue_element_free(p->next);\n\topensles_queue_element_free(p->prep);")

# 8. MediaCodec (WITH_MEDIACODEC, the Android camera) is an encoder only here.
#    With it FreeRDP turns WITH_GFX_H264 on, and connecting prepares every codec
#    (libfreerdp/core/connection.c), which would create and start a hardware
#    H.264 decoder in each session. The engine never negotiates the graphics
#    pipeline (SupportGraphicsPipeline=FALSE, rdpgfx not built), so the decoder
#    role is refused: libfreerdp/core/codecs.c logs a warning and keeps no H.264
#    context.
atermius_patch(libfreerdp/codec/h264_mediacodec.c
  "\tWLog_Print(h264->log, WLOG_DEBUG, \"Initializing MediaCodec\");\n"
  "\t/* atermius: encoder only (camera); there is no graphics pipeline to decode for */\n\tif (!h264->Compressor)\n\t\treturn FALSE;\n\n\tWLog_Print(h264->log, WLOG_DEBUG, \"Initializing MediaCodec\");\n")

# 9. No MediaCodec AAC. WITH_MEDIACODEC also builds dsp_mediacodec.c, with which
#    rdpsnd offers AAC for playback and audin for the microphone, so a server
#    would move the session audio onto that experimental codec. Audio keeps
#    the built-in PCM of every other Atermius engine (ATERMIUS_MEDIACODEC_AAC
#    is never defined).
atermius_patch(libfreerdp/codec/CMakeLists.txt
  "list(APPEND CODEC_SRCS h264_mediacodec.c dsp_mediacodec.c)"
  "list(APPEND CODEC_SRCS h264_mediacodec.c) # atermius: no dsp_mediacodec.c (AAC)")
atermius_patch(libfreerdp/codec/dsp.c
  "#if defined(WITH_MEDIACODEC)"
  "#if defined(WITH_MEDIACODEC) && defined(ATERMIUS_MEDIACODEC_AAC)")

# Select Atermius's Windows decoder within FreeRDP so it can populate the
# existing H.264 context used by both AVC420 and AVC444 reconstruction.
atermius_patch(libfreerdp/codec/CMakeLists.txt
  "  set(CODEC_SRCS \${CODEC_SRCS} h264_mf.c)"
  "  if(ATERMIUS_RDP_MF_DECODER)\n    list(APPEND CODEC_SRCS \"\${ATERMIUS_RDP_MF_DECODER}\")\n  else()\n    list(APPEND CODEC_SRCS h264_mf.c)\n  endif()")

# 10. Drives that appear or go away while connected (atermius_rdp.c
#     aterm_rdp_drive_add / _remove). Upstream's register/unregister are only
#     safe on the channel's own thread: a lock covers them and that thread's
#     processing, only the new device is announced (a server answers a repeated
#     announce with a failure, which would drop a working drive), and a removed
#     drive is freed on its own thread so that an open file on a pulled stick
#     cannot hang the session.
atermius_patch(include/freerdp/client/rdpdr.h
  [==[		WINPR_ATTR_NODISCARD pcRdpdrHotplugDevice RdpdrHotplugDevice;
	};]==]
  [==[		WINPR_ATTR_NODISCARD pcRdpdrHotplugDevice RdpdrHotplugDevice;
		/* atermius: id of the drive announced under this name, 0 when there is none */
		uint32_t (*AtermiusFindDrive)(RdpdrClientContext* context, const char* name);
	};]==])
atermius_patch(channels/rdpdr/client/rdpdr_main.h
  [==[	UINT32 totalLength;
} rdpdrPlugin;]==]
  [==[	UINT32 totalLength;
	/* atermius: run-time drives */
	CRITICAL_SECTION atermiusLock;
	UINT32 atermiusAnnounceOnly;
	HANDLE atermiusRetired[64];
	UINT32 atermiusRetiredCount;
} rdpdrPlugin;]==])
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[	rdpdr->log = WLog_Get(TAG);

	rdpdr->clientExtendedPDU =]==]
  [==[	rdpdr->log = WLog_Get(TAG);
	InitializeCriticalSection(&rdpdr->atermiusLock); /* atermius */

	rdpdr->clientExtendedPDU =]==])
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[	rdpdr->InitHandle = nullptr;
	StreamPool_Free(rdpdr->pool);]==]
  [==[	rdpdr->InitHandle = nullptr;
	DeleteCriticalSection(&rdpdr->atermiusLock); /* atermius */
	StreamPool_Free(rdpdr->pool);]==])
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[	if ((error = rdpdr_process_connect(rdpdr)))
	{
		WLog_Print(rdpdr->log, WLOG_ERROR, "rdpdr_process_connect failed with error %" PRIu32 "!",
		           error);

		if (rdpdr->rdpcontext)]==]
  [==[	EnterCriticalSection(&rdpdr->atermiusLock); /* atermius */
	error = rdpdr_process_connect(rdpdr);
	LeaveCriticalSection(&rdpdr->atermiusLock);
	if (error)
	{
		WLog_Print(rdpdr->log, WLOG_ERROR, "rdpdr_process_connect failed with error %" PRIu32 "!",
		           error);

		if (rdpdr->rdpcontext)]==])
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[				error = rdpdr_process_receive(rdpdr, data);

				Stream_Release(data);]==]
  [==[				EnterCriticalSection(&rdpdr->atermiusLock); /* atermius */
				error = rdpdr_process_receive(rdpdr, data);
				LeaveCriticalSection(&rdpdr->atermiusLock);

				Stream_Release(data);]==])
# A request for a drive that was just removed gets a failure answer; upstream
# ends the session over it.
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[		    (error == ERROR_DEV_NOT_EXIST && rdpdr->ignoreInvalidDevices))]==]
  [==[		    (error == ERROR_DEV_NOT_EXIST)) /* atermius: a removed drive */]==])
# That answer had only its header. A Windows server drops the whole channel, with
# every other drive, over an answer without the fields of its request (MS-RDPEFS
# 2.2.1.5).
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[	if (!rdpdr_write_iocompletion_header(output, DeviceId, CompletionId, STATUS_UNSUCCESSFUL))
		return CHANNEL_RC_NO_MEMORY;
]==]
  [==[	const uint32_t MajorFunction = Stream_Get_UINT32(s); /* irp_new checked the length */
	if (!rdpdr_write_iocompletion_header(output, DeviceId, CompletionId, STATUS_UNSUCCESSFUL))
		return CHANNEL_RC_NO_MEMORY;
	/* atermius: an empty body: 5 bytes for these requests, 4 for the others */
	Stream_Zero(output, ((MajorFunction == IRP_MJ_CREATE) || (MajorFunction == IRP_MJ_WRITE) ||
	                     (MajorFunction == IRP_MJ_DIRECTORY_CONTROL) ||
	                     (MajorFunction == IRP_MJ_LOCK_CONTROL))
	                        ? 5
	                        : 4);
]==])
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[	if ((rdpdr->clientVersionMinor == RDPDR_VERSION_MINOR_RDP51) ||]==]
  [==[	/* atermius: a drive added while connected is announced alone */
	if (rdpdr->atermiusAnnounceOnly && (device->id != rdpdr->atermiusAnnounceOnly))
		return TRUE;

	if ((rdpdr->clientVersionMinor == RDPDR_VERSION_MINOR_RDP51) ||]==])
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[	UINT rc = devman_load_device_service(rdpdr->devman, copy, rdpdr->rdpcontext);
	*pid = copy->Id;
	freerdp_device_free(copy);
	if (rc == CHANNEL_RC_OK)
		rc = rdpdr_try_send_device_list_announce_request(rdpdr);
	return rc;
}]==]
  [==[	/* atermius: see above */
	EnterCriticalSection(&rdpdr->atermiusLock);
	UINT rc = ERROR_INVALID_STATE;
	if (rdpdr->devman)
		rc = devman_load_device_service(rdpdr->devman, copy, rdpdr->rdpcontext);
	*pid = copy->Id;
	freerdp_device_free(copy);
	if (rc == CHANNEL_RC_OK)
	{
		rdpdr->atermiusAnnounceOnly = *pid;
		rc = rdpdr_try_send_device_list_announce_request(rdpdr);
		rdpdr->atermiusAnnounceOnly = 0;
	}
	LeaveCriticalSection(&rdpdr->atermiusLock);
	return rc;
}

/* atermius: free a removed drive (this waits for its I/O thread), then tell
 * the server */
typedef struct
{
	rdpdrPlugin* rdpdr;
	DEVICE* device;
	UINT32 id;
} atermiusRetire;

static DWORD WINAPI atermius_retire_thread(LPVOID arg)
{
	atermiusRetire* retire = arg;
	if (retire->device->Free)
		(void)retire->device->Free(retire->device);
	(void)rdpdr_send_device_list_remove_request(retire->rdpdr, 1, &retire->id);
	free(retire);
	return 0;
}

static uint32_t atermius_find_drive(RdpdrClientContext* context, const char* name)
{
	rdpdrPlugin* rdpdr = context->handle;
	uint32_t found = 0;
	ULONG_PTR* keys = nullptr;

	EnterCriticalSection(&rdpdr->atermiusLock);
	if (rdpdr->devman)
	{
		const size_t count = ListDictionary_GetKeys(rdpdr->devman->devices, &keys);
		for (size_t x = 0; (x < count) && !found; x++)
		{
			const DEVICE* device =
			    ListDictionary_GetItemValue(rdpdr->devman->devices, (void*)keys[x]);
			if (!device || (device->type != RDPDR_DTYP_FILESYSTEM) || !device->name)
				continue;
			/* the drive channel writes '_' for the characters a name may not have */
			size_t i = 0;
			for (; name[i] && device->name[i]; i++)
			{
				const char c = strchr(":<>\"/\\| ", name[i]) ? '_' : name[i];
				if (c != device->name[i])
					break;
			}
			if (!name[i] && !device->name[i])
				found = device->id;
		}
		free(keys);
	}
	LeaveCriticalSection(&rdpdr->atermiusLock);
	return found;
}]==])
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[	for (size_t x = 0; x < count; x++)
	{
		const uintptr_t id = ids[x];
		devman_unregister_device(rdpdr->devman, (void*)id);
	}
	return rdpdr_send_device_list_remove_request(rdpdr, WINPR_ASSERTING_INT_CAST(uint32_t, count),
	                                             ids);
}]==]
  [==[	/* atermius: see above */
	UINT rc = CHANNEL_RC_OK;
	EnterCriticalSection(&rdpdr->atermiusLock);
	for (size_t x = 0; (x < count) && rdpdr->devman; x++)
	{
		const uintptr_t id = ids[x];
		DEVICE* device = ListDictionary_Take(rdpdr->devman->devices, (void*)id);
		if (!device)
		{
			rc = ERROR_DEV_NOT_EXIST;
			continue;
		}
		atermiusRetire* retire = calloc(1, sizeof(atermiusRetire));
		HANDLE thread = nullptr;
		if (retire && (rdpdr->atermiusRetiredCount < ARRAYSIZE(rdpdr->atermiusRetired)))
		{
			retire->rdpdr = rdpdr;
			retire->device = device;
			retire->id = ids[x];
			thread = CreateThread(nullptr, 0, atermius_retire_thread, retire, 0, nullptr);
		}
		if (thread)
			rdpdr->atermiusRetired[rdpdr->atermiusRetiredCount++] = thread;
		else
		{
			free(retire);
			if (device->Free)
				(void)device->Free(device);
			rc = rdpdr_send_device_list_remove_request(rdpdr, 1, &ids[x]);
		}
	}
	LeaveCriticalSection(&rdpdr->atermiusLock);
	return rc;
}]==])
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[	rdpdr->context.RdpdrUnregisterDevice = rdpdr_unregister_device;]==]
  [==[	rdpdr->context.RdpdrUnregisterDevice = rdpdr_unregister_device;
	rdpdr->context.AtermiusFindDrive = atermius_find_drive; /* atermius */]==])
atermius_patch(channels/rdpdr/client/rdpdr_main.c
  [==[	if (rdpdr->thread)
		(void)CloseHandle(rdpdr->thread);
	MessageQueue_Free(rdpdr->queue);]==]
  [==[	if (rdpdr->thread)
		(void)CloseHandle(rdpdr->thread);
	/* atermius: removed drives still use the channel and the device manager */
	for (UINT32 x = 0; x < rdpdr->atermiusRetiredCount; x++)
	{
		(void)WaitForSingleObject(rdpdr->atermiusRetired[x], INFINITE);
		(void)CloseHandle(rdpdr->atermiusRetired[x]);
	}
	rdpdr->atermiusRetiredCount = 0;
	MessageQueue_Free(rdpdr->queue);]==])

# 11. USB devices added and removed while connected: the engine needs the
#     redirection plugin (atermius_rdp.c aterm_rdp_usb_add / _remove).
atermius_patch(channels/urbdrc/client/urbdrc_main.c
  [==[static UINT urbdrc_plugin_terminated(IWTSPlugin* pPlugin)
{
	URBDRC_PLUGIN* urbdrc = (URBDRC_PLUGIN*)pPlugin;
	IUDEVMAN* udevman = nullptr;

	if (!urbdrc)
		return ERROR_INVALID_DATA;]==]
  [==[static UINT urbdrc_plugin_terminated(IWTSPlugin* pPlugin)
{
	URBDRC_PLUGIN* urbdrc = (URBDRC_PLUGIN*)pPlugin;
	IUDEVMAN* udevman = nullptr;

	if (!urbdrc)
		return ERROR_INVALID_DATA;
	atermius_urbdrc_plugin(urbdrc->atermiusContext, urbdrc, FALSE);]==])
atermius_patch(channels/urbdrc/client/urbdrc_main.c
  [==[	urbdrc->initialized = status == CHANNEL_RC_OK;
	return status;]==]
  [==[	urbdrc->initialized = status == CHANNEL_RC_OK;
	/* atermius: devices can be added from here on */
	if (urbdrc->initialized)
		atermius_urbdrc_plugin(urbdrc->atermiusContext, urbdrc, TRUE);
	return status;]==])
atermius_patch(channels/urbdrc/client/urbdrc_main.h
  [==[	IWTSListener* listener;
	BOOL initialized;
} URBDRC_PLUGIN;]==]
  [==[	IWTSListener* listener;
	BOOL initialized;
	rdpContext* atermiusContext; /* atermius */
} URBDRC_PLUGIN;

/* atermius: defined by the embedding engine (atermius_rdp.c) */
extern void atermius_urbdrc_plugin(rdpContext* context, void* plugin, BOOL attached);]==])

atermius_patch(channels/urbdrc/client/urbdrc_main.c
  [==[		urbdrc->log = WLog_Get(TAG);

		if (!urbdrc->log)
			goto fail;]==]
  [==[		urbdrc->log = WLog_Get(TAG);
		urbdrc->atermiusContext = pEntryPoints->GetRdpContext(pEntryPoints); /* atermius */

		if (!urbdrc->log)
			goto fail;]==])
# A device that cannot be opened has no request queue: upstream's cleanup of a
# failed open reads it and crashes.
atermius_patch(channels/urbdrc/client/libusb/libusb_udevice.c
  [==[	while (ArrayList_Count(udev->request_queue) > 0)]==]
  [==[	while (udev->request_queue && (ArrayList_Count(udev->request_queue) > 0)) /* atermius */]==])

# 12. Android: libusb may not list or open devices itself (no access to
#     /dev/bus/usb). The app opens one through UsbManager, the engine hands out
#     a duplicate of its descriptor (atermius_usb_fd) and libusb wraps it.
atermius_patch(channels/urbdrc/client/libusb/libusb_udevice.h
  [==[	LIBUSB_DEVICE* libusb_dev;]==]
  [==[	LIBUSB_DEVICE* libusb_dev;
	int atermiusFd; /* atermius: Android, the wrapped descriptor */]==])
atermius_patch(channels/urbdrc/client/libusb/libusb_udevice.c
  [==[static int udev_get_device_handle(URBDRC_PLUGIN* urbdrc, libusb_context* ctx, UDEVICE* pdev,
                                  UINT16 bus_number, UINT16 dev_number)
{
	int error = -1;
	uint8_t port_numbers[16] = WINPR_C_ARRAY_INIT;
	LIBUSB_DEVICE** libusb_list = nullptr;]==]
  [==[#if defined(__ANDROID__)
/* atermius: defined by the embedding engine (atermius_rdp.c) */
extern int atermius_usb_fd(UINT16 vendor, UINT16 product);
/* atermius: the handle udev_new_by_id wrapped for the udev_init it calls */
static WINPR_TLS LIBUSB_DEVICE_HANDLE* atermius_wrapped = nullptr;
#endif

static int udev_get_device_handle(URBDRC_PLUGIN* urbdrc, libusb_context* ctx, UDEVICE* pdev,
                                  UINT16 bus_number, UINT16 dev_number)
{
	int error = -1;
	uint8_t port_numbers[16] = WINPR_C_ARRAY_INIT;
	LIBUSB_DEVICE** libusb_list = nullptr;

#if defined(__ANDROID__)
	if (atermius_wrapped)
	{
		pdev->libusb_handle = atermius_wrapped;
		atermius_wrapped = nullptr;
		(void)libusb_set_auto_detach_kernel_driver(pdev->libusb_handle, 1);
		pdev->port_number = libusb_get_port_number(pdev->libusb_dev);
		(void)_snprintf(pdev->path, sizeof(pdev->path), "%" PRIu16 "-%d", bus_number,
		                pdev->port_number);
		return LIBUSB_SUCCESS;
	}
#endif]==])
atermius_patch(channels/urbdrc/client/libusb/libusb_udevice.c
  [==[	*devArray = nullptr;

	WLog_Print(urbdrc->log, WLOG_INFO, "VID: 0x%04" PRIX16 ", PID: 0x%04" PRIX16 "", idVendor,
	           idProduct);]==]
  [==[	*devArray = nullptr;

	WLog_Print(urbdrc->log, WLOG_INFO, "VID: 0x%04" PRIX16 ", PID: 0x%04" PRIX16 "", idVendor,
	           idProduct);
#if defined(__ANDROID__)
	/* atermius: the one device the app has opened with these ids */
	{
		const int fd = atermius_usb_fd(idVendor, idProduct);
		LIBUSB_DEVICE_HANDLE* handle = nullptr;
		if (fd < 0)
			return 0;
		if (libusb_wrap_sys_device(ctx, (intptr_t)fd, &handle) != LIBUSB_SUCCESS)
		{
			(void)close(fd);
			return 0;
		}
		UDEVICE** wrapped = (UDEVICE**)calloc(1, sizeof(UDEVICE*));
		if (!wrapped)
		{
			libusb_close(handle);
			(void)close(fd);
			return 0;
		}
		LIBUSB_DEVICE* dev = libusb_ref_device(libusb_get_device(handle));
		atermius_wrapped = handle;
		wrapped[0] = (PUDEVICE)udev_init(urbdrc, ctx, dev, libusb_get_bus_number(dev),
		                                 libusb_get_device_address(dev));
		if (atermius_wrapped)
		{
			libusb_close(atermius_wrapped);
			atermius_wrapped = nullptr;
		}
		if (!wrapped[0])
		{
			(void)close(fd);
			free(wrapped);
			return 0;
		}
		wrapped[0]->atermiusFd = fd;
		*devArray = (IUDEVICE**)wrapped;
		return 1;
	}
#endif]==])
atermius_patch(channels/urbdrc/client/libusb/libusb_udevice.c
  [==[	libusb_close(udev->libusb_handle);
	libusb_close(udev->hub_handle);]==]
  [==[	libusb_close(udev->libusb_handle);
	libusb_close(udev->hub_handle);
#if defined(__ANDROID__)
	if (udev->atermiusFd > 0) /* atermius: a wrapped descriptor stays the caller's */
		(void)close(udev->atermiusFd);
#endif]==])
atermius_patch(channels/urbdrc/client/libusb/libusb_udevice.c
  [==[#include <errno.h>

#include "libusb_udevice.h"]==]
  [==[#include <errno.h>
#if defined(__ANDROID__)
#include <unistd.h> /* atermius */
#endif

#include "libusb_udevice.h"]==])
atermius_patch(channels/urbdrc/client/libusb/libusb_udevman.c
  [==[	{
		const int res = libusb_init(&udevman->context);]==]
  [==[	{
#if defined(__ANDROID__)
		/* atermius: see libusb_udevice.c; set before the context exists */
		(void)libusb_set_option(nullptr, LIBUSB_OPTION_NO_DEVICE_DISCOVERY);
#endif
		const int res = libusb_init(&udevman->context);]==])

# 13. Sound: volume and mute, a missing device, the Android mute.
include("${CMAKE_CURRENT_LIST_DIR}/freerdp_audio.cmake")
