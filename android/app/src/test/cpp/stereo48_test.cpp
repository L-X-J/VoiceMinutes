// Host test, no Android SDK needed:
// c++ -std=c++17 -O2 -fsanitize=undefined,address stereo48_test.cpp -o /tmp/stereo48_test
#include "../../main/cpp/stereo48.h"

#include <algorithm>
#include <cassert>
#include <random>
#include <vector>

// Compare with ImportPcm's signed two-stage truncation. A trailing partial
// sample is never emitted, even if split across several input buffers.
static int16_t readLE(const uint8_t* p) {
    const int lo = p[0];
    const int hi = p[1] < 128 ? p[1] : p[1] - 256;
    return static_cast<int16_t>(lo + hi * 256);
}

static void verify(const std::vector<uint8_t>& input, const std::vector<size_t>& chunks) {
    Stereo48 converter;
    size_t total = 0, offset = 0, index = 0;
    std::vector<int16_t> result(16001);
    while (offset < input.size()) {
        const size_t length = std::min(chunks[index++ % chunks.size()], input.size() - offset);
        const size_t bound = (length + 11) / 12;
        assert(bound < result.size());
        result[bound] = 0x4567;
        const size_t n = converter.consume(input.data() + offset, length, result.data());
        assert(n <= bound);
        assert(result[bound] == 0x4567);
        offset += length;
        assert(total + n == offset / 12);
        for (size_t i = 0; i < n; ++i) {
            const auto* p = input.data() + (total + i) * 12;
            int sum = 0;
            for (int j = 0; j < 3; ++j) {
                sum += (readLE(p) + readLE(p + 2)) / 2;
                p += 4;
            }
            assert(result[i] == sum / 3);
        }
        total += n;
    }
    assert(total == input.size() / 12);
}

int main() {
    std::vector<uint8_t> pcm(48000 * 4 * 63 + 11);
    std::mt19937 engine(42);
    for (auto& byte : pcm) byte = static_cast<uint8_t>(engine());
    for (size_t i = 0; i < 24; i += 2) {
        pcm[i] = i < 12 ? 0 : 255;
        pcm[i + 1] = i < 12 ? 0x80 : 0x7f;
    }
    verify(pcm, {4096}); // 1,024 stereo frames per AAC packet
    verify(pcm, {1, 5, 11, 12, 13, 99, 4096, 7503, 192000});
    for (size_t n = 1; n <= 145; ++n) {
        pcm.resize(342 + n);
        verify(pcm, {n});
    }
}
