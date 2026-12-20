#include "player.h"

#include <algorithm>
#include <cmath>
#include <cstring>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/imgutils.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

namespace {

const size_t MAX_QUEUED_FRAMES = 6;                // decoded frames waiting to be shown
const size_t MAX_PENDING_BYTES = 64 * 1024 * 1024; // compressed packets read ahead
const double AUDIO_TARGET_SECONDS = 2.0;           // keep this much decoded audio buffered
const int TGA_HEADER = 18;

std::string avErr(int code)
{
    char buf[AV_ERROR_MAX_STRING_SIZE] = {};
    av_strerror(code, buf, sizeof(buf));
    return buf;
}

// Largest size with the source's aspect ratio that fits in boxW x boxH, never upscaled
void fitSize(int srcW, int srcH, int boxW, int boxH, int& outW, int& outH)
{
    double scale = std::min({1.0, double(boxW) / srcW, double(boxH) / srcH});
    outW = std::max(1, int(std::lround(srcW * scale)));
    outH = std::max(1, int(std::lround(srcH * scale)));
}

} // namespace

Player::Player(const std::string& path, int maxW, int maxH)
    : m_path(path), m_maxW(std::max(16, maxW)), m_maxH(std::max(16, maxH)), m_boxW(m_maxW), m_boxH(m_maxH)
{
    m_thread = std::thread(&Player::threadMain, this);
}

Player::~Player()
{
    m_quit = true;
    m_wake.notify_all();
    if (m_thread.joinable()) m_thread.join();
    m_audio.shutdown();
    closeInput();
}

std::string Player::error()
{
    std::lock_guard<std::mutex> g(m_errLock);
    return m_error;
}

void Player::setError(const std::string& e)
{
    {
        std::lock_guard<std::mutex> g(m_errLock);
        m_error = e;
    }
    m_state = ST_ERROR;
}

double Player::nowSeconds() const
{
    return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

// ---------------------------------------------------------------- decoder thread

void Player::threadMain()
{
    try {
        if (!openInput()) {
            if (m_state != ST_ERROR) setError("couldn't open the video");
            return;
        }
        m_state = ST_READY;
        decodeLoop();
    } catch (const std::exception& e) {
        setError(std::string("decoder crashed: ") + e.what());
    } catch (...) {
        setError("decoder crashed");
    }
}

bool Player::openInput()
{
    int r = avformat_open_input(&m_fmt, m_path.c_str(), nullptr, nullptr);
    if (r < 0) { setError("can't open file: " + avErr(r)); return false; }
    r = avformat_find_stream_info(m_fmt, nullptr);
    if (r < 0) { setError("can't read stream info: " + avErr(r)); return false; }

    const AVCodec* vdec = nullptr;
    const AVCodec* adec = nullptr;
    m_vIdx = av_find_best_stream(m_fmt, AVMEDIA_TYPE_VIDEO, -1, -1, &vdec, 0);
    m_aIdx = av_find_best_stream(m_fmt, AVMEDIA_TYPE_AUDIO, -1, m_vIdx, &adec, 0);
    if (m_vIdx < 0) { setError("no video stream"); return false; }

    // Video decoder. A few threads speed up big H.264/VP9 files without starving the game.
    m_vctx = avcodec_alloc_context3(vdec);
    avcodec_parameters_to_context(m_vctx, m_fmt->streams[m_vIdx]->codecpar);
    m_vctx->thread_count = 4;
    m_vctx->thread_type = FF_THREAD_FRAME | FF_THREAD_SLICE;
    r = avcodec_open2(m_vctx, vdec, nullptr);
    if (r < 0) { setError(std::string("can't open the ") + vdec->name + " decoder: " + avErr(r)); return false; }
    m_hasVideo = true;

    AVStream* vs = m_fmt->streams[m_vIdx];
    AVRational fr = av_guess_frame_rate(m_fmt, vs, nullptr);
    if (fr.num > 0 && fr.den > 0) m_frameDur = std::clamp(av_q2d(av_inv_q(fr)), 0.005, 1.0);

    // Output size: fit in maxW x maxH, never upscale
    int srcW = m_vctx->width, srcH = m_vctx->height;
    if (srcW <= 0 || srcH <= 0) { setError("video has no size"); return false; }
    m_srcW = srcW;
    m_srcH = srcH;
    fitSize(srcW, srcH, m_maxW, m_maxH, m_outW, m_outH);

    // Audio: optional, a failure here just means a silent video
    if (m_aIdx >= 0 && adec) {
        std::string err;
        m_actx = avcodec_alloc_context3(adec);
        avcodec_parameters_to_context(m_actx, m_fmt->streams[m_aIdx]->codecpar);
        if (avcodec_open2(m_actx, adec, nullptr) >= 0 && m_audio.init(err)) {
            if (m_actx->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC)
                av_channel_layout_default(&m_actx->ch_layout, m_actx->ch_layout.nb_channels);
            AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;
            if (swr_alloc_set_opts2(&m_swr, &stereo, AV_SAMPLE_FMT_FLT, m_audio.sampleRate(),
                                    &m_actx->ch_layout, m_actx->sample_fmt, m_actx->sample_rate, 0, nullptr) >= 0
                && swr_init(m_swr) >= 0) {
                m_hasAudio = true;
                m_audio.setPaused(m_paused);
                m_audio.setVolume(m_volume);
            }
        }
        if (!m_hasAudio) {
            m_audio.shutdown();
            avcodec_free_context(&m_actx);
        }
    }

    m_startOffset = m_fmt->start_time != AV_NOPTS_VALUE ? double(m_fmt->start_time) / AV_TIME_BASE : 0.0;
    if (m_fmt->duration > 0) m_duration = double(m_fmt->duration) / AV_TIME_BASE;
    else if (vs->duration > 0) m_duration = vs->duration * av_q2d(vs->time_base);

    m_frame = av_frame_alloc();
    m_held = av_frame_alloc();
    m_pkt = av_packet_alloc();
    return true;
}

void Player::closeInput()
{
    clearPending();
    av_packet_free(&m_pkt);
    av_frame_free(&m_frame);
    av_frame_free(&m_held);
    swr_free(&m_swr);
    sws_freeContext(m_sws);
    m_sws = nullptr;
    avcodec_free_context(&m_vctx);
    avcodec_free_context(&m_actx);
    avformat_close_input(&m_fmt);
}

void Player::clearPending()
{
    for (auto* p : m_vPending) av_packet_free(&p);
    for (auto* p : m_aPending) av_packet_free(&p);
    m_vPending.clear();
    m_aPending.clear();
    m_pendingBytes = 0;
}

size_t Player::queueSize()
{
    std::lock_guard<std::mutex> g(m_qLock);
    return m_queue.size();
}

void Player::decodeLoop()
{
    const size_t audioTarget = size_t(m_audio.sampleRate() * AUDIO_TARGET_SECONDS);
    const size_t audioRoom = size_t(m_audio.sampleRate()); // one second free before decoding a packet

    while (!m_quit) {
        {
            std::unique_lock<std::mutex> g(m_seekLock);
            if (m_seekPending) {
                double t = m_seekTarget;
                m_seekPending = false;
                g.unlock();
                doSeek(t);
            }
        }

        bool worked = false;
        bool videoRoom = queueSize() < MAX_QUEUED_FRAMES;
        bool audioHasRoom = m_hasAudio && m_audio.freeFrames() >= audioRoom;

        // Decode packets already read, as far as there is room for their output
        if (!m_vPending.empty() && videoRoom) {
            AVPacket* p = m_vPending.front();
            m_vPending.pop_front();
            m_pendingBytes -= p->size;
            decode(m_vctx, p, true);
            av_packet_free(&p);
            worked = true;
        }
        if (!m_aPending.empty() && audioHasRoom) {
            AVPacket* p = m_aPending.front();
            m_aPending.pop_front();
            m_pendingBytes -= p->size;
            decode(m_actx, p, false);
            av_packet_free(&p);
            worked = true;
        }

        // End of file: drain the decoders once their pending packets are done
        if (m_demuxEof) {
            if (m_vPending.empty() && !m_vDrainSent && videoRoom) {
                m_vDrainSent = true;
                decode(m_vctx, nullptr, true);
                flushHeld(); // the seek target was in the last frame
                m_videoFinished = true;
                worked = true;
            }
            if (m_hasAudio && m_aPending.empty() && !m_aDrainSent && audioHasRoom) {
                m_aDrainSent = true;
                decode(m_actx, nullptr, false);
                m_audioFinished = true;
                worked = true;
            }
        }

        // Read ahead while a stream needs data. Packets are only queued here (they're small),
        // so a starving audio stream never waits behind a full video queue.
        bool videoNeeds = m_vPending.empty() && videoRoom;
        bool audioNeeds = m_hasAudio && m_aPending.empty() && m_audio.bufferedFrames() < audioTarget;
        if (!m_demuxEof && (videoNeeds || audioNeeds) && m_pendingBytes < MAX_PENDING_BYTES) {
            int r = av_read_frame(m_fmt, m_pkt);
            if (r == AVERROR(EAGAIN)) {
                // try again next loop
            } else if (r < 0) {
                m_demuxEof = true; // EOF, or a read error we treat the same way
            } else if (m_pkt->stream_index == m_vIdx || (m_hasAudio && m_pkt->stream_index == m_aIdx)) {
                AVPacket* p = av_packet_alloc();
                av_packet_move_ref(p, m_pkt);
                m_pendingBytes += p->size;
                (p->stream_index == m_vIdx ? m_vPending : m_aPending).push_back(p);
            } else {
                av_packet_unref(m_pkt);
            }
            worked = true;
        }

        if (!worked) {
            std::unique_lock<std::mutex> g(m_wakeLock);
            m_wake.wait_for(g, std::chrono::milliseconds(5), [this] {
                if (m_quit) return true;
                std::lock_guard<std::mutex> s(m_seekLock);
                return m_seekPending;
            });
        }
    }
}

void Player::doSeek(double target)
{
    target = std::max(0.0, target);
    int64_t ts = int64_t((target + m_startOffset) * AV_TIME_BASE);
    int r = av_seek_frame(m_fmt, -1, ts, AVSEEK_FLAG_BACKWARD);
    if (r < 0) {
        // Some formats (GIF) can't seek by time: restart from the top and decode forward
        r = av_seek_frame(m_fmt, -1, 0, AVSEEK_FLAG_BACKWARD);
        if (r < 0) avio_seek(m_fmt->pb, 0, SEEK_SET);
    }
    avcodec_flush_buffers(m_vctx);
    if (m_actx) avcodec_flush_buffers(m_actx);
    if (m_swr) { swr_close(m_swr); swr_init(m_swr); }
    clearPending();
    av_frame_unref(m_held);

    {
        std::lock_guard<std::mutex> g(m_qLock);
        for (auto& f : m_queue) m_pool.push_back(std::move(f.px));
        m_queue.clear();
        m_needFrame = true;
    }
    if (m_hasAudio) m_audio.clear(target);

    m_skipVideoBefore = target;
    m_skipAudioBefore = target;
    m_lastVideoPts = target;
    m_nextAudioPts = target;
    m_demuxEof = false;
    m_vDrainSent = m_aDrainSent = false;
    m_videoFinished = false;
    m_audioFinished = false;
}

void Player::decode(AVCodecContext* ctx, AVPacket* pkt, bool video)
{
    if (avcodec_send_packet(ctx, pkt) < 0 && pkt) return; // a broken packet: skip it
    while (!m_quit) {
        int r = avcodec_receive_frame(ctx, m_frame);
        if (r < 0) break; // EAGAIN (wants more input), EOF, or an error
        if (video) pushVideo(m_frame); else pushAudio(m_frame);
        av_frame_unref(m_frame);
    }
}

void Player::pushVideo(AVFrame* f)
{
    AVStream* st = m_fmt->streams[m_vIdx];
    double pts = f->best_effort_timestamp != AV_NOPTS_VALUE
        ? f->best_effort_timestamp * av_q2d(st->time_base) - m_startOffset
        : m_lastVideoPts + m_frameDur;
    m_lastVideoPts = pts;

    // After a seek, frames up to the target are held back (only the latest is kept);
    // the first frame past the target releases the held one, so the screen shows the frame covering it.
    if (m_skipVideoBefore > -1e8) {
        if (pts <= m_skipVideoBefore + 0.001) {
            av_frame_unref(m_held);
            av_frame_ref(m_held, f);
            m_heldPts = pts;
            return;
        }
        m_skipVideoBefore = -1e9;
        flushHeld();
    }
    queueVideo(f, pts);
}

void Player::flushHeld()
{
    m_skipVideoBefore = -1e9;
    if (!m_held->buf[0]) return;
    queueVideo(m_held, m_heldPts);
    av_frame_unref(m_held);
}

void Player::queueVideo(AVFrame* f, double pts)
{
    int outW, outH;
    fitSize(m_srcW, m_srcH, m_boxW, m_boxH, outW, outH);
    m_sws = sws_getCachedContext(m_sws, f->width, f->height, AVPixelFormat(f->format),
                                 outW, outH, AV_PIX_FMT_BGRA, SWS_BILINEAR, nullptr, nullptr, nullptr);
    if (!m_sws) return;

    std::vector<uint8_t> px;
    {
        std::lock_guard<std::mutex> g(m_qLock);
        if (!m_pool.empty()) { px = std::move(m_pool.back()); m_pool.pop_back(); }
    }
    px.resize(size_t(outW) * outH * 4);
    uint8_t* dst[4] = {px.data(), nullptr, nullptr, nullptr};
    int dstStride[4] = {outW * 4, 0, 0, 0};
    sws_scale(m_sws, f->data, f->linesize, 0, f->height, dst, dstStride);

    std::lock_guard<std::mutex> g(m_qLock);
    m_queue.push_back({pts, outW, outH, std::move(px)});
}

void Player::pushAudio(AVFrame* f)
{
    AVStream* st = m_fmt->streams[m_aIdx];
    double pts = f->best_effort_timestamp != AV_NOPTS_VALUE
        ? f->best_effort_timestamp * av_q2d(st->time_base) - m_startOffset
        : m_nextAudioPts;
    m_nextAudioPts = pts + double(f->nb_samples) / std::max(1, f->sample_rate);

    int maxOut = swr_get_out_samples(m_swr, f->nb_samples);
    if (maxOut <= 0) return;
    m_audioTmp.resize(size_t(maxOut) * 2);
    uint8_t* out = reinterpret_cast<uint8_t*>(m_audioTmp.data());
    int n = swr_convert(m_swr, &out, maxOut, const_cast<const uint8_t**>(f->extended_data), f->nb_samples);
    if (n <= 0) return;

    int skip = 0;
    if (pts < m_skipAudioBefore) {
        skip = int((m_skipAudioBefore - pts) * m_audio.sampleRate());
        if (skip >= n) return;
    }
    m_skipAudioBefore = -1e9;
    m_audio.push(m_audioTmp.data() + size_t(skip) * 2, size_t(n - skip));
}

// ---------------------------------------------------------------- render thread

bool Player::audioDone()
{
    return m_audioFinished && m_audio.bufferedFrames() == 0;
}

double Player::clock()
{
    if (m_hasAudio && !audioDone()) {
        m_usingWall = false;
        return m_audio.position();
    }
    if (!m_usingWall) { // the audio ran out before the video: carry on from where it stopped
        m_usingWall = true;
        m_wallBase = m_audio.position();
        m_wallStart = nowSeconds();
    }
    return m_wallBase + (m_paused ? 0.0 : nowSeconds() - m_wallStart);
}

double Player::position()
{
    {
        std::lock_guard<std::mutex> g(m_seekLock);
        if (m_seekPending) return m_seekTarget;
    }
    if (m_state != ST_READY && m_state != ST_ENDED) return 0;
    if (m_ended) return m_duration;
    double p = clock();
    return m_duration > 0 ? std::clamp(p, 0.0, m_duration) : std::max(0.0, p);
}

void Player::play()
{
    if (!m_paused) return;
    if (m_ended) seek(0);
    m_wallStart = nowSeconds();
    m_paused = false;
    m_audio.setPaused(false);
}

void Player::pause()
{
    if (m_paused) return;
    m_wallBase = clock();
    m_paused = true;
    m_audio.setPaused(true);
}

void Player::seek(double seconds)
{
    if (m_duration > 0) seconds = std::min(seconds, m_duration);
    seconds = std::max(0.0, seconds);
    {
        std::lock_guard<std::mutex> g(m_seekLock);
        m_seekTarget = seconds;
        m_seekPending = true;
    }
    m_ended = false;
    m_usingWall = !m_hasAudio;
    m_wallBase = seconds;
    m_wallStart = nowSeconds();
    m_wake.notify_all();
}

void Player::setVolume(float v)
{
    m_volume = v;
    m_audio.setVolume(v);
}

int Player::update()
{
    if (m_state != ST_READY && m_state != ST_ENDED) return 0;
    {
        std::lock_guard<std::mutex> g(m_seekLock);
        if (m_seekPending) return 0; // the queue is about to be thrown away
    }

    double c = clock();
    bool took = false;
    bool queueEmpty;
    {
        std::lock_guard<std::mutex> g(m_qLock);
        auto take = [&] {
            if (!m_current.px.empty()) m_pool.push_back(std::move(m_current.px));
            m_current = std::move(m_queue.front());
            m_queue.pop_front();
            took = true;
        };
        if (m_needFrame && !m_queue.empty()) {
            m_needFrame = false;
            take();
        }
        // Show the latest frame that's due, dropping any we were too late for
        while (!m_queue.empty() && m_queue.front().pts <= c) take();
        queueEmpty = m_queue.empty();
    }

    // The last frame still gets its time on screen before the video counts as over
    bool videoOver = m_videoFinished && queueEmpty && c >= m_current.pts + m_frameDur;
    bool audioOver = !m_hasAudio || audioDone();
    if (videoOver && audioOver && !m_ended) {
        if (m_loop) {
            seek(0);
        } else {
            m_ended = true;
            m_wallBase = m_duration;
            m_paused = true;
            m_audio.setPaused(true);
            m_state = ST_ENDED;
        }
    } else if (m_state == ST_ENDED && !m_ended) {
        m_state = ST_READY;
    }
    return took ? 1 : 0;
}

void Player::setOutputSize(int maxW, int maxH)
{
    maxW = std::clamp(maxW, 16, m_maxW);
    maxH = std::clamp(maxH, 16, m_maxH);
    if (maxW == m_boxW && maxH == m_boxH) return;
    m_boxW = maxW;
    m_boxH = maxH;
    // A paused video wouldn't decode another frame: fetch the shown one again at the new size
    if (m_paused && m_state == ST_READY && !m_current.px.empty()) {
        int w, h;
        fitSize(m_srcW, m_srcH, maxW, maxH, w, h);
        if (w != m_current.w || h != m_current.h) seek(position());
    }
}

int Player::frameSize() const
{
    if (m_current.px.empty()) return 0;
    return TGA_HEADER + int(m_current.px.size());
}

int Player::copyFrame(uint8_t* buf, int size) const
{
    int need = frameSize();
    if (need == 0) return 0;
    if (!buf || size < need) return -need;
    // UI::LoadTexture decodes an uncompressed TGA 3-4x faster than the same frame as a BMP
    std::memset(buf, 0, TGA_HEADER);
    buf[2] = 2;                                   // uncompressed true-colour
    buf[12] = uint8_t(m_current.w); buf[13] = uint8_t(m_current.w >> 8);
    buf[14] = uint8_t(m_current.h); buf[15] = uint8_t(m_current.h >> 8);
    buf[16] = 32;                                 // BGRA, same order as the decoded pixels
    buf[17] = 0x28;                               // 8 alpha bits, rows from the top
    std::memcpy(buf + TGA_HEADER, m_current.px.data(), m_current.px.size());
    return need;
}
