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
import java.nio.ByteOrder

internal object AudioImport {
    fun decode(context: Context, uri: Uri, dir: File, job: ProcessingJob): Map<String, Any> {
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
            job.stage = "解码并加密保存"
            ex.selectTrack(id)
            val vault = AudioVault.create(dir)
            owned = true
            val sink = MonoSink(vault)
            if (mime == MediaFormat.MIMETYPE_AUDIO_RAW) {
                val buf = ByteBuffer.allocateDirect(1024 * 1024)
                while (true) {
                    job.checkActive()
                    buf.clear()
                    val n = ex.readSampleData(buf, 0)
                    if (n < 0) break
                    buf.position(0)
                    buf.limit(n)
                    convert(buf, format, sink)
                    job.processedMs = vault.ms
                    if (!ex.advance()) break
                }
            } else {
                val codec = MediaCodec.createDecoderByType(mime)
                try {
                    codec.configure(format, null, null, 0)
                    codec.start()
                    transcode(ex, codec, sink, vault, job)
                } finally {
                    codec.release()
                }
            }
            job.checkActive()
            job.stage = "正在完成导入"
            sink.drain()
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

    private fun transcode(ex: MediaExtractor, codec: MediaCodec, sink: MonoSink, vault: AudioVault, job: ProcessingJob) {
        val info = MediaCodec.BufferInfo()
        var eos = false
        var decodedFormat: MediaFormat? = null
        var last = SystemClock.elapsedRealtime()
        while (true) {
            job.checkActive()
            if (SystemClock.elapsedRealtime() - last > 20000) throw AudioProblem("读取音频超时，请检查文件内容")
            if (!eos) {
                val i = codec.dequeueInputBuffer(1000)
                if (i >= 0) {
                    val input = codec.getInputBuffer(i)!!
                    input.clear()
                    val count = ex.readSampleData(input, 0)
                    if (count < 0) {
                        codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        eos = true
                    } else {
                        codec.queueInputBuffer(i, 0, count, ex.sampleTime, 0)
                        ex.advance()
                    }
                }
            }
            val o = codec.dequeueOutputBuffer(info, if (eos) 5000 else 1000)
            if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) decodedFormat = codec.outputFormat
            if (o < 0) continue
            last = SystemClock.elapsedRealtime()
            try {
                if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                    val output = codec.getOutputBuffer(o)!!
                    output.position(info.offset)
                    output.limit(info.offset + info.size)
                    convert(output, decodedFormat ?: codec.outputFormat, sink)
                    job.processedMs = vault.ms
                }
            } finally {
                codec.releaseOutputBuffer(o, false)
            }
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
        }
    }

    private fun convert(input: ByteBuffer, format: MediaFormat, sink: MonoSink) {
        val rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        val channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        if (rate !in 4000..384000 || channels !in 1..32) throw AudioProblem("录音采样率或声道数不受支持")
        val encoding = if (format.containsKey(MediaFormat.KEY_PCM_ENCODING))
            format.getInteger(MediaFormat.KEY_PCM_ENCODING) else AudioFormat.ENCODING_PCM_16BIT
        val size = when (encoding) {
            AudioFormat.ENCODING_PCM_16BIT -> 2
            AudioFormat.ENCODING_PCM_8BIT -> 1
            AudioFormat.ENCODING_PCM_24BIT_PACKED -> 3
            AudioFormat.ENCODING_PCM_32BIT, AudioFormat.ENCODING_PCM_FLOAT -> 4
            else -> throw AudioProblem("不支持这种音频编码")
        }
        input.order(ByteOrder.LITTLE_ENDIAN)
        val bytesPerFrame = channels * size
        while (input.remaining() >= bytesPerFrame) {
            var sum = 0
            repeat(channels) {
                sum += when (encoding) {
                    AudioFormat.ENCODING_PCM_FLOAT -> (32767 * input.float.coerceIn(-1f, 1f)).toInt()
                    AudioFormat.ENCODING_PCM_8BIT -> ((input.get().toInt() and 255) - 128) shl 8
                    AudioFormat.ENCODING_PCM_24BIT_PACKED -> { input.get(); input.short.toInt() }
                    AudioFormat.ENCODING_PCM_32BIT -> input.int shr 16
                    else -> input.short.toInt()
                }
            }
            sink.sample(sum / channels, rate)
        }
    }
}
