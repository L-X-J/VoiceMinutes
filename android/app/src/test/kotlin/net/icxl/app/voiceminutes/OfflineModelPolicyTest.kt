package net.icxl.app.voiceminutes

import org.junit.Assert.*
import org.junit.Test
import org.junit.Rule
import org.junit.rules.TemporaryFolder
import java.io.IOException
import java.security.MessageDigest

class OfflineModelPolicyTest {
    @get:Rule val temporary = TemporaryFolder()
    private fun files() = listOf("x-asr", "nemotron").map {
        OfflineModelFile(it, 100, "ab".repeat(32), "", "https://example.com/$it.tar.bz2")
    }

    @Test fun nonMeteredCellularAndVpnCannotPassWifiPermission() {
        assertTrue(OfflineModelPolicy.wifiAllowed(true, false, false, false))
        assertFalse(OfflineModelPolicy.wifiAllowed(false, true, false, false))
        assertFalse(OfflineModelPolicy.wifiAllowed(true, true, false, false))
        assertFalse(OfflineModelPolicy.wifiAllowed(true, false, true, false))
        assertTrue(OfflineModelPolicy.wifiAllowed(false, true, true, true))
    }

    @Test fun partialResponseMustMatchOffsetLengthAndWholePackage() {
        assertTrue(OfflineModelPolicy.validRange("bytes 40-99/100", 40, 100, 60))
        assertTrue(OfflineModelPolicy.validRange("bytes 40-99/100", 40, 100, -1))
        assertFalse(OfflineModelPolicy.validRange("bytes 0-99/100", 40, 100, 100))
        assertFalse(OfflineModelPolicy.validRange("bytes 40-98/100", 40, 100, 60))
        assertFalse(OfflineModelPolicy.validRange("bytes 40-100/100", 40, 100, 61))
        assertFalse(OfflineModelPolicy.validRange("bytes 40-99/101", 40, 100, 60))
        assertFalse(OfflineModelPolicy.validRange("bytes */100", 40, 100, 60))
        assertFalse(OfflineModelPolicy.validRange(null, 40, 100, 60))
    }

    @Test fun rejectsEscapingPathsUnknownFilesAndUnsafeRedirects() {
        OfflineModelPolicy.validate("2026.12-v1", files())
        for (version in listOf("../model", "/tmp/model", "..", "v1/model", "")) {
            assertThrows(IllegalArgumentException::class.java) { OfflineModelPolicy.validate(version, files()) }
        }
        assertThrows(IllegalArgumentException::class.java) { OfflineModelPolicy.validate("v1", files().take(1)) }
        assertThrows(IllegalArgumentException::class.java) {
            OfflineModelPolicy.validate("v1", files().map { it.copy(id = "x-asr") })
        }
        for (url in listOf("http://example.com/model", "https://name:secret@example.com/model", "file:///tmp/model")) {
            assertFalse(OfflineModelPolicy.https(url))
            assertThrows(IllegalArgumentException::class.java) {
                OfflineModelPolicy.validate("v1", files().map { it.copy(fallback = url) })
            }
        }
    }

    @Test fun retriesAreBoundedAndWeakEtagsCannotAuthorizeAppend() {
        assertEquals(2, OfflineModelPolicy.retryLimit("primary"))
        assertEquals(1, OfflineModelPolicy.retryLimit("fallback"))
        assertNull(OfflineModelPolicy.strongEtag("W/\"version\""))
        assertNull(OfflineModelPolicy.strongEtag(""))
        assertEquals("\"version\"", OfflineModelPolicy.strongEtag("\"version\""))
        val previous = OfflineModelRecord(files().first().copy(primary = "https://example.com/main"))
        previous.source = "fallback"
        assertEquals("primary", previous.forRetry(40).source)
        previous.etag = "\"version\""
        assertEquals("fallback", previous.forRetry(40).source)
        assertEquals("primary", previous.forRetry(0).source)
        assertNull(previous.forRetry(0).validator)
    }

    @Test fun retryCreditsEachCompleteOrResumablePackageOnlyOnce() {
        val record = OfflineModelRecord(files().first())
        assertEquals(0L, record.retainedBytes(0, 40))
        record.etag = "W/\"weak\""
        assertEquals(0L, record.retainedBytes(0, 40))
        assertEquals(100L, record.retainedBytes(0, 100))
        record.modified = "Wed, 23 Dec 2026 08:00:00 GMT"
        assertEquals(40L, record.retainedBytes(0, 40))
        assertEquals(0L, record.retainedBytes(0, 101))
        record.modified = ""
        record.etag = "\"strong\""
        assertEquals(40L, record.forRetry(40).retainedBytes(0, 40))
        assertEquals(100L, record.retainedBytes(100, 40))
    }

    @Test fun completePackageRequiresBothLengthAndSha256() {
        val bytes = ByteArray(300_000) { (it * 31).toByte() }
        val hash = MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it.toInt() and 0xff) }
        val spec = files().first().copy(bytes = bytes.size.toLong(), sha256 = hash)
        val file = temporary.newFile("x-asr.tar.bz2.part")
        file.writeBytes(bytes)
        assertTrue(OfflineModelPackages.valid(file, spec) {})
        file.writeBytes(bytes.copyOf(bytes.size - 1))
        assertFalse(OfflineModelPackages.valid(file, spec) {})
        file.writeBytes(bytes.apply { this[150_000] = (this[150_000].toInt() xor 1).toByte() })
        assertFalse(OfflineModelPackages.valid(file, spec) {})
    }

    @Test fun cancellationInterruptsPackageVerificationBeforePublication() {
        val file = temporary.newFile("nemotron.tar.bz2.part")
        file.writeBytes(ByteArray(300_000))
        var chunks = 0
        assertThrows(IOException::class.java) {
            OfflineModelPackages.valid(file, files().last().copy(bytes = file.length())) {
                if (++chunks == 2) throw IOException("cancelled")
            }
        }
        assertEquals(2, chunks)
        assertTrue(file.exists())
    }
}
