// C exports for the Openplanet plugin (Import::GetLibrary("gbvideo.dll")).
// A player handle is a Player* passed to the script as a uint64 (CallPointer).
// Every function is safe to call with a null or closed handle.

#include <cstdint>
#include <mutex>
#include <set>
#include <string>

extern "C" {
#include <libavutil/log.h>
}

#include "player.h"

#define EXPORT extern "C" __declspec(dllexport)

namespace {

std::mutex g_lock;
std::set<Player*> g_players;
std::string g_openError;
thread_local std::string t_errorCopy; // keeps CallString results alive after returning

Player* get(void* h)
{
    std::lock_guard<std::mutex> g(g_lock);
    auto* p = static_cast<Player*>(h);
    return g_players.count(p) ? p : nullptr;
}

} // namespace

EXPORT const char* gbv_version() { return "gbvideo 2"; }

// Starts opening a local file (UTF-8 path). Returns a handle right away; the file is opened
// on the player's thread, so poll gbv_state until it isn't 0 (loading).
EXPORT void* gbv_open(const char* path, int maxWidth, int maxHeight)
{
    try {
        static std::once_flag once;
        std::call_once(once, [] { av_log_set_level(AV_LOG_QUIET); });
        auto* p = new Player(path ? path : "", maxWidth, maxHeight);
        std::lock_guard<std::mutex> g(g_lock);
        g_players.insert(p);
        return p;
    } catch (const std::exception& e) {
        g_openError = e.what();
        return nullptr;
    }
}

EXPORT void gbv_close(void* h)
{
    Player* p = nullptr;
    {
        std::lock_guard<std::mutex> g(g_lock);
        auto it = g_players.find(static_cast<Player*>(h));
        if (it == g_players.end()) return;
        p = *it;
        g_players.erase(it);
    }
    delete p; // joins the decoder thread
}

// Closes every player: call it from the plugin's OnDestroyed so no thread outlives the script.
EXPORT void gbv_shutdown_all()
{
    std::set<Player*> all;
    {
        std::lock_guard<std::mutex> g(g_lock);
        all.swap(g_players);
    }
    for (auto* p : all) delete p;
}

EXPORT int gbv_count()
{
    std::lock_guard<std::mutex> g(g_lock);
    return int(g_players.size());
}

EXPORT const char* gbv_error(void* h)
{
    auto* p = get(h);
    t_errorCopy = p ? p->error() : (g_openError.empty() ? "invalid handle" : g_openError);
    return t_errorCopy.c_str();
}

// -1 error, 0 loading, 1 ready, 2 ended
EXPORT int gbv_state(void* h) { auto* p = get(h); return p ? p->state() : ST_ERROR; }
EXPORT double gbv_duration(void* h) { auto* p = get(h); return p ? p->duration() : 0.0; }
EXPORT double gbv_position(void* h) { auto* p = get(h); return p ? p->position() : 0.0; }
EXPORT int gbv_width(void* h) { auto* p = get(h); return p ? p->width() : 0; }
EXPORT int gbv_height(void* h) { auto* p = get(h); return p ? p->height() : 0; }
EXPORT int gbv_has_audio(void* h) { auto* p = get(h); return p && p->hasAudio() ? 1 : 0; }
EXPORT int gbv_is_paused(void* h) { auto* p = get(h); return !p || p->paused() ? 1 : 0; }

EXPORT void gbv_play(void* h) { if (auto* p = get(h)) p->play(); }
EXPORT void gbv_pause(void* h) { if (auto* p = get(h)) p->pause(); }
EXPORT void gbv_seek(void* h, double seconds) { if (auto* p = get(h)) p->seek(seconds); }
EXPORT void gbv_set_volume(void* h, float volume) { if (auto* p = get(h)) p->setVolume(volume); }
EXPORT void gbv_set_loop(void* h, int loop) { if (auto* p = get(h)) p->setLoop(loop != 0); }

// Call once per rendered frame. Returns 1 when a new frame is ready to copy.
EXPORT int gbv_update(void* h)
{
    auto* p = get(h);
    if (!p) return 0;
    try { return p->update(); } catch (...) { return 0; }
}

// Decodes the coming frames to fit in this box, e.g. the size the video is drawn at.
// Capped at the size given to gbv_open.
EXPORT void gbv_set_output_size(void* h, int maxWidth, int maxHeight)
{
    if (auto* p = get(h)) p->setOutputSize(maxWidth, maxHeight);
}

// Bytes the current frame needs as a TGA (0 when there's no frame yet)
EXPORT int gbv_frame_size(void* h) { auto* p = get(h); return p ? p->frameSize() : 0; }

// Writes the current frame as a 32-bit top-down TGA. Returns the bytes written,
// minus the size needed when the buffer is too small, or 0 when there's no frame.
EXPORT int gbv_copy_frame(void* h, uint8_t* buf, int size)
{
    auto* p = get(h);
    return p ? p->copyFrame(buf, size) : 0;
}
