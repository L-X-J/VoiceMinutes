package net.icxl.app.voiceminutes

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.SystemClock
import android.provider.OpenableColumns
import java.io.File
import java.nio.ByteBuffer

internal object AudioImport {
    fun decode(
        context: Context, uri: Uri, dir: File, job: ProcessingJob, encrypted: Boolean = true
    ): Map<String, Any> {
        job.checkActive()
        job.stage = "正在读取音频"
        val name = runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                if (!it.moveToFirst()) return@use null
                val index = it.getColumnIndex(OpenableColumns.SIZE)
                if (index >= 0 && !it.isNull(index)) job.bytes = it.getLong(index).coerceAtLeast(0L)
                it.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { col -> col >= 0 }
                    ?.let { col -> it.getString(col)?.take(240) }
            }
        }.getOrNull() ?: "导入的录音"
        val ex = MediaExtractor()
        var owned = false
        var finished = false
        try {
            job.checkActive()
            ex.setDataSource(context, uri, null)
            job.checkActive()
            val id = (0 until ex.trackCount).firstOrNull {
                ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw AudioProblem("未找到音轨，请选择支持的音频文件")
            val format = ex.getTrackFormat(id)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: throw AudioProblem("无法读取录音格式")
            job.totalMs = runCatching { format.getLong(MediaFormat.KEY_DURATION).coerceAtLeast(0L) / 1000 }.getOrDefault(0L)
            val action = if (mime == MediaFormat.MIMETYPE_AUDIO_RAW) "转换" else "解码"
            job.stage = if (encrypted) "${action}并加密保存" else "${action}并保存到本机"
            ex.selectTrack(id)
            val vault = AudioVault.create(dir, encrypted = encrypted, importing = true)
            owned = true
            if (mime == MediaFormat.MIMETYPE_AUDIO_RAW) {
                val pcm = converter(format, vault, job)
                val buf = ByteBuffer.allocateDirect(1024 * 1024)
                while (true) {
                    job.checkActive()
                    buf.clear()
                    val n = ex.readSampleData(buf, 0)
                    if (n < 0) break
                    buf.position(0)
                    buf.limit(n)
                    pcm.consume(buf)
                    job.processedMs = vault.ms
                    if (!ex.advance()) break
                }
                pcm.finish()
            } else {
                val codec = MediaCodec.createDecoderByType(mime)
                try {
                    codec.configure(format, null, null, 0)
                    codec.start()
                    transcode(ex, codec, vault, job)
                } finally {
                    codec.release()
                }
            }
            job.checkActive()
            job.stage = "正在完成导入"
            val ms = vault.ms
            if (ms == 0L) throw AudioProblem("录音为空，无法导入")
            job.processedMs = ms
            vault.flush()
            job.checkActive()
            finished = true
            return mapOf("name" to name, "ms" to ms)
        } catch (e: AudioProblem) {
            throw e
        } catch (e: SecurityException) {
            throw AudioProblem("读取授权已失效，请重新选择文件")
        } catch (_: Exception) {
            throw AudioProblem("导入失败，请检查文件格式、文件完整性或存储空间")
        } finally {
            runCatching { ex.release() }
            if (owned && !finished) AudioVault.discardPartial(dir)
        }
    }

    private fun transcode(ex: MediaExtractor, codec: MediaCodec, vault: AudioVault, job: ProcessingJob) {
        val info = MediaCodec.BufferInfo()
        var exhausted = false
        var eos = false
        var pcm: ImportPcm? = null
        var last = SystemClock.elapsedRealtime()
        while (true) {
            job.checkActive()
            if (SystemClock.elapsedRealtime() - last > 20_000L) {
                throw AudioProblem("读取音频超时，请检查文件内容")
            }

            // Fill a bounded batch without waiting on a full input queue.
            // Output must be released before a backpressured decoder can proceed.
            var fed = 0
            while (!eos && fed < 8) {
                val index = codec.dequeueInputBuffer(0)
                if (index < 0) break
                job.checkActive()
                val count = if (exhausted) -1 else {
                    val input = checkNotNull(codec.getInputBuffer(index))
                    input.clear()
                    ex.readSampleData(input, 0)
                }
                if (count < 0) {
                    codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    eos = true
                } else {
                    codec.queueInputBuffer(index, 0, count, ex.sampleTime, 0)
                    exhausted = !ex.advance()
                }
                fed++
            }

            // Drain every ready frame. Block on the first output only if no
            // more input can be fed, including while waiting for decoder EOS.
            var waitUs = when {
                eos -> 5_000L
                fed == 0 -> 1_000L
                else -> 0L
            }
            for (attempt in 0 until 16) {
                job.checkActive()
                val index = codec.dequeueOutputBuffer(info, waitUs)
                waitUs = 0L
                if (index == MediaCodec.INFO_TRY_AGAIN_LATER) break
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    pcm = converter(codec.outputFormat, vault, job, pcm)
                    continue
                }
                if (index < 0) continue
                try {
                    if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                        val output = checkNotNull(codec.getOutputBuffer(index))
                        output.limit(info.offset + info.size)
                        output.position(info.offset)
                        val converter = pcm ?: converter(codec.outputFormat, vault, job).also { pcm = it }
                        converter.consume(output)
                        job.processedMs = vault.ms
                    }
                } finally {
                    codec.releaseOutputBuffer(index, false)
                }
                last = SystemClock.elapsedRealtime()
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                    pcm?.finish()
                    return
                }
            }
        }
    }

    private fun converter(
        format: MediaFormat,
        vault: AudioVault,
        job: ProcessingJob,
        previous: ImportPcm? = null,
    ): ImportPcm {
        val rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        val channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        val encoding = if (format.containsKey(MediaFormat.KEY_PCM_ENCODING))
            format.getInteger(MediaFormat.KEY_PCM_ENCODING) else AudioFormat.ENCODING_PCM_16BIT
        if (previous != null && previous.rate == rate && previous.channels == channels &&
            previous.encoding == encoding) return previous
        previous?.finish()
        return ImportPcm(vault, rate, channels, encoding, job::checkActive)
    }
}
