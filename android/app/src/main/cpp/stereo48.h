#pragma once

#include <stddef.h>
#include <stdint.h>
#include <string.h>

// Identical to ImportPcm's integer path. Stereo is first averaged with signed
// division toward zero. Each three adjacent frames then yield one mono sample.
// Never reset phase at the 1,024-sample AAC packet boundary.
class Stereo48 {
    static constexpr size_t group = 12;
    uint8_t tail[group] = {};
    size_t held = 0;

    static inline int16_t mono(const uint8_t* in) {
        // All Android NDK target ABIs are little endian. memcpy permits
        // unaligned decoder output and compiles to direct loads.
        int16_t s[6];
        memcpy(s, in, group);
        const int a = (s[0] + s[1]) / 2;
        const int b = (s[2] + s[3]) / 2;
        const int c = (s[4] + s[5]) / 2;
        return static_cast<int16_t>((a + b + c) / 3);
    }

public:
    // Caller reserves floor((n+11)/12) output samples. Like the fallback,
    // discard any final fractional sample, never pad or duplicate a frame.
    size_t consume(const uint8_t* data, size_t n, int16_t* result) {
        size_t made = 0;
        if (held != 0) {
            const size_t take = n < group - held ? n : group - held;
            memcpy(tail + held, data, take);
            n -= take;
            data += take;
            held += take;
            if (held < group) return 0;
            result[made++] = mono(tail);
            held = 0;
        }
        while (n >= group) {
            result[made++] = mono(data);
            n -= group;
            data += group;
        }
        if (n != 0) {
            memcpy(tail, data, n);
            held = n;
        }
        return made;
    }
};
