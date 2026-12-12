package net.icxl.app.voiceminutes

import android.content.Context
import android.net.Uri
import io.flutter.plugin.common.MethodCall
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

// VMB1 portable encrypted archive. The locally wrapped audio keys never leave
// the device. Order, final frame and lengths are checked before accepting a file.
internal object Backups {
    private const val HEADER = 0x564d4201
    private const val MAX_META = 32 * 1024 * 1024
    private val idPattern = Regex("^[a-zA-Z0-9_-]{1,128}$")

    internal class Frames(password: String, salt: ByteArray) {
        private var index = 0L
        private val key: SecretKeySpec

        init {
            if (password.length !in 8..1024) throw AudioProblem("备份密码须为 8 至 1024 个字符")
            val spec = PBEKeySpec(password.toCharArray(), salt, 600_000, 256)
            try {
                key = SecretKeySpec(SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
                    .generateSecret(spec).encoded, "AES")
            } finally {
                spec.clearPassword()
            }
        }

        // Each archive has a fresh random 256-bit salt and derived key.
        private fun cipher(mode: Int): Cipher {
            val nonce = ByteBuffer.allocate(12).putInt(HEADER).putLong(index++).array()
            return Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(mode, key, GCMParameterSpec(128, nonce))
                updateAAD(nonce)
            }
        }

        fun write(out: DataOutputStream, raw: ByteArray) {
            val encrypted = cipher(Cipher.ENCRYPT_MODE).doFinal(raw)
            out.writeInt(encrypted.size)
            out.write(encrypted)
        }

        fun read(input: DataInputStream, limit: Int): ByteArray {
            val length = input.readInt()
            require(length in 16..(limit + 16))
            val bytes = ByteArray(length)
            input.readFully(bytes)
            return cipher(Cipher.DECRYPT_MODE).doFinal(bytes)
        }
    }

    fun save(context: Context, uri: Uri, call: MethodCall): Boolean {
        val dirs = call.argument<Map<String, String>>("dirs") ?: emptyMap()
        val metadata = call.argument<String>("metadata")!!.toByteArray()
        if (metadata.size > MAX_META || dirs.size > 50000) throw AudioProblem("备份过大，请减少会议数量")
        val salt = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val frames = Frames(call.argument<String>("password")!!, salt)
        val stream = context.contentResolver.openOutputStream(uri, "wt") ?: throw AudioProblem("无法创建备份")
        DataOutputStream(stream.buffered()).use { out ->
            out.writeInt(HEADER)
            out.write(salt)
            frames.write(out, metadata)
            frames.write(out, ByteBuffer.allocate(4).putInt(dirs.size).array())
            for ((id, dir) in dirs) {
                require(idPattern.matches(id))
                val audio = AudioVault.open(AudioVault.dir(context, dir))
                val ms = audio.duration()
                require(ms in 1..Int.MAX_VALUE.toLong())
                frames.write(out, ByteBuffer.allocate(8 + id.length).putLong(ms).put(id.toByteArray()).array())
                var offset = 0L
                while (offset < ms) {
                    val limit = minOf(offset + 2000, ms)
                    val segment = audio.read(offset, limit)
                    require(segment.size.toLong() == (limit - offset) * BYTES_MS)
                    frames.write(out, segment)
                    offset = limit
                }
            }
            frames.write(out, "done".toByteArray())
        }
        return true
    }

    fun restore(context: Context, uri: Uri, call: MethodCall): String {
        val root = AudioVault.dir(context, call.argument<String>("root"))
        if (!root.isDirectory && !root.mkdirs()) throw AudioProblem("无法创建恢复目录")
        val created = mutableListOf<File>()
        try {
            val stream = context.contentResolver.openInputStream(uri) ?: throw AudioProblem("无法读取文件")
            return DataInputStream(stream.buffered()).use { input ->
                if (input.readInt() != HEADER) throw AudioProblem("请选择声笺加密备份文件")
                val salt = ByteArray(32).also { input.readFully(it) }
                val frames = Frames(call.argument<String>("password")!!, salt)
                val metadata = frames.read(input, MAX_META).decodeToString(throwOnInvalidSequence = true)
                val count = ByteBuffer.wrap(frames.read(input, 4)).int
                require(count in 0..50000)
                repeat(count) {
                    val header = ByteBuffer.wrap(frames.read(input, 136))
                    val ms = header.long
                    require(ms in 1..Int.MAX_VALUE.toLong())
                    val id = ByteArray(header.remaining()).also { header.get(it) }.toString(Charsets.UTF_8)
                    require(idPattern.matches(id))
                    val dir = File(root, id)
                    if (!dir.mkdir()) throw AudioProblem("目标目录已有同名会议，请在空白目录恢复")
                    created.add(dir)
                    // A restored meeting always starts protected on the new device.
                    val vault = AudioVault.create(dir, encrypted = true, importing = true)
                    var offset = 0L
                    while (offset < ms) {
                        val len = minOf(ms - offset, 2000)
                        val expected = len.toInt() * BYTES_MS
                        val segment = frames.read(input, expected)
                        require(segment.size == expected)
                        vault.append(segment, expected)
                        offset += len
                    }
                    vault.flush()
                }
                require(frames.read(input, 4).contentEquals("done".toByteArray()) && input.read() == -1)
                metadata
            }
        } catch (e: Exception) {
            for (dir in created) dir.deleteRecursively()
            if (e is AudioProblem) throw e
            throw AudioProblem("无法恢复，请确认密码和备份文件是否完整")
        }
    }
}
