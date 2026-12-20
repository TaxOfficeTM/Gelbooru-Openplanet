#pragma once
// Audio output for one player: a miniaudio device fed from a ring buffer of
// interleaved stereo float samples. The number of samples the device has played
// is the player's master clock.

#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

#include "miniaudio.h"

class AudioOut {
public:
    ~AudioOut();

    bool init(std::string& err);   // opens the default device (stereo float, device's native rate)
    void shutdown();
    bool ok() const { return m_inited; }
    int sampleRate() const { return m_rate; }

    // Decoder thread side
    size_t push(const float* interleaved, size_t frames); // returns the frames that fit
    size_t freeFrames();
    size_t bufferedFrames();
    void clear(double basePos);    // drops everything buffered; the clock restarts at basePos

    // Control
    void setPaused(bool p) { m_paused = p; }
    void setVolume(float v) { m_gain = v < 0 ? 0.0f : (v > 1 ? 1.0f : v); }
    double position() const { return m_pos.load(); }

private:
    static void callback(ma_device* dev, void* out, const void* in, ma_uint32 frames);
    void fill(float* out, ma_uint32 frames);

    ma_device m_dev{};
    bool m_inited = false;
    int m_rate = 48000;

    std::mutex m_lock;             // guards the ring and the clock base
    std::vector<float> m_ring;     // capacity m_cap frames * 2 channels
    size_t m_cap = 0, m_read = 0, m_write = 0, m_count = 0;
    double m_basePos = 0;
    uint64_t m_consumed = 0;

    std::atomic<bool> m_paused{true};
    std::atomic<float> m_gain{1.0f};
    std::atomic<double> m_pos{0};
};
