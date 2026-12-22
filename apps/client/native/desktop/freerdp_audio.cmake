# Sound patches, included by freerdp_patches.cmake (atermius_patch, same rules).
#
# The volume of the server and the mute and volume of this device are applied to
# the samples, not to the OS device: every backend then behaves the same, a gain
# of 0 is truly silent, the channel keeps running, and no system or app volume is
# changed. The engine (atermius_rdp.c) holds the gain and learns what became of
# the device, so a missing one is reported instead of ending the session.

set(_rdpsnd channels/rdpsnd/client/rdpsnd_main.c)

atermius_patch(${_rdpsnd}
  "#include \"rdpsnd_main.h\"\n\nstruct rdpsnd_plugin\n{"
  "#include \"rdpsnd_main.h\"\n\n/* atermius: defined by the embedding engine (atermius_rdp.c) */\nextern UINT32 atermius_audio_gain(void* context);\nextern UINT32 atermius_audio_devices(void* context);\nextern void atermius_audio_event(void* context, UINT32 event);\n\nstruct rdpsnd_plugin\n{")

# After [iface]: FreeRDP casts between the plugin and its first member.
atermius_patch(${_rdpsnd}
  "\tIWTSPlugin iface;\n\tIWTSListener* listener;"
  "\tIWTSPlugin iface;\n\tUINT32 atermiusDevices;\n\tUINT64 atermiusFailed;\n\tIWTSListener* listener;")

# The volume reported to the server: full. It was asked from a device that is not
# open yet, and OpenSL ES answered 0 there.
atermius_patch(${_rdpsnd}
  "dwVolume = IFCALLRESULT(0, rdpsnd->device->GetVolume, rdpsnd->device);"
  "dwVolume = UINT32_MAX; /* atermius: see freerdp_audio.cmake */")
atermius_patch(${_rdpsnd}
  "\trdpsnd->attached = TRUE;\n\treturn rdpsnd;"
  "\trdpsnd->attached = TRUE;\n\trdpsnd->volume = UINT32_MAX; /* atermius: until the server says otherwise */\n\treturn rdpsnd;")
atermius_patch(${_rdpsnd}
  "BOOL rc = IFCALLRESULT(TRUE, rdpsnd->device->SetVolume, rdpsnd->device, rdpsnd->volume);"
  "const BOOL rc = TRUE; /* atermius: the server volume is applied to the samples */")

# The server negotiated sound.
atermius_patch(${_rdpsnd}
  "\tret = rdpsnd_send_client_audio_formats(rdpsnd);\n\n\tif (ret == CHANNEL_RC_OK)\n\t{"
  "\tret = rdpsnd_send_client_audio_formats(rdpsnd);\n\n\tif (ret == CHANNEL_RC_OK)\n\t{\n\t\tatermius_audio_event(rdpsnd->rdpcontext, 1); /* atermius: sound negotiated */")

# A device that does not open is reported and tried again, once a second; upstream
# returned an error, which ends the thread that plays and so the sound for good.
atermius_patch(${_rdpsnd}
  [==[	if (!rdpsnd->isOpen || (wFormatNo != rdpsnd->wCurrentFormatNo))
	{]==]
  [==[	/* atermius: after the devices changed the output is opened anew; one that does not
	 * open is tried again once a second, not for every wave */
	const UINT32 devices = atermius_audio_devices(rdpsnd->rdpcontext);
	if (devices != rdpsnd->atermiusDevices)
	{
		rdpsnd->atermiusDevices = devices;
		rdpsnd->atermiusFailed = 0;
		rdpsnd->isOpen = FALSE;
	}
	if (!rdpsnd->isOpen && rdpsnd->atermiusFailed &&
	    (GetTickCount64() - rdpsnd->atermiusFailed < 1000))
		return TRUE;

	if (!rdpsnd->isOpen || (wFormatNo != rdpsnd->wCurrentFormatNo))
	{]==])
atermius_patch(${_rdpsnd}
  "\t\tIFCALL(rdpsnd->device->Close, rdpsnd->device);\n\t\tsupported = "
  "\t\tIFCALL(rdpsnd->device->Close, rdpsnd->device);\n\t\trdpsnd->isOpen = FALSE; /* atermius */\n\t\tsupported = ")
atermius_patch(${_rdpsnd}
  [==[		if (!rc)
			return FALSE;

		if (!supported)]==]
  [==[		if (!rc)
		{
			/* atermius: no sound for now, never the end of the channel */
			rdpsnd->wCurrentFormatNo = wFormatNo;
			rdpsnd->atermiusFailed = GetTickCount64();
			atermius_audio_event(rdpsnd->rdpcontext, 3);
			return TRUE;
		}
		rdpsnd->atermiusFailed = 0;
		atermius_audio_event(rdpsnd->rdpcontext, 2);

		if (!supported)]==])

# Server volume times the gain of this device, applied to PCM.
atermius_patch(${_rdpsnd}
  "WINPR_ATTR_NODISCARD\nstatic UINT rdpsnd_treat_wave("
  [==[/* atermius: interleaved PCM, 8-bit unsigned or 16-bit little endian */
static void atermius_scale(rdpsndPlugin* rdpsnd, UINT16 bits, UINT16 channels, BYTE* data,
                           size_t size)
{
	const UINT32 gain = atermius_audio_gain(rdpsnd->rdpcontext); /* 0..1000 */
	const INT64 left = (INT64)(rdpsnd->volume & 0xFFFF) * gain / 1000;
	const INT64 right = (INT64)(rdpsnd->volume >> 16) * gain / 1000;

	if ((left == 0xFFFF) && ((channels < 2) || (right == 0xFFFF)))
		return;

	if (bits == 16)
	{
		for (size_t i = 0; i + 1 < size; i += 2)
		{
			const INT16 sample = (INT16)((UINT16)data[i] | ((UINT16)data[i + 1] << 8));
			const INT64 volume = ((channels == 2) && (i & 2)) ? right : left;
			const UINT16 out = (UINT16)(INT16)(sample * volume / 0xFFFF);
			data[i] = (BYTE)(out & 0xFF);
			data[i + 1] = (BYTE)(out >> 8);
		}
	}
	else if (bits == 8)
	{
		for (size_t i = 0; i < size; i++)
		{
			const INT64 volume = ((channels == 2) && (i & 1)) ? right : left;
			data[i] = (BYTE)(128 + ((INT64)data[i] - 128) * volume / 0xFFFF);
		}
	}
	else if (gain == 0)
		memset(data, 0, size);
}

WINPR_ATTR_NODISCARD
static UINT rdpsnd_treat_wave(]==])
atermius_patch(${_rdpsnd}
  "if (rdpsnd->device && rdpsnd->attached && !rdpsnd_detect_overrun(rdpsnd, format, size))"
  "if (rdpsnd->device && rdpsnd->attached && rdpsnd->isOpen /* atermius */ &&\n\t    !rdpsnd_detect_overrun(rdpsnd, format, size))")
atermius_patch(${_rdpsnd}
  [==[		wStream* pcmData = StreamPool_Take(rdpsnd->pool, 4096);

		if (rdpsnd->device->FormatSupported(rdpsnd->device, format))]==]
  [==[		wStream* pcmData = StreamPool_Take(rdpsnd->pool, 4096);

		/* atermius: PCM is played from a copy with the volume applied */
		wStream* scaled = nullptr;
		if (format->wFormatTag == WAVE_FORMAT_PCM)
		{
			scaled = StreamPool_Take(rdpsnd->pool, size);
			if (scaled)
			{
				Stream_Write(scaled, data, size);
				atermius_scale(rdpsnd, format->wBitsPerSample, format->nChannels,
				               Stream_Buffer(scaled), size);
				data = Stream_Buffer(scaled);
			}
		}

		if (rdpsnd->device->FormatSupported(rdpsnd->device, format))]==])
atermius_patch(${_rdpsnd}
  "\t\t\tStream_SealLength(pcmData);\n"
  "\t\t\tStream_SealLength(pcmData);\n\t\t\tif (format->wFormatTag != WAVE_FORMAT_PCM) /* atermius: PCM is scaled above */\n\t\t\t\tatermius_scale(rdpsnd, 16, format->nChannels, Stream_Buffer(pcmData),\n\t\t\t\t               Stream_Length(pcmData));\n")
atermius_patch(${_rdpsnd}
  "\t\tStream_Release(pcmData);\n\t}\n"
  "\t\tStream_Release(pcmData);\n\t\tif (scaled) /* atermius */\n\t\t\tStream_Release(scaled);\n\t}\n")

# Windows: a client without an output device keeps the channel, so sound starts
# when one appears; upstream refused to load, which failed the whole connection.
# A device that does not open, or is unplugged, must not leave or hang its thread,
# and the volume of this program in the system mixer is left alone.
set(_winmm channels/rdpsnd/client/winmm/rdpsnd_winmm.c)
atermius_patch(${_winmm}
  "if (waveOutGetNumDevs() == 0)"
  "if (FALSE) /* atermius: registered without a device too, Open fails until there is one */")
atermius_patch(${_winmm}
  [==[		WLog_Print(winmm->log, WLOG_ERROR, "waveOutOpen failed: %" PRIu32 "", mmResult);
		return FALSE;
	}]==]
  [==[		WLog_Print(winmm->log, WLOG_ERROR, "waveOutOpen failed: %" PRIu32 "", mmResult);
		/* atermius: end the thread, which may not have a message queue yet */
		winmm->hWaveOut = nullptr;
		while (WaitForSingleObject(winmm->hThread, 10) == WAIT_TIMEOUT)
			(void)PostThreadMessage(winmm->threadId, MM_WOM_CLOSE, 0, 0);
		(void)CloseHandle(winmm->hThread);
		winmm->hThread = nullptr;
		return FALSE;
	}]==])
atermius_patch(${_winmm}
  [==[	mmResult = waveOutSetVolume(winmm->hWaveOut, winmm->volume);

	if (mmResult != MMSYSERR_NOERROR)
	{
		WLog_Print(winmm->log, WLOG_ERROR, "waveOutSetVolume failed: %" PRIu32 "", mmResult);
		return FALSE;
	}
]==]
  "\t/* atermius: the system mixer volume of this program stays as the user set it */\n")
atermius_patch(${_winmm}
  "\t\t(void)WaitForSingleObject(winmm->hThread, INFINITE);"
  "\t\t/* atermius: a device that is gone posts no MM_WOM_CLOSE */\n\t\twhile (WaitForSingleObject(winmm->hThread, 50) == WAIT_TIMEOUT)\n\t\t\t(void)PostThreadMessage(winmm->threadId, MM_WOM_CLOSE, 0, 0);")

# Android: the player starts at full volume. Its volume field was 0 until the
# server sent one, and patch 6 applies it right after opening: a muted player.
atermius_patch(channels/rdpsnd/client/opensles/rdpsnd_opensles.c
  "\topensles->rate = 44100;\n"
  "\topensles->volume = UINT32_MAX; /* atermius: not muted */\n\topensles->rate = 44100;\n")

# iOS: a unit stopped from outside (a call) is started again once the buffer is
# full; upstream only started it after queueing, so it stayed silent for good.
atermius_patch(channels/rdpsnd/client/ios/rdpsnd_ios.c
  "\tif (!ok)\n\t\treturn 0;\n\n\trdpsnd_ios_start(device);"
  "\tif (!ok)\n\t{\n\t\t/* atermius: full, so nothing is taking from it */\n\t\tp->is_playing = 0;\n\t\trdpsnd_ios_start(device);\n\t\treturn 0;\n\t}\n\n\trdpsnd_ios_start(device);")
