package net.icxl.app.voiceminutes

import java.net.URI
import java.io.File
import java.security.MessageDigest

internal data class OfflineModelFile(
    val id: String,
    val bytes: Long,
    val sha256: String,
    val primary: String,
    val fallback: String,
)

/** Pure transfer rules shared by the scheduler and HTTP reader. */
internal object OfflineModelPolicy {
    fun safeName(value: String): Boolean =
        value.length in 1..100 && value.matches(Regex("[A-Za-z0-9][A-Za-z0-9._-]*")) &&
            value != "." && value != ".."

    fun https(value: String): Boolean = runCatching {
        val uri = URI(value)
        uri.scheme == "https" && !uri.host.isNullOrEmpty() && uri.rawUserInfo == null && uri.fragment == null
    }.getOrDefault(false)

    fun validate(version: String, files: List<OfflineModelFile>) {
        require(safeName(version)) { "模型版本无效" }
        require(files.size == 2 && files.map { it.id }.toSet() == setOf("x-asr", "nemotron")) { "模型清单不完整" }
        files.forEach {
            require(it.bytes in 1..(2L * 1024 * 1024 * 1024)) { "模型长度无效" }
            require(it.sha256.matches(Regex("[a-fA-F0-9]{64}"))) { "模型摘要无效" }
            require((it.primary.isEmpty() || https(it.primary)) && https(it.fallback)) { "模型地址无效" }
        }
    }

    fun wifiAllowed(wifi: Boolean, cellularTransport: Boolean, vpn: Boolean, cellularAllowed: Boolean): Boolean =
        cellularAllowed || (wifi && !cellularTransport && !vpn)

    fun validRange(header: String?, offset: Long, total: Long, length: Long): Boolean {
        val match = Regex("bytes (\\d+)-(\\d+)/(\\d+)").matchEntire(header ?: "") ?: return false
        val (start, end, full) = match.destructured
        val a = start.toLongOrNull() ?: return false
        val b = end.toLongOrNull() ?: return false
        val c = full.toLongOrNull() ?: return false
        return a == offset && b >= a && b < total && c == total && (length < 0 || length == b - a + 1)
    }

    // A primary attempt plus two retries; a fallback attempt plus one retry.
    fun retryLimit(source: String): Int = if (source == "primary") 2 else 1
    fun strongEtag(value: String?): String? = value?.takeIf { it.isNotBlank() && !it.startsWith("W/") }
}

internal object OfflineModelPackages {
    fun valid(file: File, spec: OfflineModelFile, checkActive: () -> Unit): Boolean {
        if (!file.isFile || file.length() != spec.bytes) return false
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered(128 * 1024).use { input ->
            val buffer = ByteArray(128 * 1024)
            while (true) {
                checkActive()
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        checkActive()
        return digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) } == spec.sha256
    }
}
