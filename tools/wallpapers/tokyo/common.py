import os
import re

import numpy as np
from scipy import ndimage
from PIL import Image

W, H = 3840, 2160


def hexc(h):
    h = h.lstrip('#')
    c = np.array([int(h[i:i + 2], 16) for i in (0, 2, 4)], np.float32) / 255
    return srgb2lin(c)


def srgb2lin(c):
    c = np.asarray(c, np.float32)
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def lin2srgb(c):
    c = np.clip(c, 0, 1)
    return np.where(c <= 0.0031308, c * 12.92, 1.055 * np.power(c, 1 / 2.4) - 0.055)


def grid(w=W, h=H):
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    return x, y


def smooth(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)


def cover(d, aa=1.0):
    """Coverage of a shape from its signed distance in pixels (inside < 0):
    exactly one pixel of soft edge, so no step and no blur."""
    return np.clip(0.5 - d / aa, 0, 1)


def mix(a, b, t):
    t = t[..., None] if np.ndim(t) == 2 else t
    return a * (1 - t) + b * t


def noise1d(n, octaves, seed, base=8, persistence=0.5):
    rng = np.random.default_rng(seed)
    out = np.zeros(n, np.float32)
    amp, tot, f = 1.0, 0.0, base
    for _ in range(octaves):
        pts = rng.standard_normal(f + 3).astype(np.float32)
        xs = np.linspace(0, f, n)
        out += amp * ndimage.map_coordinates(pts, [xs + 1], order=3, mode='nearest')
        tot += amp
        amp *= persistence
        f *= 2
    return out / tot


def noise2d(w, h, cells, octaves, seed, persistence=0.5, aspect=1.0):
    """Smooth value noise: cubic upsampling of random grids, summed."""
    rng = np.random.default_rng(seed)
    out = np.zeros((h, w), np.float32)
    amp, tot = 1.0, 0.0
    cx = cells
    for _ in range(octaves):
        cy = max(2, int(round(cx * h / w * aspect)))
        g = rng.standard_normal((cy + 3, cx + 3)).astype(np.float32)
        ys = np.linspace(1, cy + 1, h)
        xs = np.linspace(1, cx + 1, w)
        # separable cubic: rows then columns
        tmp = ndimage.map_coordinates(g, np.meshgrid(np.arange(cy + 3), xs, indexing='ij'), order=3)
        out += amp * ndimage.map_coordinates(tmp, np.meshgrid(ys, np.arange(w), indexing='ij'), order=3)
        tot += amp
        amp *= persistence
        cx *= 2
    return out / tot


def glow(img, sigma):
    return np.stack([ndimage.gaussian_filter(img[..., i], sigma) for i in range(3)], -1)


def save(lin, path, quality=95):
    """Linear light to sRGB, 16-bit precision dithered down to 8 bits with
    triangular noise, so no gradient bands; JPEG with no chroma
    subsampling, so edges keep their colour."""
    s = lin2srgb(lin) * 255.0
    rng = np.random.default_rng(7)
    s = s + (rng.random(s.shape, np.float32) - rng.random(s.shape, np.float32))
    img = Image.fromarray(np.clip(np.round(s), 0, 255).astype(np.uint8))
    if path.endswith('.png'):
        img.save(path)
    else:
        img.save(path, quality=quality, subsampling=0, optimize=True, progressive=True)
    return img


def simurgh_svg():
    """The Simurgh (shell/components/art/simurgh.svg) alone: no tile behind
    it, filled white, so its alpha is the mask."""
    here = os.path.dirname(os.path.abspath(__file__))
    s = open(os.path.join(here, "../../../shell/components/art/simurgh.svg")).read()
    s = re.sub(r"<rect[^>]*/>", "", s)
    return re.sub(r'fill="#[0-9A-Fa-f]{6}"', 'fill="#FFFFFF"', s)
