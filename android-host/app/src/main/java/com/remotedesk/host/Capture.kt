package com.remotedesk.host

import android.annotation.SuppressLint
import android.content.Context
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Bundle
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.WindowManager
import kotlin.math.max
import kotlin.math.roundToInt

/** Size of the real screen in pixels. */
fun realScreenSize(context: Context): Pair<Int, Int> {
    return if (Build.VERSION.SDK_INT >= 30) {
        val b = context.getSystemService(WindowManager::class.java).maximumWindowMetrics.bounds
        b.width() to b.height()
    } else {
        val dm = DisplayMetrics()
        @Suppress("DEPRECATION")
        context.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY).getRealMetrics(dm)
        dm.widthPixels to dm.heightPixels
    }
}

/**
 * Mirrors the screen into a hardware H.264 encoder.
 * One virtual display lives as long as the projection; the encoder is swapped in and out.
 */
class ScreenEncoder(private val context: Context, private val projection: MediaProjection) {
    private var display: VirtualDisplay? = null
    private var codec: MediaCodec? = null
    private var thread: Thread? = null
    @Volatile private var running = false

    /** Called on the encoder thread: (access unit, isKeyframe). */
    @Volatile var onFrame: ((ByteArray, Boolean) -> Unit)? = null

    var width = 0; private set
    var height = 0; private set

    @Synchronized
    fun start(maxHeight: Int, fps: Int, bitrateKbps: Int) {
        stop()
        val (sw, sh) = realScreenSize(context)
        val scale = minOf(1.0, maxHeight.toDouble() / minOf(sw, sh).coerceAtLeast(1))
        // Hardware encoders are happiest with sizes in multiples of 16.
        width = ((sw * scale) / 16).roundToInt().coerceAtLeast(1) * 16
        height = ((sh * scale) / 16).roundToInt().coerceAtLeast(1) * 16

        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, bitrateKbps * 1000)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
            setLong(MediaFormat.KEY_REPEAT_PREVIOUS_FRAME_AFTER, 100_000) // keep frames coming when the screen is still
            setInteger(MediaFormat.KEY_PREPEND_HEADER_TO_SYNC_FRAMES, 1)
            setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
            if (Build.VERSION.SDK_INT >= 30) setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
        }

        val c = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        c.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val surface = c.createInputSurface()
        c.start()
        codec = c

        val dpi = context.resources.displayMetrics.densityDpi
        val d = display
        if (d == null) {
            display = projection.createVirtualDisplay(
                "RemoteDesk", width, height, dpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, surface, null, null
            )
        } else {
            d.resize(width, height, dpi)
            d.surface = surface
        }

        running = true
        thread = Thread({ drain(c) }, "remotedesk-encoder").apply { start() }
        Log.i(TAG, "Encoder started ${width}x$height @ $fps fps, $bitrateKbps kbps")
    }

    private fun drain(c: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        var config: ByteArray? = null
        while (running) {
            val index = try {
                c.dequeueOutputBuffer(info, 10_000)
            } catch (e: Exception) {
                break
            }
            if (index < 0) continue
            try {
                val buf = c.getOutputBuffer(index) ?: continue
                val bytes = ByteArray(info.size)
                buf.position(info.offset)
                buf.get(bytes)

                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                    config = bytes // SPS + PPS
                } else if (bytes.isNotEmpty()) {
                    val key = info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0
                    val cfg = config
                    val out = if (key && cfg != null && !startsWithParameterSet(bytes)) cfg + bytes else bytes
                    onFrame?.invoke(out, key)
                }
            } finally {
                try { c.releaseOutputBuffer(index, false) } catch (_: Exception) {}
            }
        }
    }

    /** True if the access unit already begins with an SPS (NAL type 7). */
    private fun startsWithParameterSet(b: ByteArray): Boolean {
        for (i in 0 until minOf(b.size - 3, 8)) {
            if (b[i].toInt() == 0 && b[i + 1].toInt() == 0 && b[i + 2].toInt() == 1) return (b[i + 3].toInt() and 0x1F) == 7
        }
        return false
    }

    fun requestKeyframe() {
        try {
            codec?.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) })
        } catch (_: Exception) {}
    }

    @Synchronized
    fun stop() {
        running = false
        thread?.join(500)
        thread = null
        try { display?.surface = null } catch (_: Exception) {}
        codec?.let {
            try { it.stop() } catch (_: Exception) {}
            try { it.release() } catch (_: Exception) {}
        }
        codec = null
    }

    fun release() {
        stop()
        display?.release()
        display = null
    }
}

/** Captures what apps are playing (Android 10+). Apps that opt out of capture stay silent. */
class AudioCapture(private val projection: MediaProjection) {
    private var record: AudioRecord? = null
    private var thread: Thread? = null
    @Volatile private var running = false

    /** 48 kHz stereo 16-bit little-endian PCM, about 10 ms per call (capture thread). */
    @Volatile var onPcm: ((ByteArray) -> Unit)? = null

    @SuppressLint("MissingPermission")
    @Synchronized
    fun start(): Boolean {
        stop()
        return try {
            val config = AudioPlaybackCaptureConfiguration.Builder(projection)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                .build()
            val format = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(48_000)
                .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                .build()
            val minBuf = AudioRecord.getMinBufferSize(48_000, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT)
            val r = AudioRecord.Builder()
                .setAudioFormat(format)
                .setAudioPlaybackCaptureConfig(config)
                .setBufferSizeInBytes(max(minBuf, 1920 * 8))
                .build()
            r.startRecording()
            record = r
            running = true
            thread = Thread({ loop(r) }, "remotedesk-audio").apply { start() }
            true
        } catch (e: Exception) {
            Log.e(TAG, "Audio capture failed", e)
            false
        }
    }

    private fun loop(r: AudioRecord) {
        val chunk = ByteArray(1920) // 10 ms
        while (running) {
            val n = r.read(chunk, 0, chunk.size)
            if (n > 0) onPcm?.invoke(chunk.copyOf(n))
            else if (n < 0) break
        }
    }

    @Synchronized
    fun stop() {
        running = false
        thread?.join(300)
        thread = null
        record?.let {
            try { it.stop() } catch (_: Exception) {}
            it.release()
        }
        record = null
    }
}
