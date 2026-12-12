package net.icxl.app.voiceminutes

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import javax.crypto.AEADBadTagException
import javax.crypto.spec.SecretKeySpec

// Exercises the production chunk, resampler, and portable backup codecs with
// test-only ephemeral keys. AndroidKeyStore and microphone require a device.
class AudioStorageTest {
    @get:Rule val temp = TemporaryFolder()

    private fun vault(dir: File) =
        AudioVault(dir, SecretKeySpec(ByteArray(32) { (it * 7).toByte() }, "AES"))

    @Test fun sampleAccurateReadsAcrossChunks() {
        val dir = temp.newFolder()
        val writer = vault(dir)
        val pcm = ByteArray(9876 * 32) { (it * 7).toByte() }
        for (offset in pcm.indices step 346) {
            val part = pcm.copyOfRange(offset, minOf(offset + 346, pcm.size))
            writer.append(part, part.size)
        }
        assertEquals(9876L, writer.ms)
        assertEquals(8000L, vault(dir).duration()) // emulate interruption before final flush
        writer.flush()
        val audio = vault(dir)
        assertEquals(9876L, audio.duration())
        for ((a, b) in listOf(0 to 10, 1021 to 5555, 9000 to 9876, 1000 to 2000, 1 to 9876, 1999 to 2001)) {
            assertArrayEquals(pcm.copyOfRange(a * 32, b * 32), audio.read(a.toLong(), b.toLong()))
        }
        assertThrows(IllegalArgumentException::class.java) { audio.read(1, -1) }
        assertThrows(IllegalArgumentException::class.java) { audio.read(0, 120001) }
    }

    @Test fun rejectTamperedAndReorderedAudio() {
        val dir = temp.newFolder()
        val audio = vault(dir)
        val bytes = ByteArray(2 * 64000) { it.toByte() }
        audio.append(bytes, bytes.size)
        val first = File(dir, "0.pcmg")
        val second = File(dir, "1.pcmg")
        assertFalse(first.readBytes().contentEquals(second.readBytes()))
        first.writeBytes(second.readBytes())
        assertThrows(AEADBadTagException::class.java) { audio.read(0, 100) }
        second.writeBytes(second.readBytes().apply { this[500] = (this[500].toInt() xor 1).toByte() })
        assertThrows(AEADBadTagException::class.java) { audio.read(2000, 2200) }
    }

    @Test fun preservesSampleRateAcrossDecoderBoundaries() {
        for (rate in listOf(8000, 16000, 44100, 48000)) {
            val audio = vault(temp.newFolder())
            val mono = MonoSink(audio)
            repeat(3 * rate) {
                mono.sample(1111, rate)
                if (it % 691 == 0) mono.drain()
            }
            mono.drain()
            audio.flush()
            assertEquals(3000L, audio.duration())
            val expected = ByteArray(96000) { if (it % 2 == 0) 87 else 4 }
            assertArrayEquals(expected, audio.read(0, 3000))
        }
    }

    @Test fun archiveRoundTripRejectsReplaysAndIncorrectPassword() {
        val salt = ByteArray(32) { it.toByte() }
        val pass = "示例 password 1234"
        val frames = Backups.Frames(pass, salt)
        val blob = ByteArrayOutputStream()
        val pcm = ByteArray(64000) { (it * 7).toByte() }
        val footer = "done".toByteArray()
        DataOutputStream(blob).use {
            frames.write(it, pcm)
            frames.write(it, footer)
        }
        fun open() = DataInputStream(blob.toByteArray().inputStream())
        val read = Backups.Frames(pass, salt)
        open().use {
            assertArrayEquals(pcm, read.read(it, pcm.size))
            assertArrayEquals(footer, read.read(it, footer.size))
        }
        assertThrows(AEADBadTagException::class.java) { read.read(open(), pcm.size) }
        assertThrows(AEADBadTagException::class.java) {
            Backups.Frames("incorrect password", salt).read(open(), pcm.size)
        }
        assertThrows(IllegalArgumentException::class.java) { read.read(open(), 16) }
    }
}
