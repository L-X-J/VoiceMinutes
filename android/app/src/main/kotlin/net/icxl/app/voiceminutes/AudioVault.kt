package net.icxl.app.voiceminutes

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

internal class AudioProblem(message: String) : Exception(message)

internal const val RATE = 16_000
internal const val BYTES_MS = RATE / 1000 * 2
private const val LIVE = 2_000 * BYTES_MS
private const val BULK = 30_000 * BYTES_MS
private const val V1 = 0x564d0001
private const val V2 = 0x564d0002
private const val RAW = 0x564d5001
private const val OVERHEAD = 12 + 16
private const val KEK = "net.icxl.app.voiceminutes.audio.v1"

// Version 1 uses 2 s chunks. Bulk imports carry a version and block size
// inside the authenticated key envelope. Explicit plaintext recordings use
// a separate marker AND different suffixes, never an implicit fallback.
internal class AudioVault(
    val dir: File,
    private val key: SecretKey?,
    private val importing: Boolean = false,
) {
    val encrypted: Boolean get() = key != null
    private val blockSize = if (importing) BULK else LIVE
    private val suffix = when {
        encrypted -> ".pcmg"
        importing -> ".pcm30"
        else -> ".pcm2"
    }

    companion object {
        fun dir(context: Context, raw: String?): File {
            val dir = raw?.let { File(it).canonicalFile } ?: throw AudioProblem("录音路径无效")
            val root = context.dataDir.canonicalPath + File.separator
            if (!dir.path.startsWith(root) || dir.parentFile?.path == context.dataDir.canonicalPath) {
                throw AudioProblem("录音路径无效")
            }
            return dir
        }

        @Synchronized
        private fun wrappingKey(create: Boolean): SecretKey {
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            val found = store.getKey(KEK, null) as SecretKey?
            if (found != null) return found
            if (!create) throw AudioProblem("本机密钥已失效，无法打开这段录音")
            return KeyGenerator.getInstance("AES", "AndroidKeyStore").run {
                init(KeyGenParameterSpec.Builder(KEK, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setKeySize(256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build())
                generateKey()
            }
        }

        private val chunks = Regex("[0-9]+[.](pcmg|pcm2|pcm30)")
        private fun reserved(name: String): Boolean {
            val base = name.removeSuffix(".tmp")
            return base == "key.vm" || base == "plain.vm" || chunks.matches(base)
        }

        private fun corrupt(): Nothing = throw AudioProblem("录音密钥、格式标记或音频片段缺失或损坏")

        private fun aad(index: Int, bulk: Boolean) = if (bulk)
            ByteBuffer.allocate(12).putInt(V2).putInt(BULK).putInt(index).array()
        else ByteBuffer.allocate(8).putInt(V1).putInt(index).array()

        private fun marker(format: Int, size: Int) =
            ByteBuffer.allocate(8).putInt(format).putInt(size).array()

        private fun seal(key: SecretKey, index: Int, data: ByteArray, size: Int, bulk: Boolean): ByteArray {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.ENCRYPT_MODE, key)
            c.updateAAD(aad(index, bulk))
            val iv = c.iv
            check(iv.size == 12)
            val out = ByteArray(size + OVERHEAD)
            iv.copyInto(out)
            check(c.doFinal(data, 0, size, out, iv.size) == size + 16)
            return out
        }

        private fun unseal(key: SecretKey, index: Int, data: ByteArray, bulk: Boolean): ByteArray {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 0, 12))
            c.updateAAD(aad(index, bulk))
            return c.doFinal(data, 12, data.size - 12)
        }

        private fun write(file: File, bytes: ByteArray, size: Int = bytes.size) {
            if (file.exists()) throw AudioProblem("录音已存在，请换一个目录")
            val tmp = File(file.parentFile, file.name + ".tmp")
            try {
                FileOutputStream(tmp).use {
                    it.write(bytes, 0, size)
                    it.fd.sync()
                }
                if (!tmp.renameTo(file)) throw AudioProblem("录音保存失败，请检查存储空间")
            } finally {
                if (tmp.exists()) tmp.delete()
            }
        }

        fun create(folder: File, encrypted: Boolean = true, importing: Boolean = false): AudioVault {
            if (!folder.isDirectory && !folder.mkdirs()) throw AudioProblem("无法创建录音文件")
            if (folder.usableSpace < 8L * 1024 * 1024) throw AudioProblem("存储空间不足")
            if (folder.list()?.any(::reserved) != false) throw AudioProblem("录音已存在，请换一个目录")
            if (!encrypted) {
                write(File(folder, "plain.vm"), marker(RAW, if (importing) BULK else LIVE))
                return AudioVault(folder, null, importing)
            }
            return createEncrypted(folder, wrappingKey(true), importing)
        }

        internal fun createEncrypted(folder: File, wrapping: SecretKey, importing: Boolean): AudioVault {
            val raw = ByteArray(32).also { SecureRandom().nextBytes(it) }
            val descriptor = if (importing) marker(V2, BULK) + raw else raw
            return try {
                write(File(folder, "key.vm"), seal(wrapping, -1, descriptor, descriptor.size, false))
                AudioVault(folder, SecretKeySpec(raw, "AES"), importing)
            } finally {
                descriptor.fill(0)
                raw.fill(0)
            }
        }

        fun discardPartial(folder: File) {
            folder.listFiles()?.forEach {
                if (it.isFile && reserved(it.name)) it.delete()
            }
            folder.delete()
        }

        fun open(folder: File): AudioVault {
            val wrapped = File(folder, "key.vm")
            val plain = File(folder, "plain.vm")
            if (wrapped.exists() == plain.exists()) corrupt()
            if (wrapped.exists()) {
                if (wrapped.length() !in listOf(OVERHEAD + 32L, OVERHEAD + 40L)) corrupt()
                return openEncrypted(folder, wrappingKey(false))
            }
            if (plain.length() != 8L) corrupt()
            val bytes = plain.readBytes()
            val bulk = when {
                bytes.contentEquals(marker(RAW, LIVE)) -> false
                bytes.contentEquals(marker(RAW, BULK)) -> true
                else -> corrupt()
            }
            val vault = AudioVault(folder, null, bulk)
            // Reject mixed layouts even if a wrapped key has been removed.
            if (folder.list()?.any { chunks.matches(it) && !it.endsWith(vault.suffix) } != false) corrupt()
            return vault
        }

        internal fun openEncrypted(folder: File, wrapping: SecretKey): AudioVault {
            val file = File(folder, "key.vm")
            if (File(folder, "plain.vm").exists() ||
                file.length() !in listOf(OVERHEAD + 32L, OVERHEAD + 40L)) corrupt()
            val raw = unseal(wrapping, -1, file.readBytes(), false)
            return try {
                val bulk = raw.size == 40
                if (bulk && !raw.copyOfRange(0, 8).contentEquals(marker(V2, BULK))) corrupt()
                AudioVault(folder, SecretKeySpec(raw, raw.size - 32, 32, "AES"), bulk)
            } finally {
                raw.fill(0)
            }
        }
    }

    private fun file(index: Int) = File(dir, "$index$suffix")

    // At most one 30-second chunk per open reader. Playback and portable
    // backup both consume short adjacent windows from the same vault instance.
    private var cachedIndex = -1
    private var cached: ByteArray? = null
    private fun block(index: Int): ByteArray {
        if (importing && cachedIndex == index) return cached!!
        val path = file(index)
        val size = path.length() - if (encrypted) OVERHEAD else 0
        if (size !in 2L..blockSize.toLong() || size % 2 != 0L) corrupt()
        val data = path.readBytes()
        val pcm = if (key != null) unseal(key, index, data, importing) else data
        if (pcm.size.toLong() != size) corrupt()
        if (importing) {
            cached = pcm
            cachedIndex = index
        }
        return pcm
    }

    @Synchronized
    fun duration(): Long {
        val names = dir.list() ?: corrupt()
        val count = names.count { it.endsWith(suffix) }
        for (name in names) {
            if (!chunks.matches(name)) continue
            val i = name.substringBefore('.').toIntOrNull() ?: corrupt()
            if (i !in 0 until count || name != "$i$suffix") corrupt()
        }
        if (count == 0) return 0L
        val last = block(count - 1)
        return ((count - 1L) * blockSize + last.size) / BYTES_MS
    }

    @Synchronized
    fun read(start: Long, end: Long): ByteArray {
        require(start >= 0 && end >= start && end - start <= 120000 && end <= Int.MAX_VALUE)
        val out = ByteArray(((end - start) * BYTES_MS).toInt())
        var offset = 0
        while (offset < out.size) {
            val pos = start * BYTES_MS + offset
            val pcm = block((pos / blockSize).toInt())
            val inBlock = (pos % blockSize).toInt()
            val n = minOf(out.size - offset, pcm.size - inBlock)
            if (n <= 0) break
            pcm.copyInto(out, offset, inBlock, inBlock + n)
            offset += n
            if (pcm.size < blockSize) break
        }
        return if (offset == out.size) out else out.copyOf(offset)
    }

    private val pending by lazy(LazyThreadSafetyMode.NONE) { ByteArray(blockSize) }
    private var used = 0
    private var next = 0
    private var committed = 0L
    val ms: Long get() = (committed + used) / BYTES_MS

    fun append(bytes: ByteArray, length: Int) {
        require(length in 0..bytes.size)
        check(committed == next.toLong() * blockSize) { "音频已写入最后一段" }
        var offset = 0
        while (offset < length) {
            val n = minOf(length - offset, blockSize - used)
            bytes.copyInto(pending, used, offset, offset + n)
            used += n
            offset += n
            if (used == blockSize) flush()
        }
    }

    fun flush() {
        if (used == 0) return
        require(used % 2 == 0)
        if (dir.usableSpace < 4L * 1024 * 1024) throw AudioProblem("存储空间不足，已保留录好的片段")
        if (key != null) {
            write(file(next), seal(key, next, pending, used, importing))
        } else {
            write(file(next), pending, used)
        }
        next++
        committed += used
        used = 0
    }
}

// Streaming downmix/resampler. A sample covers RATE ticks, an output frame
// covers sourceRate ticks. Preserve the fractional phase across codec buffers.
internal class MonoSink(private val append: (ByteArray, Int) -> Unit) {
    constructor(vault: AudioVault) : this(vault::append)
    private val bytes = ByteArray(8192)
    private var size = 0
    private var ticks = 0
    private var acc = 0L
    private var rate = 0

    fun sample(pcm: Int, sourceRate: Int) {
        if (sourceRate == RATE) {
            emit(pcm)
            return
        }
        if (sourceRate != rate) {
            rate = sourceRate
            ticks = 0
            acc = 0
        }
        var left = RATE
        while (left > 0) {
            val n = minOf(rate - ticks, left)
            acc += pcm.toLong() * n
            left -= n
            ticks += n
            if (ticks == rate) {
                emit((acc / rate).toInt())
                ticks = 0
                acc = 0
            }
        }
    }

    private fun emit(value: Int) {
        bytes[size++] = value.toByte()
        bytes[size++] = (value shr 8).toByte()
        if (size == bytes.size) drain()
    }

    fun drain() {
        if (size > 0) append(bytes, size)
        size = 0
    }
}
