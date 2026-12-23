package net.icxl.app.voiceminutes

import android.content.Context
import android.media.*
import android.os.SystemClock
import java.io.File

internal class AudioPlayer(context: Context) {
    private val manager = context.getSystemService(AudioManager::class.java)!!
    private val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
    private var track: AudioTrack? = null
    private var focus: AudioFocusRequest? = null
    private var ms = 0L
    private var start = 0L
    private var limit = 0L
    private var error: String? = null

    @Synchronized
    fun position(): Map<String, Any?> {
        track?.let { ms = minOf(limit, start + it.playbackHeadPosition.toLong() * 1000 / RATE) }
        return mapOf("ms" to ms, "playing" to (track != null), "error" to error)
    }

    @Synchronized
    fun stop(reset: Boolean = true) {
        position()
        val t = track
        track = null
        if (reset) {
            ms = 0
            error = null
        }
        runCatching { t?.pause() }
        runCatching { t?.flush() }
        // The playback thread owns release, even when seeking rapidly.
        focus?.let { manager.abandonAudioFocusRequest(it) }
        focus = null
    }

    @Synchronized
    fun play(dir: File, fromMs: Long, speed: Float, endMs: Long? = null) {
        stop()
        if (Mic.state != "idle") throw AudioProblem("录音期间无法回放")
        val vault = AudioVault.open(dir)
        val duration = vault.duration()
        if (duration <= 0) throw AudioProblem("录音为空，无法播放")
        val end = minOf(endMs ?: duration, duration)
        if (endMs != null && fromMs !in 0 until end) throw AudioProblem("录音播放范围无效")
        limit = end
        start = if (fromMs in 0 until end) fromMs else 0L
        ms = start
        val f = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(attributes)
            .setOnAudioFocusChangeListener { if (it < 0) stop(false) }.build()
        if (manager.requestAudioFocus(f) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            throw AudioProblem("音频设备正被占用，请稍后重试")
        }
        focus = f
        var candidate: AudioTrack? = null
        try {
            val t = AudioTrack.Builder().setAudioAttributes(attributes)
                .setAudioFormat(AudioFormat.Builder().setSampleRate(RATE)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setBufferSizeInBytes(maxOf(32000,
                    2 * AudioTrack.getMinBufferSize(RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)))
                .setTransferMode(AudioTrack.MODE_STREAM).build()
            candidate = t
            t.playbackParams = PlaybackParams().allowDefaults().setSpeed(speed.coerceIn(0.5f, 2f))
            t.play()
            track = t
            val offset = start
            Thread({ pump(vault, t, offset, end) }, "VM.playback").start()
        } catch (e: Exception) {
            stop()
            candidate?.release()
            throw AudioProblem("播放失败，请检查音频设备")
        }
    }

    private fun pump(vault: AudioVault, t: AudioTrack, offset: Long, end: Long) {
        var cursor = offset
        var failed = false
        try {
            while (cursor < end && synchronized(this) { track === t }) {
                val next = minOf(end, (cursor / 2000 + 1) * 2000)
                val block = vault.read(cursor, next)
                var i = 0
                while (i < block.size && synchronized(this) { track === t }) {
                    val n = t.write(block, i, block.size - i, AudioTrack.WRITE_NON_BLOCKING)
                    if (n < 0) throw AudioProblem("无法播放录音")
                    if (n == 0) Thread.sleep(15) else i += n
                }
                cursor = next
            }
            val frames = (end - offset) * RATE / 1000
            // A streaming AudioTrack can wait for a full buffer before starting.
            // Prime short clips with silence, never with the following speech.
            val padding = t.bufferSizeInFrames - frames
            if (padding > 0 && synchronized(this) { track === t }) {
                val silence = ByteArray(padding.toInt() * 2)
                t.write(silence, 0, silence.size, AudioTrack.WRITE_NON_BLOCKING)
            }
            val deadline = SystemClock.elapsedRealtime() + 3500
            while (synchronized(this) { track === t } &&
                t.playbackHeadPosition.toLong() < frames && SystemClock.elapsedRealtime() < deadline) {
                Thread.sleep(20)
            }
        } catch (_: Exception) {
            failed = true
        } finally {
            synchronized(this) {
                if (track === t) {
                    stop(false)
                    if (failed) error = "播放中断，录音可能损坏" else ms = end
                }
            }
            t.release()
        }
    }
}
