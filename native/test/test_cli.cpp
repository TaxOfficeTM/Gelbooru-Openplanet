// Drives gbvideo.dll outside the game: opens a file, plays a few seconds (with sound),
// seeks, checks looping/ending and dumps frames as TGAs next to the input.
// Usage: gbv_test <video file> [seconds to play, default 3]

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <thread>
#include <vector>

extern "C" {
__declspec(dllimport) void* gbv_open(const char*, int, int);
__declspec(dllimport) void gbv_close(void*);
__declspec(dllimport) void gbv_shutdown_all();
__declspec(dllimport) int gbv_count();
__declspec(dllimport) const char* gbv_error(void*);
__declspec(dllimport) int gbv_state(void*);
__declspec(dllimport) double gbv_duration(void*);
__declspec(dllimport) double gbv_position(void*);
__declspec(dllimport) int gbv_width(void*);
__declspec(dllimport) int gbv_height(void*);
__declspec(dllimport) int gbv_has_audio(void*);
__declspec(dllimport) void gbv_play(void*);
__declspec(dllimport) void gbv_pause(void*);
__declspec(dllimport) void gbv_seek(void*, double);
__declspec(dllimport) void gbv_set_volume(void*, float);
__declspec(dllimport) void gbv_set_loop(void*, int);
__declspec(dllimport) int gbv_update(void*);
__declspec(dllimport) void gbv_set_output_size(void*, int, int);
__declspec(dllimport) int gbv_frame_size(void*);
__declspec(dllimport) int gbv_copy_frame(void*, uint8_t*, int);
}

using namespace std::chrono;
static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { std::printf("  FAIL: %s\n", msg); failures++; } else std::printf("  ok: %s\n", msg); } while (0)

// Runs the "render loop" for a while at ~60 fps. Returns the number of new frames.
static int pump(void* h, double seconds)
{
    int frames = 0;
    auto end = steady_clock::now() + duration<double>(seconds);
    while (steady_clock::now() < end) {
        frames += gbv_update(h);
        std::this_thread::sleep_for(milliseconds(16));
    }
    return frames;
}

static bool dump(void* h, const std::string& path)
{
    int size = gbv_frame_size(h);
    if (size <= 0) return false;
    std::vector<uint8_t> buf(size);
    if (gbv_copy_frame(h, buf.data(), size) != size) return false;
    FILE* f = std::fopen(path.c_str(), "wb");
    if (!f) return false;
    std::fwrite(buf.data(), 1, buf.size(), f);
    std::fclose(f);
    std::printf("  wrote %s\n", path.c_str());
    return true;
}

int main(int argc, char** argv)
{
    if (argc < 2) { std::printf("usage: gbv_test <video> [seconds]\n"); return 2; }
    std::string path = argv[1];
    double playFor = argc > 2 ? std::atof(argv[2]) : 3.0;

    void* h = gbv_open(path.c_str(), 1280, 720);
    CHECK(h != nullptr, "gbv_open returned a handle");
    if (!h) return 1;

    auto t0 = steady_clock::now();
    while (gbv_state(h) == 0 && steady_clock::now() - t0 < seconds(10)) std::this_thread::sleep_for(milliseconds(5));
    std::printf("  opened in %lld ms\n", (long long)duration_cast<milliseconds>(steady_clock::now() - t0).count());
    CHECK(gbv_state(h) == 1, "state is ready");
    if (gbv_state(h) != 1) { std::printf("  error: %s\n", gbv_error(h)); return 1; }

    double dur = gbv_duration(h);
    std::printf("  %dx%d, %.2fs, audio: %s\n", gbv_width(h), gbv_height(h), dur, gbv_has_audio(h) ? "yes" : "no");

    pump(h, 0.3);
    CHECK(dump(h, path + ".first.tga"), "first frame shows while paused");
    CHECK(gbv_position(h) < 0.05, "paused at the start");

    gbv_set_volume(h, 0.5f);
    gbv_play(h);
    double play = dur > 0 ? std::min(playFor, dur * 0.8) : playFor;
    int frames = pump(h, play);
    double pos = gbv_position(h);
    std::printf("  played %.2fs: position %.2f, %d new frames (%.1f fps)\n", play, pos, frames, frames / play);
    CHECK(pos > play * 0.7 && pos < play * 1.3 + 0.2, "position follows the clock");
    CHECK(frames > 0, "frames arrived while playing");

    gbv_pause(h);
    double pausedAt = gbv_position(h);
    pump(h, 0.5);
    CHECK(std::abs(gbv_position(h) - pausedAt) < 0.05, "position holds while paused");

    if (dur > 0) {
        double target = dur / 2;
        gbv_seek(h, target);
        pump(h, 0.5);
        std::printf("  seek to %.2f -> position %.2f\n", target, gbv_position(h));
        CHECK(std::abs(gbv_position(h) - target) < 0.1, "seek lands on the target");
        CHECK(dump(h, path + ".middle.tga"), "frame after the seek");

        // Shrinking the output while paused re-decodes the shown frame at the new size
        int fullW = gbv_width(h), fullH = gbv_height(h);
        gbv_set_output_size(h, fullW / 2, fullH / 2);
        pump(h, 0.5);
        std::printf("  output %dx%d -> %dx%d, position %.2f\n", fullW, fullH, gbv_width(h), gbv_height(h), gbv_position(h));
        CHECK(gbv_width(h) <= fullW / 2 + 1 && gbv_height(h) <= fullH / 2 + 1, "paused frame re-decoded smaller");
        CHECK(std::abs(gbv_position(h) - target) < 0.1, "resizing keeps the position");
        CHECK(dump(h, path + ".small.tga"), "small frame");
        gbv_set_output_size(h, 99999, 99999); // capped back at the gbv_open size
        pump(h, 0.5);
        CHECK(gbv_width(h) == fullW && gbv_height(h) == fullH, "size restored (capped at the open size)");

        // Ending without loop
        gbv_set_loop(h, 0);
        gbv_seek(h, std::max(0.0, dur - 0.5));
        gbv_play(h);
        pump(h, 1.5);
        CHECK(gbv_state(h) == 2, "ended without loop");

        // Looping
        gbv_set_loop(h, 1);
        gbv_seek(h, std::max(0.0, dur - 0.5));
        gbv_play(h);
        pump(h, 1.0);
        std::printf("  after looping: state %d, position %.2f\n", gbv_state(h), gbv_position(h));
        CHECK(gbv_state(h) == 1 && gbv_position(h) < std::min(0.9, dur), "looped back to the start");
    }

    gbv_close(h);
    CHECK(gbv_count() == 0, "closed");

    // Closing while playing, and shutdown_all with several open
    void* a = gbv_open(path.c_str(), 640, 360);
    void* b = gbv_open(path.c_str(), 640, 360);
    gbv_play(a); gbv_play(b);
    pump(a, 0.3);
    gbv_shutdown_all();
    CHECK(gbv_count() == 0, "shutdown_all closed everything");

    std::printf(failures ? "%d FAILED\n" : "all passed\n", failures);
    return failures ? 1 : 0;
}
