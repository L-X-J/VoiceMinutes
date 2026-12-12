package net.icxl.app.voiceminutes

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.SystemClock
import java.io.ByteArrayOutputStream

/**
 * One AAC-LC stream across all input blocks. Call from a single worker.
 * PCM is signed 16-bit little endian, mono, 16 kHz. The only retained raw
 * audio is the unfinished 1024-sample frame. No temporary files are used.
 */
internal class AacEncoder : AutoCloseable {
    private companion object {
        const val RATE = 16_000
        const val FRAME_BYTES = 1024 * 2
        const val MAX_BLOCK_BYTES = 30 * RATE * 2
        const val ADTS_BYTES = 7
        const val WAIT_US = 4_000L
        const val STALL_MS = 15_000L
    }

    private var codec: MediaCodec? = null
    private val info = MediaCodec.BufferInfo()
    private val frame = ByteArray(FRAME_BYTES)
    private val packet = ByteArray(8191) // ADTS frame length is a 13-bit field.
    private var used = 0
    private var payload = 0
    private var samples = 0L
    private var packets = 0L
    private var lastProgress = 0L

    fun encode(pcm: ByteArray, first: Boolean, last: Boolean): ByteArray {
        try {
            require(pcm.size <= MAX_BLOCK_BYTES && pcm.size % 2 == 0)
            if (first) start()
            val active = checkNotNull(codec)
            lastProgress = SystemClock.elapsedRealtime()
            val out = ByteArrayOutputStream(pcm.size / 5 + 1024)
            var pos = 0
            while (pos < pcm.size) {
                val count = minOf(FRAME_BYTES - used, pcm.size - pos)
                pcm.copyInto(frame, used, pos, pos + count)
                pos += count
                used += count
                if (used == FRAME_BYTES) {
                    queue(active, out, false)
                    used = 0
                }
            }
            if (last) {
                if (used != 0) {
                    frame.fill(0, used)
                    queue(active, out, false)
                }
                require(samples > 0)
                queue(active, out, true)
                while (!drain(active, out, 20_000L)) checkProgress()
                check(payload == 0 && packets > 0)
                close()
            }
            return out.toByteArray()
        } catch (e: Exception) {
            close()
            throw AudioProblem("无法压缩录音，请重试或检查设备是否支持 AAC 编码")
        }
    }

    private fun start() {
        close()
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

    private fun queue(active: MediaCodec, out: ByteArrayOutputStream, eos: Boolean) {
        while (true) {
            val index = active.dequeueInputBuffer(WAIT_US)
            if (index < 0) {
                // A full output queue can block new input until we release it.
                check(!drain(active, out, WAIT_US))
                checkProgress()
                continue
            }
            if (!eos) {
                val input = checkNotNull(active.getInputBuffer(index))
                input.clear()
                input.put(frame)
            }
            active.queueInputBuffer(
                index, 0, if (eos) 0 else FRAME_BYTES,
                samples * 1_000_000L / RATE,
                if (eos) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0,
            )
            lastProgress = SystemClock.elapsedRealtime()
            if (!eos) {
                samples += FRAME_BYTES / 2
                check(!drain(active, out, 0))
            }
            return
        }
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
