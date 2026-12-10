// Unit test of packaging/hyprland/simurvan-adopt-frame.hpp (ADR 0076): the
// copy of the picture a connector shows into the buffer of Hyprland's first
// modeset. libdrm's calls are stood in for here; the "device" is a memfd
// holding the picture, so the mapping is a real one. Built and run by
// tests/hyprland_patch_test.sh.

#include "simurvan-adopt-frame.hpp"

#include <cstdio>
#include <cstdlib>
#include <string>
#include <sys/mman.h>
#include <unistd.h>
#include <vector>

namespace {
    struct SFakeDevice {
        uint32_t                 connectorType = DRM_MODE_CONNECTOR_VIRTUAL;
        uint32_t                 typeId        = 1;
        drmModeConnection        connection    = DRM_MODE_CONNECTED;
        uint32_t                 encoderId     = 31;
        uint32_t                 crtcId        = 41;
        int                      modeValid     = 1;
        uint32_t                 bufferId      = 51;
        uint32_t                 fbWidth = 4, fbHeight = 3, pitch = 32; // 8 pixels a row, 4 used
        uint32_t                 format        = DRM_FORMAT_XRGB8888;
        uint32_t                 handle        = 61;
        uint32_t                 flags         = 0;
        uint64_t                 modifier      = 0;
        bool                     mapFails      = false;
        std::vector<std::string> calls;
        int                      live = 0; // allocated, not freed
    };
    SFakeDevice dev;
    int         failures = 0;
    void        expect(bool ok, const char* what) {
        if (ok)
            return;
        ++failures;
        std::fprintf(stderr, "FAIL %s\n", what);
    }
    template <typename T>
    T* make() {
        ++dev.live;
        return static_cast<T*>(std::calloc(1, sizeof(T)));
    }
    template <typename T>
    void drop(T* p) {
        if (!p)
            return;
        --dev.live;
        std::free(p);
    }
}

extern "C" {
const char* drmModeGetConnectorTypeName(uint32_t type) {
    return type == DRM_MODE_CONNECTOR_VIRTUAL ? "Virtual" : type == DRM_MODE_CONNECTOR_eDP ? "eDP" : nullptr;
}
drmModeResPtr drmModeGetResources(int) {
    auto* r             = make<drmModeRes>();
    r->count_connectors = 2;
    r->connectors       = static_cast<uint32_t*>(std::calloc(2, sizeof(uint32_t)));
    r->connectors[0]    = 20; // another connector, never the one asked for
    r->connectors[1]    = 21;
    return r;
}
void drmModeFreeResources(drmModeResPtr r) {
    if (r)
        std::free(r->connectors);
    drop(r);
}
drmModeConnectorPtr drmModeGetConnector(int, uint32_t id) {
    auto* c              = make<drmModeConnector>();
    c->connector_id      = id;
    c->connector_type    = id == 21 ? dev.connectorType : DRM_MODE_CONNECTOR_eDP;
    c->connector_type_id = id == 21 ? dev.typeId : 7;
    c->connection        = dev.connection;
    c->encoder_id        = id == 21 ? dev.encoderId : 0;
    return c;
}
void            drmModeFreeConnector(drmModeConnectorPtr c) { drop(c); }
drmModeEncoderPtr drmModeGetEncoder(int, uint32_t id) {
    if (id != dev.encoderId)
        return nullptr;
    auto* e    = make<drmModeEncoder>();
    e->crtc_id = dev.crtcId;
    return e;
}
void         drmModeFreeEncoder(drmModeEncoderPtr e) { drop(e); }
drmModeCrtcPtr drmModeGetCrtc(int, uint32_t id) {
    if (id != dev.crtcId)
        return nullptr;
    auto* c       = make<drmModeCrtc>();
    c->mode_valid = dev.modeValid;
    c->buffer_id  = dev.bufferId;
    return c;
}
void drmModeFreeCrtc(drmModeCrtcPtr c) { drop(c); }
drmModeFB2Ptr drmModeGetFB2(int, uint32_t id) {
    dev.calls.push_back("getfb2 " + std::to_string(id));
    if (id != 51)
        return nullptr;
    auto* f         = make<drmModeFB2>();
    f->width        = dev.fbWidth;
    f->height       = dev.fbHeight;
    f->pixel_format = dev.format;
    f->handles[0]   = dev.handle;
    f->pitches[0]   = dev.pitch;
    f->flags        = dev.flags;
    f->modifier     = dev.modifier;
    return f;
}
void drmModeFreeFB2(drmModeFB2Ptr f) { drop(f); }
int  drmIoctl(int, unsigned long request, void* arg) {
    if (request != DRM_IOCTL_MODE_MAP_DUMB)
        return -1;
    auto* m = static_cast<drm_mode_map_dumb*>(arg);
    dev.calls.push_back("map " + std::to_string(m->handle));
    if (dev.mapFails) {
        errno = EINVAL;
        return -1;
    }
    m->offset = 0;
    return 0;
}
int drmCloseBufferHandle(int, uint32_t handle) {
    dev.calls.push_back("close " + std::to_string(handle));
    return 0;
}
}

namespace {
    // The "device": a memfd with the shown picture, pixel (x, y) = 0x00YYXXAA-ish.
    int shownPicture() {
        const int fd = memfd_create("shown", 0);
        std::vector<uint32_t> px(size_t{dev.pitch / 4} * dev.fbHeight, 0xDEADBEEFu);
        for (uint32_t y = 0; y < dev.fbHeight; ++y)
            for (uint32_t x = 0; x < dev.fbWidth; ++x)
                px[size_t{y} * (dev.pitch / 4) + x] = (y << 16) | (x << 8) | 0x11u; // X byte 0: must become opaque
        if (write(fd, px.data(), px.size() * 4) != static_cast<ssize_t>(px.size() * 4))
            std::abort();
        return fd;
    }
    bool run(std::string* why, std::vector<uint32_t>* out, uint32_t w = 4, uint32_t h = 3, uint32_t dstFormat = DRM_FORMAT_ARGB8888,
             const char* name = "Virtual-1") {
        const int fd = shownPicture();
        dev.calls.clear();
        out->assign(size_t{6} * h, 0x12345678u); // 6 pixels a row in the new buffer
        const char* reason = "";
        const bool  ok     = SimurvanAdopt::copyShownFrame(fd, name, reinterpret_cast<uint8_t*>(out->data()), 24, w, h, dstFormat, &reason);
        close(fd);
        *why = reason;
        return ok;
    }
    bool closedOnce() {
        int n = 0;
        for (auto const& c : dev.calls)
            n += c == "close 61";
        return n == 1;
    }
}

int main() {
    std::string           why;
    std::vector<uint32_t> buf;

    expect(SimurvanAdopt::connectorName(nullptr).empty(), "no connector, no name");

    // The usual case: the connector's CRTC shows a 32-bit dumb buffer of the same size.
    expect(run(&why, &buf), "a shown frame of the same size is copied");
    expect(why == "copied", "and says so");
    expect(buf[0] == 0xFF000011u && buf[3] == 0xFF000311u && buf[6 * 2 + 1] == 0xFF020111u, "pixel for pixel, row by row, opaque");
    expect(buf[4] == 0x12345678u && buf[5] == 0x12345678u, "nothing past the picture's width in a row is touched");
    expect(closedOnce(), "the handle GETFB2 made is closed once");
    expect(dev.live == 0, "everything libdrm gave is freed");

    // Each refusal copies nothing, closes the handle when there was one, frees everything.
    auto refused = [&](const char* what, const char* reason) {
        const bool ok = run(&why, &buf);
        expect(!ok, what);
        expect(why == reason, reason);
        expect(buf[0] == 0x12345678u, "nothing is written when refused");
        expect(dev.live == 0, "everything libdrm gave is freed when refused");
    };
    dev.fbWidth = 5;
    refused("another size is refused", "another size");
    expect(closedOnce(), "the handle is closed when refused too");
    dev.fbWidth = 4;
    dev.format  = DRM_FORMAT_XBGR8888;
    refused("another format is refused", "not one linear plane of 32-bit RGB");
    dev.format = DRM_FORMAT_XRGB8888;
    dev.flags = DRM_MODE_FB_MODIFIERS, dev.modifier = I915_FORMAT_MOD_X_TILED;
    refused("a tiled buffer is refused", "not one linear plane of 32-bit RGB");
    dev.modifier = DRM_FORMAT_MOD_LINEAR;
    expect(run(&why, &buf), "a linear buffer with modifiers is copied");
    dev.flags = 0, dev.modifier = 0;
    dev.handle = 0;
    refused("no handle (not the master) is refused", "no handle (not the DRM master)");
    dev.handle   = 61;
    dev.mapFails = true;
    refused("a buffer that does not map is refused", "the buffer does not map (not a dumb buffer)");
    expect(closedOnce(), "and its handle is closed");
    dev.mapFails  = false;
    dev.modeValid = 0;
    refused("a CRTC that is off gives nothing", "the CRTC is off");
    dev.modeValid = 1;
    dev.bufferId  = 0;
    refused("a CRTC with no framebuffer gives nothing", "the CRTC is off");
    dev.bufferId   = 51;
    dev.connection = DRM_MODE_DISCONNECTED;
    refused("a disconnected connector gives nothing", "the connector drives no CRTC");
    dev.connection = DRM_MODE_CONNECTED;
    dev.encoderId  = 0;
    refused("a connector with no encoder gives nothing", "the connector drives no CRTC");
    dev.encoderId = 31;
    dev.typeId    = 2;
    refused("another connector's name gives nothing", "no connector of that name");
    dev.typeId = 1;
    expect(!run(&why, &buf, 4, 3, DRM_FORMAT_ARGB8888, "eDP-7") && why == "the connector drives no CRTC", "the right connector by name, not the first");
    expect(!run(&why, &buf, 4, 3, DRM_FORMAT_XBGR8888) && why == "the new buffer is not 32-bit RGB", "the new buffer must be 32-bit RGB");
    expect(dev.calls.empty(), "and then no device call is made at all");
    expect(!run(&why, &buf, 7, 3) && why == "no buffer to fill", "a row of the new buffer too short for the picture");
    expect(run(&why, &buf, 4, 3, DRM_FORMAT_XRGB8888), "an XRGB buffer is filled too");
    expect(dev.live == 0, "nothing leaks over all the cases");

    if (failures)
        std::fprintf(stderr, "%d failed\n", failures);
    return failures ? 1 : 0;
}
