package net.icxl.app.voiceminutes

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.ByteBuffer
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec

class AudioVaultModesTest {
    @get:Rule val temp = TemporaryFolder()
    private val master = SecretKeySpec(ByteArray(32) { (it + 37).toByte() }, "AES")

    @Test fun encryptedAndPrivateModesPreserveExactPositionsAndDurability() {
        for (encrypted in listOf(true, false)) for (importing in listOf(true, false)) {
            val dir = temp.newFolder()
            fun open(): AudioVault = if (encrypted) AudioVault.openEncrypted(dir, master) else AudioVault.open(dir)
            val writer = if (encrypted) AudioVault.createEncrypted(dir, master, importing)
                else AudioVault.create(dir, encrypted = false, importing = importing)
            val blockMs = if (importing) 30000 else 2000
            val totalMs = 2L * blockMs + 271
            val pcm = ByteArray((totalMs * BYTES_MS).toInt()) { ((it * 7) xor (it / 2047)).toByte() }
            writer.append(pcm, pcm.size)
            assertEquals(totalMs, writer.ms)
            // Interrupted live sessions have a guaranteed commit every two seconds.
            assertEquals(2L * blockMs, open().duration())
            writer.flush()
            assertEquals(totalMs, writer.ms)
            val reader = open()
            assertEquals(encrypted, reader.encrypted)
            assertEquals(totalMs, reader.duration())
            assertEquals(3, dir.list()!!.count { ".pcm" in it })
            if (!encrypted) {
                assertFalse(File(dir, "key.vm").exists())
                val first = dir.listFiles()!!.first { it.name.startsWith("0.pcm") }
                assertArrayEquals(pcm.copyOfRange(0, blockMs * BYTES_MS), first.readBytes())
            }
            // Exercise sequential 2-second backup windows and random seek straddling chunks.
            for (i in 0L until totalMs step 2000) {
                val end = minOf(i + 2000, totalMs)
                assertArrayEquals(pcm.copyOfRange(i.toInt() * 32, end.toInt() * 32), reader.read(i, end))
            }
            assertArrayEquals(
                pcm.copyOfRange((blockMs - 1) * BYTES_MS, pcm.size),
                reader.read(blockMs - 1L, totalMs)
            )
            assertArrayEquals(pcm, reader.read(0, totalMs))
        }
    }

    @Test fun readsLegacyVersionOneFilesCreatedOutsideTheCurrentCodec() {
        val dir = temp.newFolder()
        val key = SecretKeySpec(ByteArray(32) { (it * 3).toByte() }, "AES")
        fun oldChunk(k: SecretKeySpec, i: Int, bytes: ByteArray): ByteArray {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.ENCRYPT_MODE, k)
            c.updateAAD(ByteBuffer.allocate(8).putInt(0x564d0001).putInt(i).array())
            return c.iv + c.doFinal(bytes)
        }
        val pcm = ByteArray(2 * 64000) { (it / 7).toByte() }
        File(dir, "key.vm").writeBytes(oldChunk(master, -1, key.encoded))
        for (i in 0..1) {
            File(dir, "$i.pcmg").writeBytes(oldChunk(key, i, pcm.copyOfRange(i * 64000, (i + 1) * 64000)))
        }
        val reader = AudioVault.openEncrypted(dir, master)
        assertTrue(reader.encrypted)
        assertEquals(4000L, reader.duration())
        assertArrayEquals(pcm, reader.read(0, 4000))
    }

    @Test fun noFallbackWhenKeysAreLostOrMarkersConflict() {
        val dir = temp.newFolder()
        val writer = AudioVault.createEncrypted(dir, master, true)
        writer.append(ByteArray(32000), 32000)
        writer.flush()
        val plain = temp.newFolder()
        AudioVault.create(plain, encrypted = false, importing = true)
        val key = File(dir, "key.vm")
        File(plain, "plain.vm").copyTo(File(dir, "plain.vm"))
        assertThrows(AudioProblem::class.java) { AudioVault.open(dir) }
        assertTrue(key.delete())
        // A planted plain marker cannot reclassify existing encrypted chunks.
        assertThrows(AudioProblem::class.java) { AudioVault.open(dir) }
        assertTrue(File(dir, "plain.vm").delete())
        assertThrows(AudioProblem::class.java) { AudioVault.open(dir) }
    }

    @Test fun rejectCorruptionOfEitherModeAndMissingBlocks() {
        val raw = temp.newFolder()
        AudioVault.create(raw, encrypted = false, importing = true).apply {
            append(ByteArray(2 * 960000), 2 * 960000)
        }
        val marker = File(raw, "plain.vm")
        val old = marker.readBytes()
        marker.writeBytes(old.clone().apply { this[6] = (this[6].toInt() xor 1).toByte() })
        assertThrows(AudioProblem::class.java) { AudioVault.open(raw) }
        marker.writeBytes(old)
        assertTrue(File(raw, "0.pcm30").delete())
        assertThrows(AudioProblem::class.java) { AudioVault.open(raw).duration() }

        val encrypted = temp.newFolder()
        AudioVault.createEncrypted(encrypted, master, true).apply {
            append(ByteArray(64000), 64000)
            flush()
        }
        val chunk = File(encrypted, "0.pcmg")
        chunk.writeBytes(chunk.readBytes().apply { this[128] = (this[128].toInt() xor 1).toByte() })
        assertThrows(AEADBadTagException::class.java) {
            AudioVault.openEncrypted(encrypted, master).read(0, 15)
        }
        val key = File(encrypted, "key.vm")
        key.writeBytes(key.readBytes().apply { this[20] = (this[20].toInt() xor 1).toByte() })
        assertThrows(AEADBadTagException::class.java) { AudioVault.openEncrypted(encrypted, master) }
    }

    @Test fun cancellationRemovesPartialMarkersAndSegmentsOnly() {
        val dir = temp.newFolder()
        val keep = File(dir, "other.txt").apply { writeText("ok") }
        for (name in listOf("plain.vm", "key.vm", "0.pcm2", "1.pcm30", "2.pcmg")) {
            File(dir, name).writeBytes(byteArrayOf(1))
            File(dir, "$name.tmp").writeBytes(byteArrayOf(2))
        }
        AudioVault.discardPartial(dir)
        assertEquals(listOf(keep), dir.listFiles()!!.toList())
        assertEquals("ok", keep.readText())
    }
}
