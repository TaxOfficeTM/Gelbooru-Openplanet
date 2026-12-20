#pragma once
// One open video. A single background thread demuxes and decodes; the render thread
// (the plugin's Render) calls update() every frame to pick the frame that matches the clock.
//
// Thread ownership:
//   decoder thread : FFmpeg contexts, pending packet queues, pushing frames/samples
//   render thread  : the public methods, the displayed frame, the wall clock
//   shared         : the frame queue (m_qLock), atomics, the seek request (m_seekLock)

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "audio.h"

struct AVFormatContext;
struct AVCodecContext;
struct AVFrame;
struct AVPacket;
struct SwsContext;
struct SwrContext;

enum PlayerState { ST_ERROR = -1, ST_LOADING = 0, ST_READY = 1, ST_ENDED = 2 };

class Player {
public:
    Player(const std::string& path, int maxW, int maxH);
    ~Player();

    int state() const { return m_state; }
    std::string error();
    double duration() const { return m_duration; }
    double position();
    int width() const { return m_current.w ? m_current.w : m_outW; }
    int height() const { return m_current.h ? m_current.h : m_outH; }
    bool hasAudio() const { return m_hasAudio; }

    void play();
    void pause();
    bool paused() const { return m_paused; }
    void seek(double seconds);
    void setVolume(float v);
    void setLoop(bool loop) { m_loop = loop; }

    // Fits the decoded frames in this box (never past the size given to the constructor).
    // Frames already queued keep their size; a paused video re-decodes its frame at the new size.
    void setOutputSize(int maxW, int maxH);

    int update();                          // 1 when a new frame became current
    int frameSize() const;                 // bytes copyFrame writes, 0 when there's no frame
    int copyFrame(uint8_t* buf, int size) const; // the current frame as a 32-bit top-down TGA

private:
    struct VFrame { double pts; int w, h; std::vector<uint8_t> px; };

    void threadMain();
    bool openInput();
    void closeInput();
    void decodeLoop();
    void doSeek(double target);
    void decode(AVCodecContext* ctx, AVPacket* pkt, bool video);
    void pushVideo(AVFrame* f);
    void queueVideo(AVFrame* f, double pts);
    void flushHeld();
    void pushAudio(AVFrame* f);
    void clearPending();
    size_t queueSize();
    void setError(const std::string& e);

    double clock();
    bool audioDone();
    double nowSeconds() const;

    // Setup
    std::string m_path;
    int m_maxW, m_maxH;
    std::atomic<int> m_boxW, m_boxH;       // current fit box, set by setOutputSize
    std::thread m_thread;
    std::atomic<bool> m_quit{false};
    std::mutex m_wakeLock;
    std::condition_variable m_wake;

    // Info, written once by the decoder thread before m_state becomes READY
    std::atomic<int> m_state{ST_LOADING};
    std::mutex m_errLock;
    std::string m_error;
    double m_duration = 0;
    int m_outW = 0, m_outH = 0;            // size of the first frames (fit in m_maxW x m_maxH)
    int m_srcW = 0, m_srcH = 0;
    bool m_hasVideo = false, m_hasAudio = false;
    double m_frameDur = 0.04;
    double m_startOffset = 0;

    // FFmpeg (decoder thread only)
    AVFormatContext* m_fmt = nullptr;
    AVCodecContext* m_vctx = nullptr;
    AVCodecContext* m_actx = nullptr;
    int m_vIdx = -1, m_aIdx = -1;
    SwsContext* m_sws = nullptr;
    SwrContext* m_swr = nullptr;
    AVFrame* m_frame = nullptr;
    AVFrame* m_held = nullptr;             // after a seek: the last frame at or before the target
    double m_heldPts = 0;
    AVPacket* m_pkt = nullptr;
    std::deque<AVPacket*> m_vPending, m_aPending;
    size_t m_pendingBytes = 0;
    bool m_demuxEof = false, m_vDrainSent = false, m_aDrainSent = false;
    double m_skipVideoBefore = -1e9, m_skipAudioBefore = -1e9;
    double m_lastVideoPts = 0, m_nextAudioPts = 0;
    std::vector<float> m_audioTmp;
    std::atomic<bool> m_videoFinished{false}, m_audioFinished{false};

    // Frame queue (shared)
    std::mutex m_qLock;
    std::deque<VFrame> m_queue;
    std::vector<std::vector<uint8_t>> m_pool;
    bool m_needFrame = true;               // show the next frame whatever the clock says (after open/seek)

    // Seek request (render -> decoder)
    std::mutex m_seekLock;
    bool m_seekPending = false;
    double m_seekTarget = 0;

    // Render thread
    VFrame m_current{0, 0, 0, {}};
    std::atomic<bool> m_paused{true};
    std::atomic<bool> m_loop{false};
    bool m_ended = false;
    bool m_usingWall = true;
    double m_wallBase = 0, m_wallStart = 0;
    float m_volume = 1.0f;

    AudioOut m_audio;
};
