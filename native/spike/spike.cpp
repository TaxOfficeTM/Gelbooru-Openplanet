// Spike DLL: checks that Openplanet can load a native DLL, pass a MemoryBuffer to it,
// and turn an uncompressed BMP/TGA written by native code into a UI::Texture.
// No dependencies. Build with native/spike/build.ps1.

#include <cstdint>
#include <cstring>
#include <vector>

#define EXPORT extern "C" __declspec(dllexport)

namespace {

void put16(uint8_t*& p, uint16_t v) { std::memcpy(p, &v, 2); p += 2; }
void put32(uint8_t*& p, uint32_t v) { std::memcpy(p, &v, 4); p += 4; }

const int BMP_HEADER = 14 + 40;
const int TGA_HEADER = 18;

// Animated test pattern so you can see each frame is new: a gradient that shifts, plus a moving white bar.
void fillPixels(uint8_t* px, int w, int h, uint32_t frame)
{
    int bar = int(frame * 7 % uint32_t(w));
    for (int y = 0; y < h; y++) {
        uint8_t* row = px + size_t(y) * w * 4;
        for (int x = 0; x < w; x++) {
            uint8_t* o = row + x * 4; // B G R A
            if (x >= bar && x < bar + 16) { o[0] = o[1] = o[2] = 255; }
            else {
                o[0] = uint8_t((x * 255 / w + frame) & 0xFF);
                o[1] = uint8_t((y * 255 / h) & 0xFF);
                o[2] = uint8_t((frame * 3) & 0xFF);
            }
            o[3] = 255;
        }
    }
}

int writeBmp(uint8_t* buf, int bufSize, int w, int h, uint32_t frame)
{
    int need = BMP_HEADER + w * h * 4;
    if (buf == nullptr || bufSize < need) return -need;
    uint8_t* p = buf;
    // BITMAPFILEHEADER
    *p++ = 'B'; *p++ = 'M';
    put32(p, uint32_t(need)); put32(p, 0); put32(p, BMP_HEADER);
    // BITMAPINFOHEADER, negative height = rows stored top-down
    put32(p, 40); put32(p, uint32_t(w)); put32(p, uint32_t(-h));
    put16(p, 1); put16(p, 32); put32(p, 0 /*BI_RGB*/); put32(p, uint32_t(w * h * 4));
    put32(p, 2835); put32(p, 2835); put32(p, 0); put32(p, 0);
    fillPixels(p, w, h, frame);
    return need;
}

int writeTga(uint8_t* buf, int bufSize, int w, int h, uint32_t frame)
{
    int need = TGA_HEADER + w * h * 4;
    if (buf == nullptr || bufSize < need) return -need;
    uint8_t* p = buf;
    std::memset(p, 0, TGA_HEADER);
    p[2] = 2;                 // uncompressed true-colour
    p[12] = uint8_t(w); p[13] = uint8_t(w >> 8);
    p[14] = uint8_t(h); p[15] = uint8_t(h >> 8);
    p[16] = 32;               // bits per pixel
    p[17] = 0x28;             // 8 alpha bits, origin top-left
    fillPixels(p + TGA_HEADER, w, h, frame);
    return need;
}

std::vector<uint8_t> g_frame; // for the pointer test

} // namespace

EXPORT const char* spike_version() { return "gbvideo spike 1"; }

EXPORT int spike_add(int a, int b) { return a + b; }

// Writes a BMP into buf. Returns the bytes written, or minus the size needed when buf is too small.
EXPORT int spike_write_bmp(uint8_t* buf, int bufSize, int w, int h, uint32_t frame)
{
    return writeBmp(buf, bufSize, w, h, frame);
}

EXPORT int spike_write_tga(uint8_t* buf, int bufSize, int w, int h, uint32_t frame)
{
    return writeTga(buf, bufSize, w, h, frame);
}

// Fallback path if a MemoryBuffer can't be passed: the DLL owns the bytes and the script
// reads them with Dev::Read(pointer, size).
EXPORT uint8_t* spike_frame_ptr(int w, int h, uint32_t frame)
{
    g_frame.resize(size_t(BMP_HEADER) + size_t(w) * h * 4);
    writeBmp(g_frame.data(), int(g_frame.size()), w, h, frame);
    return g_frame.data();
}

EXPORT int spike_frame_size() { return int(g_frame.size()); }
