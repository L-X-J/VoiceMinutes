package net.icxl.app.voiceminutes

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.SystemClock
import java.io.ByteArrayOutputStream
import java.io.File

/** One open/unwrap per encoding session, including resumed legacy recordings. */
internal class AacVaultReader(private val vault: AudioVault, private var nextMs: Long) {
    fun read(dir: File, from: Long, to: Long): ByteArray {
        require(vault.dir == dir && from == nextMs && from >= 0 && to > from && to - from <= 30_000)
        val pcm = vault.read(from, to)
        if (pcm.size.toLong() != (to - from) * BYTES_MS) {
            pcm.fill(0)
            throw AudioProblem("无法读取完整录音，请检查原始文件")
        }
        nextMs = to
        return pcm
    }
}

/**
 * One AAC-LC stream across all input blocks. Call from a single worker.
 * PCM is signed 16-bit little endian, mono, 16 kHz. Keep the unfinished
 * 1024-sample frame and at most one cached vault block. No temporary files.
 */
internal class AacEncoder : AutoCloseable {
    private companion object {
        const val RATE = 16_000
        const val FRAME_BYTES = 1024 * 2
        const val MAX_BLOCK_BYTES = 30 * RATE * 2
        const val ADTS_BYTES = 7
        const val WAIT_US = 500L
        const val STALL_MS = 15_000L
    }

    private var codec: MediaCodec? = null
    private var reader: AacVaultReader? = null
    private val info = MediaCodec.BufferInfo()
    private val frame = ByteArray(FRAME_BYTES)
    private val packet = ByteArray(8191) // ADTS frame length is a 13-bit field.
    private var used = 0
    private var payload = 0
    private var samples = 0L
    private var packets = 0L
    private var lastProgress = 0L

    fun encodeVault(dir: File, from: Long, to: Long, first: Boolean, last: Boolean): ByteArray =
        encodeBlock(first, last) {
            if (first) reader = AacVaultReader(AudioVault.open(dir), from)
            checkNotNull(reader).read(dir, from, to)
        }

    fun encode(pcm: ByteArray, first: Boolean, last: Boolean) =
        encodeBlock(first, last) {
            check(reader == null)
            pcm
        }

    private inline fun encodeBlock(first: Boolean, last: Boolean, read: () -> ByteArray): ByteArray {
        var block: ByteArray? = null
        try {
            if (first) close()
            val pcm = read()
            block = pcm
            require(pcm.size <= MAX_BLOCK_BYTES && pcm.size % 2 == 0)
            if (first) start()
            val active = checkNotNull(codec)
            lastProgress = SystemClock.elapsedRealtime()
            val out = ByteArrayOutputStream(pcm.size / 5 + 1024)
            var pos = 0
            while (pos < pcm.size) {
                if (used == 0 && pcm.size - pos >= FRAME_BYTES) {
                    // Feed full frames directly. Only copy a split frame across blocks.
                    queue(active, out, pcm, pos)
                    pos += FRAME_BYTES
                    continue
                }
                val count = minOf(FRAME_BYTES - used, pcm.size - pos)
                pcm.copyInto(frame, used, pos, pos + count)
                pos += count
                used += count
                if (used == FRAME_BYTES) {
                    queue(active, out, frame)
                    used = 0
                }
            }
            if (last) {
                if (used != 0) {
                    frame.fill(0, used)
                    queue(active, out, frame)
                }
                require(samples > 0)
                queue(active, out, null)
                while (!drain(active, out, 20_000L)) checkProgress()
                check(payload == 0 && packets > 0)
                close()
            } else {
                check(!drain(active, out, 0))
            }
            return out.toByteArray()
        } catch (e: Exception) {
            close()
            if (e is AudioProblem) throw e
            throw AudioProblem("无法压缩录音，请重试或检查设备是否支持 AAC 编码")
        } finally {
            block?.fill(0)
        }
    }

    private fun start() {
        val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, RATE, 1)
        format.setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
        format.setInteger(MediaFormat.KEY_BIT_RATE, 48_000)
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, FRAME_BYTES)
        val next = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        codec = next
        next.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        next.start()
    }

    private fun checkProgress() {
        check(SystemClock.elapsedRealtime() - lastProgress < STALL_MS)
    }

    private fun queue(active: MediaCodec, out: ByteArrayOutputStream, pcm: ByteArray?, offset: Int = 0) {
        // Fill available input slots in a burst. Release output before waiting
        // for input so back-pressure never incurs two blocking codec calls.
        var index = active.dequeueInputBuffer(0L)
        while (index < 0) {
            check(!drain(active, out, 0L))
            checkProgress()
            index = active.dequeueInputBuffer(WAIT_US)
        }
        if (pcm != null) {
            val input = checkNotNull(active.getInputBuffer(index))
            input.clear()
            input.put(pcm, offset, FRAME_BYTES)
        }
        active.queueInputBuffer(
            index, 0, if (pcm == null) 0 else FRAME_BYTES,
            samples * 1_000_000L / RATE,
            if (pcm == null) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0,
        )
        lastProgress = SystemClock.elapsedRealtime()
        if (pcm != null) samples += FRAME_BYTES / 2
    }

    // Only the first dequeue may block. Drain all available packets before
    // feeding more input, retaining partial output across method calls.
    private fun drain(active: MediaCodec, out: ByteArrayOutputStream, waitUs: Long): Boolean {
        var wait = waitUs
        while (true) {
            checkProgress()
            val index = active.dequeueOutputBuffer(info, wait)
            wait = 0
            if (index == MediaCodec.INFO_TRY_AGAIN_LATER) return false
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                val format = active.outputFormat
                check(format.getInteger(MediaFormat.KEY_SAMPLE_RATE) == RATE)
                check(format.getInteger(MediaFormat.KEY_CHANNEL_COUNT) == 1)
                continue
            }
            if (index < 0) continue
            try {
                if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                    check(info.size <= packet.size - ADTS_BYTES - payload)
                    val data = checkNotNull(active.getOutputBuffer(index))
                    data.limit(info.offset + info.size)
                    data.position(info.offset)
                    data.get(packet, ADTS_BYTES + payload, info.size)
                    payload += info.size
                    if (info.flags and MediaCodec.BUFFER_FLAG_PARTIAL_FRAME == 0) {
                        val size = payload + ADTS_BYTES
                        // MPEG-4, no CRC, AAC LC, sampling index 8, mono.
                        packet[0] = 0xff.toByte()
                        packet[1] = 0xf1.toByte()
                        packet[2] = 0x60
                        packet[3] = (0x40 or (size ushr 11)).toByte()
                        packet[4] = (size ushr 3).toByte()
                        packet[5] = ((size shl 5) or 0x1f).toByte()
                        packet[6] = 0xfc.toByte()
                        out.write(packet, 0, size)
                        packets++
                        payload = 0
                    }
                }
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return true
                lastProgress = SystemClock.elapsedRealtime()
            } finally {
                active.releaseOutputBuffer(index, false)
            }
        }
    }

    override fun close() {
        val active = codec
        codec = null
        reader = null
        if (active != null) {
            runCatching { active.stop() }
            runCatching { active.release() }
        }
        frame.fill(0)
        packet.fill(0)
        used = 0
        payload = 0
        samples = 0
        packets = 0
    }
}
