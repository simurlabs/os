// SPDX-License-Identifier: BSD-3-Clause
//
// Part of Simurvan's build of Hyprland (packaging/hyprland, ADR 0076),
// under Hyprland's own licence so it can go upstream as it is. Copied into
// src/output/ by the PKGBUILD; Monitor.cpp uses it (adopt-frame.patch).
//
// What it does: copy the picture a connector shows right now into a buffer
// of Hyprland's, so that the modeset Hyprland must make before its first
// frame shows that same picture instead of a flat colour.
//
// Why: the login screen's Hyprland starts while the boot screen's last
// frame is still on the display (Plymouth closed it with CLOSEFB, and
// simurvan-splash-hold.service keeps the DRM device open so the kernel does
// not put its console back). Hyprland's first commit is a modeset, and a
// modeset needs a buffer: upstream attaches a fresh one (black), Simurvan's
// first-frame-background.patch paints it the night. Either way the bird
// leaves the screen while the login screen is still loading. Copied, the
// boot screen's frame stays where it was until the login screen draws over
// it (the hold in the same patch).
//
// Only libdrm, nothing of Hyprland's, so tests/hyprland_patch_test.sh
// builds and runs it against stand-ins. Every refusal returns a reason and
// copies nothing: the caller then paints the background as before.
//   - the connector is found by Hyprland's name for it (TYPE-N, libdrm's
//     drmModeGetConnectorTypeName), connected, with a CRTC that is lit and
//     shows a framebuffer;
//   - that framebuffer is one plane of 32-bit XRGB or ARGB, linear, the
//     same size as the buffer to fill (no scaling, no conversion);
//   - its handle comes from GETFB2 (the kernel gives handles only to the
//     DRM master, which Hyprland is through logind) and maps through
//     MAP_DUMB (Plymouth's buffers are dumb buffers; a buffer that does not
//     map is refused);
//   - the copy is read only; the handle and the mapping are let go every
//     time.

#pragma once

#include <cerrno>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <string>
#include <string_view>

#include <sys/mman.h>
#include <xf86drm.h>
#include <xf86drmMode.h>
#include <drm_fourcc.h>

namespace SimurvanAdopt {

    // The name Hyprland (aquamarine) gives a connector: "Virtual-1", "eDP-1".
    inline std::string connectorName(const drmModeConnector* c) {
        if (!c)
            return {};
        const char* type = drmModeGetConnectorTypeName(c->connector_type);
        if (!type)
            return {};
        return std::string{type} + "-" + std::to_string(c->connector_type_id);
    }

    // The framebuffer the CRTC driving connector NAME shows, or 0 with WHY.
    inline uint32_t litFramebuffer(int fd, std::string_view name, const char** why) {
        drmModeRes* res = drmModeGetResources(fd);
        if (!res) {
            *why = "no DRM resources";
            return 0;
        }
        uint32_t fb = 0;
        *why        = "no connector of that name";
        for (int i = 0; i < res->count_connectors && fb == 0; ++i) {
            drmModeConnector* conn = drmModeGetConnector(fd, res->connectors[i]);
            if (!conn)
                continue;
            if (connectorName(conn) == name) {
                *why = "the connector drives no CRTC";
                if (conn->connection == DRM_MODE_CONNECTED && conn->encoder_id) {
                    drmModeEncoder* enc = drmModeGetEncoder(fd, conn->encoder_id);
                    if (enc && enc->crtc_id) {
                        drmModeCrtc* crtc = drmModeGetCrtc(fd, enc->crtc_id);
                        if (crtc && crtc->mode_valid && crtc->buffer_id)
                            fb = crtc->buffer_id;
                        else
                            *why = "the CRTC is off";
                        if (crtc)
                            drmModeFreeCrtc(crtc);
                    }
                    if (enc)
                        drmModeFreeEncoder(enc);
                }
            }
            drmModeFreeConnector(conn);
        }
        drmModeFreeResources(res);
        return fb;
    }

    inline bool is32BitRgb(uint32_t format) {
        return format == DRM_FORMAT_XRGB8888 || format == DRM_FORMAT_ARGB8888;
    }

    // Copy what connector NAME shows into DST (WIDTH x HEIGHT, DSTSTRIDE
    // bytes a row, DSTFORMAT XRGB8888 or ARGB8888), opaque. True when
    // copied; false with WHY when anything does not fit.
    inline bool copyShownFrame(int fd, std::string_view name, uint8_t* dst, size_t dstStride, uint32_t width, uint32_t height, uint32_t dstFormat,
                               const char** why) {
        if (fd < 0 || !dst || width == 0 || height == 0 || dstStride < size_t{width} * 4) {
            *why = "no buffer to fill";
            return false;
        }
        if (!is32BitRgb(dstFormat)) {
            *why = "the new buffer is not 32-bit RGB";
            return false;
        }
        const uint32_t fbId = litFramebuffer(fd, name, why);
        if (!fbId)
            return false;
        drmModeFB2* fb = drmModeGetFB2(fd, fbId);
        if (!fb) {
            *why = "GETFB2 refused";
            return false;
        }
        bool        copied = false;
        const bool  linear = !(fb->flags & DRM_MODE_FB_MODIFIERS) || fb->modifier == DRM_FORMAT_MOD_LINEAR;
        const auto  handle = fb->handles[0];
        if (!handle)
            *why = "no handle (not the DRM master)";
        else if (fb->width != width || fb->height != height)
            *why = "another size";
        else if (!is32BitRgb(fb->pixel_format) || fb->handles[1] || !linear)
            *why = "not one linear plane of 32-bit RGB";
        else if (fb->pitches[0] < width * 4)
            *why = "a row shorter than the picture";
        else {
            drm_mode_map_dumb map{};
            map.handle = handle;
            if (drmIoctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &map) != 0)
                *why = "the buffer does not map (not a dumb buffer)";
            else {
                const size_t length = size_t{fb->offsets[0]} + size_t{fb->pitches[0]} * height;
                void*        mapped = mmap(nullptr, length, PROT_READ, MAP_SHARED, fd, static_cast<off_t>(map.offset));
                if (mapped == MAP_FAILED)
                    *why = "mmap refused";
                else {
                    const auto* src = static_cast<const uint8_t*>(mapped) + fb->offsets[0];
                    for (uint32_t y = 0; y < height; ++y) {
                        const auto* from = reinterpret_cast<const uint32_t*>(src + size_t{y} * fb->pitches[0]);
                        auto*       to   = reinterpret_cast<uint32_t*>(dst + size_t{y} * dstStride);
                        for (uint32_t x = 0; x < width; ++x)
                            to[x] = from[x] | 0xFF000000u;
                    }
                    munmap(mapped, length);
                    copied = true;
                    *why   = "copied";
                }
            }
        }
        // GETFB2 made the handle in this file: let go of it, whatever came of it.
        // Planes may share one handle; each distinct one is closed once.
        for (int i = 0; i < 4; ++i) {
            bool seen = false;
            for (int j = 0; j < i; ++j)
                seen = seen || fb->handles[j] == fb->handles[i];
            if (fb->handles[i] && !seen)
                drmCloseBufferHandle(fd, fb->handles[i]);
        }
        drmModeFreeFB2(fb);
        return copied;
    }

}
