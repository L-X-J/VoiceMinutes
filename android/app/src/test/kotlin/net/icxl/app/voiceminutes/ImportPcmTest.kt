package net.icxl.app.voiceminutes

import android.media.AudioFormat
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.random.Random

class ImportPcmTest {
    @get:Rule val temp = TemporaryFolder()

    private fun writer() = AudioVault.create(temp.newFolder(), encrypted = false, importing = true)

    // Deliberately cut at byte boundaries. Includes nonzero codec offsets,
    // read-only direct buffers, and packets larger than converter scratch.
    private fun convert(bytes: ByteArray, rate: Int, channels: Int, format: Int): ByteArray {
        val output = writer()
        val converter = ImportPcm(output, rate, channels, format)
        val direct = ByteBuffer.allocateDirect(66000)
        val sizes = intArrayOf(1, 5, 8191, 33, 65000, 4087)
        var i = 0
        var pos = 0
        while (pos < bytes.size) {
            val count = minOf(bytes.size - pos, sizes[i++ % sizes.size])
            direct.clear()
            direct.position(9)
            direct.put(bytes, pos, count)
            direct.flip()
            direct.position(9)
            converter.consume(direct.asReadOnlyBuffer())
            pos += count
        }
        converter.finish()
        output.flush()
        val saved = AudioVault.open(output.dir)
        return saved.read(0, saved.duration())
    }

    @Test fun sixteenKhzMonoPreservedAcrossBulkStorageBoundary() {
        val pcm = Random(27).nextBytes(30043 * BYTES_MS)
        assertArrayEquals(pcm, convert(pcm, 16000, 1, AudioFormat.ENCODING_PCM_16BIT))
    }

    @Test fun signedStereoDownmixIsBitExactAtIntegerAndFractionalRates() {
        for (rate in listOf(8000, 16000, 32000, 44100, 48000, 96000)) {
            for (channels in listOf(1, 2, 6)) {
                val bytes = Random(rate + channels).nextBytes(rate * channels * 2)
                val input = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
                val expected = writer()
                val sink = MonoSink(expected)
                repeat(rate) {
                    var sum = 0
                    repeat(channels) { sum += input.short.toInt() }
                    sink.sample(sum / channels, rate)
                }
                sink.drain()
                expected.flush()
                assertArrayEquals(
                    "rate=$rate channels=$channels",
                    expected.read(0, 1000),
                    convert(bytes, rate, channels, AudioFormat.ENCODING_PCM_16BIT),
                )
            }
        }
    }

    @Test fun packedPcmAndFloatHaveCorrectEndianClampingAndPolarity() {
        val source = listOf(-32768, -32767, -127, 0, 1, 256, 12345, 32767)
        for ((format, width) in listOf(
            AudioFormat.ENCODING_PCM_8BIT to 1,
            AudioFormat.ENCODING_PCM_24BIT_PACKED to 3,
            AudioFormat.ENCODING_PCM_32BIT to 4,
            AudioFormat.ENCODING_PCM_FLOAT to 4,
        )) {
            val raw = ByteBuffer.allocate(16000 * width).order(ByteOrder.LITTLE_ENDIAN)
            val expected = ByteBuffer.allocate(32000).order(ByteOrder.LITTLE_ENDIAN)
            repeat(16000) {
                val value = source[it % source.size]
                val reference = when (format) {
                    AudioFormat.ENCODING_PCM_8BIT -> {
                        raw.put(((value shr 8) + 128).toByte())
                        (value shr 8) shl 8
                    }
                    AudioFormat.ENCODING_PCM_24BIT_PACKED -> {
                        raw.put(37)
                        raw.putShort(value.toShort())
                        value
                    }
                    AudioFormat.ENCODING_PCM_32BIT -> {
                        raw.putInt((value shl 16) or 0xcafe)
                        value
                    }
                    else -> {
                        val x = value / 16000f
                        raw.putFloat(x)
                        (32767 * x.coerceIn(-1f, 1f)).toInt()
                    }
                }
                expected.putShort(reference.toShort())
            }
            assertArrayEquals(expected.array(), convert(raw.array(), RATE, 1, format))
        }
    }

    @Test fun cancellationAndInvalidFormatsStopWithoutCompletingTheImport() {
        val vault = writer()
        assertThrows(AudioProblem::class.java) { ImportPcm(vault, 0, 1, AudioFormat.ENCODING_PCM_16BIT) }
        assertThrows(AudioProblem::class.java) { ImportPcm(vault, 16000, 33, AudioFormat.ENCODING_PCM_16BIT) }
        assertThrows(AudioProblem::class.java) { ImportPcm(vault, 16000, 1, -1) }
        var checks = 0
        val converter = ImportPcm(vault, RATE, 1, AudioFormat.ENCODING_PCM_16BIT) {
            if (++checks == 2) throw AudioProblem("已取消导入")
        }
        assertThrows(AudioProblem::class.java) { converter.consume(ByteBuffer.allocate(150000)) }
        assertEquals(2, checks)
        assertTrue(vault.ms in 1L..1024L)
        AudioVault.discardPartial(vault.dir)
        assertFalse(vault.dir.exists())
    }
}
