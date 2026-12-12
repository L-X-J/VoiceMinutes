package net.icxl.app.voiceminutes

import android.media.AudioFormat
import java.nio.ByteBuffer

/**
 * One converter per decoder format. Copy from a direct codec buffer in bulk,
 * then work on the JVM array. Keep incomplete source frames (or groups of
 * frames) across buffers, including when a sample straddles two buffers.
 */
internal class ImportPcm(
    private val vault: AudioVault,
    val rate: Int,
    val channels: Int,
    val encoding: Int,
    private val checkActive: () -> Unit = {},
) {
    init {
        if (rate !in 4000..384000 || channels !in 1..32) {
            throw AudioProblem("录音采样率或声道数不受支持")
        }
    }

    private val width = when (encoding) {
        AudioFormat.ENCODING_PCM_16BIT -> 2
        AudioFormat.ENCODING_PCM_8BIT -> 1
        AudioFormat.ENCODING_PCM_24BIT_PACKED -> 3
        AudioFormat.ENCODING_PCM_32BIT, AudioFormat.ENCODING_PCM_FLOAT -> 4
        else -> throw AudioProblem("不支持这种音频编码")
    }
    private val frameSize = channels * width
    private val integerRatio =
        if (width == 2 && channels <= 2 && rate % RATE == 0) rate / RATE else 0
    private val groupSize = frameSize * maxOf(integerRatio, 1)
    private val sink = if (integerRatio == 0) MonoSink(vault) else null
    private val bytes = ByteArray(32 * 1024)
    private var held = 0

    fun consume(input: ByteBuffer) {
        while (input.hasRemaining()) {
            checkActive()
            val n = minOf(input.remaining(), bytes.size - held)
            input.get(bytes, held, n)
            val size = held + n
            val limit = size - size % groupSize
            if (limit > 0) {
                when {
                    integerRatio == 1 && channels == 1 -> vault.append(bytes, limit)
                    integerRatio > 0 -> downsample(limit)
                    else -> resample(limit, checkNotNull(sink))
                }
            }
            held = size - limit
            if (held > 0 && limit != 0) bytes.copyInto(bytes, 0, limit, size)
        }
    }

    // Dropping a final fractional output sample matches MonoSink's phase rule.
    fun finish() {
        sink?.drain()
        bytes.fill(0)
        held = 0
    }

    private fun shortAt(offset: Int): Int =
        (bytes[offset].toInt() and 255) or (bytes[offset + 1].toInt() shl 8)

    // 32/48/96 kHz audio can be averaged by whole frames. Apply the same
    // integer truncation as MonoSink: downmix each frame before averaging.
    // Output never advances faster than input, so compact in place.
    private fun downsample(limit: Int) {
        var pos = 0
        var out = 0
        while (pos < limit) {
            val stop = pos + groupSize
            var sum = 0
            if (channels == 1) {
                while (pos < stop) {
                    sum += shortAt(pos)
                    pos += 2
                }
            } else {
                while (pos < stop) {
                    sum += (shortAt(pos) + shortAt(pos + 2)) / 2
                    pos += 4
                }
            }
            val mono = sum / integerRatio
            bytes[out++] = mono.toByte()
            bytes[out++] = (mono shr 8).toByte()
        }
        vault.append(bytes, out)
    }

    private fun resample(limit: Int, mono: MonoSink) {
        var pos = 0
        if (width == 2 && channels <= 2) {
            while (pos < limit) {
                val left = shortAt(pos)
                val value = if (channels == 1) left else (left + shortAt(pos + 2)) / 2
                mono.sample(value, rate)
                pos += frameSize
            }
            return
        }
        while (pos < limit) {
            val stop = pos + frameSize
            var sum = 0
            while (pos < stop) {
                sum += when (encoding) {
                    AudioFormat.ENCODING_PCM_8BIT -> ((bytes[pos].toInt() and 255) - 128) shl 8
                    AudioFormat.ENCODING_PCM_FLOAT -> {
                        val bits = (shortAt(pos) and 65535) or (shortAt(pos + 2) shl 16)
                        (32767 * Float.fromBits(bits).coerceIn(-1f, 1f)).toInt()
                    }
                    // Take the high 16 bits of signed little-endian integer PCM.
                    else -> shortAt(pos + width - 2)
                }
                pos += width
            }
            mono.sample(sum / channels, rate)
        }
    }
}
