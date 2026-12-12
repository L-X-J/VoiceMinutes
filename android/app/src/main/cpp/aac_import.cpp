#include <jni.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaExtractor.h>
#include <media/NdkMediaFormat.h>
#include <time.h>
#include <unistd.h>

#include "stereo48.h"

namespace {

constexpr char aac[] = "audio/mp4a-latm";
constexpr size_t batchSamples = 16000; // one second of final audio
constexpr int64_t stalledMs = 20000;

int64_t nowMs() {
    timespec time{};
    clock_gettime(CLOCK_MONOTONIC, &time);
    return time.tv_sec * int64_t{1000} + time.tv_nsec / 1000000;
}

struct Session {
    AMediaExtractor* ex = nullptr;
    AMediaCodec* codec = nullptr;
    bool started = false;

    ~Session() {
        if (codec != nullptr) {
            if (started) AMediaCodec_stop(codec);
            AMediaCodec_delete(codec);
        }
        if (ex != nullptr) AMediaExtractor_delete(ex);
    }
};

struct Format {
    AMediaFormat* data;
    ~Format() { if (data) AMediaFormat_delete(data); }
};

bool stereo48(AMediaFormat* format) {
    int32_t rate = 0, channels = 0;
    return format &&
           AMediaFormat_getInt32(format, AMEDIAFORMAT_KEY_SAMPLE_RATE, &rate) &&
           rate == 48000 &&
           AMediaFormat_getInt32(format, AMEDIAFORMAT_KEY_CHANNEL_COUNT, &channels) &&
           channels == 2;
}

bool acceptedOutput(AMediaCodec* codec) {
    const Format format{AMediaCodec_getOutputFormat(codec)};
    int32_t encoding = 2;
    return stereo48(format.data) &&
           (!AMediaFormat_getInt32(format.data, "pcm-encoding", &encoding) || encoding == 2);
}

// Only accept a seekable ISO BMFF file and its first audio track. Leave all
// other containers, profiles, sample rates and channel layouts to Kotlin.
bool configure(Session& s, int fd, int64_t offset, int64_t length, int64_t& durationMs) {
    uint8_t box[8];
    if (fd < 0 || offset < 0 || length < 8 || length > INT64_MAX - offset ||
        pread64(fd, box, sizeof(box), offset) != sizeof(box) ||
        memcmp(box + 4, "ftyp", 4) != 0) return false;
    s.ex = AMediaExtractor_new();
    if (!s.ex || AMediaExtractor_setDataSourceFd(s.ex, fd, offset, length) != AMEDIA_OK) return false;
    const auto count = AMediaExtractor_getTrackCount(s.ex);
    for (size_t i = 0; i < count; ++i) {
        const Format track{AMediaExtractor_getTrackFormat(s.ex, i)};
        const char* mime = nullptr;
        if (!track.data || !AMediaFormat_getString(track.data, AMEDIAFORMAT_KEY_MIME, &mime) ||
            !mime || strncmp(mime, "audio/", 6) != 0) continue;
        if (strcmp(mime, aac) != 0 || !stereo48(track.data)) return false;
        void* csd = nullptr;
        size_t csdSize = 0;
        if (!AMediaFormat_getBuffer(track.data, "csd-0", &csd, &csdSize) ||
            !csd || csdSize < 2) return false;
        // AudioSpecificConfig: AAC LC, 48 kHz, two channels.
        const auto* config = static_cast<const uint8_t*>(csd);
        if (config[0] != 0x11 || (config[1] & 0xf8) != 0x90) return false;
        int64_t durationUs = 0;
        if (AMediaFormat_getInt64(track.data, AMEDIAFORMAT_KEY_DURATION, &durationUs) && durationUs > 0)
            durationMs = durationUs / 1000;
        if (AMediaExtractor_selectTrack(s.ex, i) != AMEDIA_OK) return false;
        s.codec = AMediaCodec_createDecoderByType(aac);
        if (!s.codec || AMediaCodec_configure(s.codec, track.data, nullptr, nullptr, 0) != AMEDIA_OK)
            return false;
        s.started = AMediaCodec_start(s.codec) == AMEDIA_OK;
        return s.started;
    }
    return false;
}

class Output {
    JNIEnv* env;
    jobject receiver;
    jmethodID deliver;
    jbyteArray buffer;
    int64_t durationMs;
    int64_t lastCall = 0;
    Stereo48 converter;
    int16_t pcm[batchSamples];
    size_t used = 0;

public:
    Output(JNIEnv* env, jobject receiver, jmethodID deliver, jbyteArray buffer, int64_t durationMs)
        : env(env), receiver(receiver), deliver(deliver), buffer(buffer), durationMs(durationMs) {}

    bool flush() {
        const auto bytes = static_cast<jsize>(used * sizeof(int16_t));
        if (bytes > 0) {
            env->SetByteArrayRegion(buffer, 0, bytes, reinterpret_cast<jbyte*>(pcm));
            if (env->ExceptionCheck()) return false;
        }
        // A pending Kotlin exception (e.g. cancellation, disk full) must
        // propagate to Kotlin unchanged. Never retry a failed vault write.
        env->CallVoidMethod(receiver, deliver, buffer, bytes, static_cast<jlong>(durationMs));
        if (env->ExceptionCheck()) return false;
        lastCall = nowMs();
        used = 0;
        return true;
    }

    bool poll(int64_t now) {
        return now - lastCall < 200 || flush();
    }

    bool consume(const uint8_t* data, size_t size) {
        while (size != 0) {
            const size_t maxInput = (batchSamples - used) * 12;
            const size_t n = size < maxInput ? size : maxInput;
            used += converter.consume(data, n, pcm + used);
            data += n;
            size -= n;
            if (used == batchSamples && !flush()) return false;
        }
        return true;
    }
};

bool pump(Session& s, Output& out) {
    bool exhausted = false, sentEos = false, checkedFormat = false, hasAudio = false;
    int64_t lastOutput = nowMs();
    while (true) {
        const int64_t now = nowMs();
        if (now - lastOutput > stalledMs || !out.poll(now)) return false;
        int fed = 0;
        for (; !sentEos && fed < 8; ++fed) {
            const auto index = AMediaCodec_dequeueInputBuffer(s.codec, 0);
            if (index == AMEDIACODEC_INFO_TRY_AGAIN_LATER) break;
            if (index < 0) return false;
            if (exhausted) {
                if (AMediaCodec_queueInputBuffer(s.codec, index, 0, 0, 0,
                        AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != AMEDIA_OK) return false;
                sentEos = true;
                break;
            }
            size_t capacity = 0;
            auto* buffer = AMediaCodec_getInputBuffer(s.codec, index, &capacity);
            if (!buffer || !capacity) return false;
            const auto n = AMediaExtractor_readSampleData(s.ex, buffer, capacity);
            const auto pts = AMediaExtractor_getSampleTime(s.ex);
            // AAC priming may begin before presentation time zero.
            if (n <= 0 || static_cast<size_t>(n) > capacity || pts == -1 ||
                AMediaCodec_queueInputBuffer(s.codec, index, 0, n, pts, 0) != AMEDIA_OK) return false;
            exhausted = !AMediaExtractor_advance(s.ex);
        }

        int64_t waitUs = sentEos ? 5000 : (fed == 0 ? 1000 : 0);
        for (int attempt = 0; attempt < 16; ++attempt) {
            AMediaCodecBufferInfo info{};
            const auto index = AMediaCodec_dequeueOutputBuffer(s.codec, &info, waitUs);
            waitUs = 0;
            if (index == AMEDIACODEC_INFO_TRY_AGAIN_LATER) break;
            if (index == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
                if (!acceptedOutput(s.codec)) return false;
                checkedFormat = true;
                continue;
            }
            if (index == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) continue;
            if (index < 0) return false;
            bool ok = info.size >= 0;
            if (info.size > 0 && !(info.flags & AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG)) {
                if (!checkedFormat) checkedFormat = acceptedOutput(s.codec);
                size_t capacity = 0;
                const auto* pcm = AMediaCodec_getOutputBuffer(s.codec, index, &capacity);
                // NdkMediaCodec returns MediaCodecBuffer::data(), which
                // already includes the offset; capacity covers the base.
                ok = checkedFormat && pcm && info.offset >= 0 &&
                    static_cast<size_t>(info.offset) <= capacity &&
                    static_cast<size_t>(info.size) <= capacity - info.offset &&
                    out.consume(pcm, info.size);
                hasAudio = true;
            }
            if (AMediaCodec_releaseOutputBuffer(s.codec, index, false) != AMEDIA_OK || !ok) return false;
            lastOutput = nowMs();
            if (info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM)
                return hasAudio && out.flush();
        }
    }
}

} // namespace

extern "C" JNIEXPORT jboolean JNICALL
Java_net_icxl_app_voiceminutes_NativeAacImport_decodeFd(
    JNIEnv* env, jobject receiver, jint fd, jlong offset, jlong length) {
    Session s;
    int64_t durationMs = 0;
    if (!configure(s, fd, offset, length, durationMs)) return JNI_FALSE;
    const jclass cls = env->GetObjectClass(receiver);
    if (!cls) return JNI_FALSE;
    const jmethodID deliver = env->GetMethodID(cls, "onPcm", "([BIJ)V");
    if (!deliver) return JNI_FALSE;
    const jbyteArray buffer = env->NewByteArray(batchSamples * 2);
    if (!buffer) return JNI_FALSE;
    Output out(env, receiver, deliver, buffer, durationMs);
    return pump(s, out) ? JNI_TRUE : JNI_FALSE;
}
