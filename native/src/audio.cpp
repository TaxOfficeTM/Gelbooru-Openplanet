#define MINIAUDIO_IMPLEMENTATION
#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MA_NO_GENERATION
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_ENGINE
#include "audio.h"

#include <algorithm>
#include <cstring>

static const int CHANNELS = 2;
static const int RING_SECONDS = 4;

AudioOut::~AudioOut() { shutdown(); }

bool AudioOut::init(std::string& err)
{
    ma_device_config cfg = ma_device_config_init(ma_device_type_playback);
    cfg.playback.format = ma_format_f32;
    cfg.playback.channels = CHANNELS;
    cfg.sampleRate = 0; // device default
    cfg.dataCallback = &AudioOut::callback;
    cfg.pUserData = this;
    if (ma_device_init(nullptr, &cfg, &m_dev) != MA_SUCCESS) {
        err = "couldn't open the audio device";
        return false;
    }
    m_rate = int(m_dev.sampleRate);
    m_cap = size_t(m_rate) * RING_SECONDS;
    m_ring.assign(m_cap * CHANNELS, 0.0f);
    m_inited = true;
    if (ma_device_start(&m_dev) != MA_SUCCESS) {
        err = "couldn't start the audio device";
        shutdown();
        return false;
    }
    return true;
}

void AudioOut::shutdown()
{
    if (!m_inited) return;
    ma_device_uninit(&m_dev); // stops the device and waits for the callback to return
    m_inited = false;
}

size_t AudioOut::push(const float* data, size_t frames)
{
    std::lock_guard<std::mutex> g(m_lock);
    size_t n = std::min(frames, m_cap - m_count);
    for (size_t done = 0; done < n;) {
        size_t chunk = std::min(n - done, m_cap - m_write);
        std::memcpy(&m_ring[m_write * CHANNELS], data + done * CHANNELS, chunk * CHANNELS * sizeof(float));
        m_write = (m_write + chunk) % m_cap;
        done += chunk;
    }
    m_count += n;
    return n;
}

size_t AudioOut::freeFrames()
{
    std::lock_guard<std::mutex> g(m_lock);
    return m_cap - m_count;
}

size_t AudioOut::bufferedFrames()
{
    std::lock_guard<std::mutex> g(m_lock);
    return m_count;
}

void AudioOut::clear(double basePos)
{
    std::lock_guard<std::mutex> g(m_lock);
    m_read = m_write = m_count = 0;
    m_consumed = 0;
    m_basePos = basePos;
    m_pos = basePos;
}

void AudioOut::callback(ma_device* dev, void* out, const void*, ma_uint32 frames)
{
    static_cast<AudioOut*>(dev->pUserData)->fill(static_cast<float*>(out), frames);
}

void AudioOut::fill(float* out, ma_uint32 frames)
{
    size_t n = 0;
    if (!m_paused) {
        std::lock_guard<std::mutex> g(m_lock);
        n = std::min<size_t>(frames, m_count);
        for (size_t done = 0; done < n;) {
            size_t chunk = std::min(n - done, m_cap - m_read);
            std::memcpy(out + done * CHANNELS, &m_ring[m_read * CHANNELS], chunk * CHANNELS * sizeof(float));
            m_read = (m_read + chunk) % m_cap;
            done += chunk;
        }
        float gain = m_gain;
        if (gain != 1.0f) for (size_t i = 0; i < n * CHANNELS; i++) out[i] *= gain;
        m_count -= n;
        m_consumed += n;
        m_pos = m_basePos + double(m_consumed) / m_rate;
    }
    // Paused or buffering: silence, and the clock doesn't move
    if (n < frames) std::memset(out + n * CHANNELS, 0, (frames - n) * CHANNELS * sizeof(float));
}
