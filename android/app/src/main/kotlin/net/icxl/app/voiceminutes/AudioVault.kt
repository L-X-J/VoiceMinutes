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
private const val BLOCK = 2 * RATE * 2
private const val OVERHEAD = 12 + 16
private const val KEK = "net.icxl.app.voiceminutes.audio.v1"

// Only the wrapped per-recording key and independently authenticated chunks hit disk.
// Files are atomic so a power loss cannot corrupt already committed chunks.
internal class AudioVault(val dir: File, private val key: SecretKey) {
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

        private fun aad(index: Int) = ByteBuffer.allocate(8).putInt(0x564d0001).putInt(index).array()

        private fun seal(key: SecretKey, index: Int, data: ByteArray, size: Int): ByteArray {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.ENCRYPT_MODE, key)
            c.updateAAD(aad(index))
            check(c.iv.size == 12)
            return c.iv + c.doFinal(data, 0, size)
        }

        private fun unseal(key: SecretKey, index: Int, file: File): ByteArray {
            if (file.length() !in (OVERHEAD + 1L)..(OVERHEAD + BLOCK.toLong())) {
                throw AudioProblem("部分音频缺失或损坏")
            }
            val data = file.readBytes()
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 0, 12))
            c.updateAAD(aad(index))
            return c.doFinal(data, 12, data.size - 12)
        }

        private fun write(file: File, bytes: ByteArray) {
            if (file.exists()) throw AudioProblem("录音已存在，请换一个目录")
            val tmp = File(file.parentFile, file.name + ".tmp")
            FileOutputStream(tmp).use {
                it.write(bytes)
                it.fd.sync()
            }
            if (!tmp.renameTo(file)) throw AudioProblem("录音保存失败，请检查存储空间")
        }

        fun create(folder: File): AudioVault {
            if (!folder.isDirectory && !folder.mkdirs()) throw AudioProblem("无法创建录音文件")
            if (folder.usableSpace < 8L * 1024 * 1024) throw AudioProblem("存储空间不足")
            val raw = ByteArray(32).also { SecureRandom().nextBytes(it) }
            write(File(folder, "key.vm"), seal(wrappingKey(true), -1, raw, raw.size))
            return AudioVault(folder, SecretKeySpec(raw, "AES")).also { raw.fill(0) }
        }

        // Only called for an import that did not return a meeting.
        fun discardPartial(folder: File) {
            val chunk = Regex("[0-9]+[.]pcmg([.]tmp)?")
            folder.listFiles()?.forEach {
                if (it.isFile && (it.name == "key.vm" || chunk.matches(it.name))) it.delete()
            }
            folder.delete()
        }

        fun open(folder: File): AudioVault {
            val raw = unseal(wrappingKey(false), -1, File(folder, "key.vm"))
            return AudioVault(folder, SecretKeySpec(raw, "AES")).also { raw.fill(0) }
        }
    }

    private fun file(index: Int) = File(dir, "$index.pcmg")

    // Final partial block is the only one whose size can differ from BLOCK.
    fun duration(): Long {
        val count = dir.list()?.count { it.endsWith(".pcmg") } ?: 0
        if (count == 0) return 0L
        val last = unseal(key, count - 1, file(count - 1))
        return ((count - 1L) * BLOCK + last.size) / BYTES_MS
    }

    fun read(start: Long, end: Long): ByteArray {
        require(start >= 0 && end >= start && end - start <= 120000 && end <= Int.MAX_VALUE)
        val out = ByteArray(((end - start) * BYTES_MS).toInt())
        var offset = 0
        while (offset < out.size) {
            val pos = start * BYTES_MS + offset
            val index = (pos / BLOCK).toInt()
            val block = unseal(key, index, file(index))
            val inBlock = (pos % BLOCK).toInt()
            val n = minOf(out.size - offset, block.size - inBlock)
            if (n <= 0) break
            block.copyInto(out, offset, inBlock, inBlock + n)
            offset += n
            if (block.size < BLOCK) break
        }
        return if (offset == out.size) out else out.copyOf(offset)
    }

    private val pending = ByteArray(BLOCK)
    private var used = 0
    private var next = 0
    val ms: Long get() = (next * BLOCK.toLong() + used) / BYTES_MS

    fun append(bytes: ByteArray, length: Int) {
        var offset = 0
        while (offset < length) {
            val n = minOf(length - offset, BLOCK - used)
            bytes.copyInto(pending, used, offset, offset + n)
            used += n
            offset += n
            if (used == BLOCK) flush()
        }
    }

    fun flush() {
        if (used == 0) return
        if (dir.usableSpace < 4L * 1024 * 1024) throw AudioProblem("存储空间不足，已保留录好的片段")
        write(file(next), seal(key, next, pending, used))
        next++
        used = 0
    }
}

// Streaming downmix/resampler. A sample covers RATE ticks, an output frame
// covers sourceRate ticks. Preserve the fractional phase across codec buffers.
internal class MonoSink(private val vault: AudioVault) {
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
        if (size > 0) vault.append(bytes, size)
        size = 0
    }
}
