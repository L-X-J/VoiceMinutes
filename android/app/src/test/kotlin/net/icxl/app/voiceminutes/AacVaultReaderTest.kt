package net.icxl.app.voiceminutes

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import javax.crypto.spec.SecretKeySpec

class AacVaultReaderTest {
    @get:Rule val temp = TemporaryFolder()

    @Test fun nativeReadsKeepOffsetsAcrossAllStorageLayouts() {
        val master = SecretKeySpec(ByteArray(32) { (it + 3).toByte() }, "AES")
        val pcm = ByteArray(34520 * BYTES_MS) { (it xor (it ushr 8)).toByte() }
        for (encrypted in listOf(true, false)) for (bulk in listOf(true, false)) {
            val dir = temp.newFolder()
            val writer = if (encrypted) AudioVault.createEncrypted(dir, master, bulk)
                else AudioVault.create(dir, encrypted = false, importing = bulk)
            writer.append(pcm, pcm.size)
            writer.flush()
            val vault = if (encrypted) AudioVault.openEncrypted(dir, master) else AudioVault.open(dir)
            val reader = AacVaultReader(vault, 1250)
            assertArrayEquals(
                pcm.copyOfRange(1250 * BYTES_MS, 31250 * BYTES_MS),
                reader.read(dir, 1250, 31250)
            )
            assertArrayEquals(
                pcm.copyOfRange(31250 * BYTES_MS, pcm.size),
                reader.read(dir, 31250, 34520)
            )
        }
    }

    @Test fun refusesDifferentSourceDiscontinuitiesAndShortReads() {
        val dir = temp.newFolder()
        val writer = AudioVault.create(dir, encrypted = false)
        writer.append(ByteArray(100 * BYTES_MS), 100 * BYTES_MS)
        writer.flush()
        val reader = AacVaultReader(AudioVault.open(dir), 0)
        assertThrows(IllegalArgumentException::class.java) { reader.read(temp.newFolder(), 0, 1) }
        assertThrows(IllegalArgumentException::class.java) { reader.read(dir, 1, 10) }
        assertThrows(IllegalArgumentException::class.java) { reader.read(dir, 0, 30001) }
        assertThrows(IllegalArgumentException::class.java) { reader.read(dir, 0, 0) }
        assertThrows(AudioProblem::class.java) { reader.read(dir, 0, 101) }
        assertArrayEquals(ByteArray(100 * BYTES_MS), reader.read(dir, 0, 100))
    }
}
