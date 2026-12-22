package com.atermius.aterm_client

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * PCM output for remote desktop sound that reaches the app through a gateway
 * (`atermius/pcm_audio`, Dart side `pcm_player_channel.dart`). Signed 16-bit
 * little-endian samples; one AudioTrack and writer thread per id, so that no
 * write ever waits on the main thread.
 */
internal class PcmAudio(messenger: BinaryMessenger) {
    private class Output(val track: AudioTrack) {
        val writer = Executors.newSingleThreadExecutor()
        /** Raised by a flush; queued writes from before it are skipped. */
        val epoch = AtomicInteger()

        fun write(data: ByteArray) {
            val queuedAt = epoch.get()
            writer.execute {
                if (epoch.get() == queuedAt) track.write(data, 0, data.size)
            }
        }

        fun flush() {
            epoch.incrementAndGet()
            // Also ends a write that is waiting for room.
            track.pause()
            track.flush()
            track.play()
        }

        fun close() {
            epoch.incrementAndGet()
            track.pause()
            writer.execute { track.release() }
            writer.shutdown()
        }
    }

    private val channel = MethodChannel(messenger, "atermius/pcm_audio")
    private val outputs = HashMap<Int, Output>()
    private var nextId = 0

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                if (call.method == "open") {
                    result.success(open(call.argument("rate")!!, call.argument("channels")!!))
                    return@setMethodCallHandler
                }
                val id: Int = call.argument("id")!!
                when (call.method) {
                    "write" -> outputs[id]?.write(call.argument("data")!!)
                    "flush" -> outputs[id]?.flush()
                    "gain" -> outputs[id]?.track?.setVolume(call.argument<Double>("gain")!!.toFloat())
                    "close" -> outputs.remove(id)?.close()
                    else -> {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                result.success(null)
            } catch (e: Exception) {
                // No sound output: the desktop goes on without it.
                result.error("pcm_audio", e.javaClass.simpleName, null)
            }
        }
    }

    private fun open(rate: Int, channels: Int): Int {
        val mask = if (channels == 1) AudioFormat.CHANNEL_OUT_MONO else AudioFormat.CHANNEL_OUT_STEREO
        val smallest = AudioTrack.getMinBufferSize(rate, mask, AudioFormat.ENCODING_PCM_16BIT)
        check(smallest > 0)
        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_UNKNOWN)
                    .build())
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(rate)
                    .setChannelMask(mask)
                    .build())
            .setTransferMode(AudioTrack.MODE_STREAM)
            // About a tenth of a second: the start buffer of the Dart side.
            .setBufferSizeInBytes(maxOf(smallest, rate / 10 * channels * 2))
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            track.setStartThresholdInFrames(rate / 20)
        }
        track.play()
        val id = ++nextId
        outputs[id] = Output(track)
        return id
    }

    fun close() {
        channel.setMethodCallHandler(null)
        outputs.values.forEach { it.close() }
        outputs.clear()
    }
}
