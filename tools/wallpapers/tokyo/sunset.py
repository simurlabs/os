import sys, re, io
import numpy as np
import cairosvg
from PIL import Image
from scipy import ndimage
from common import *  # noqa: F403

x, y = grid()
X = np.arange(W, dtype=np.float32)
HZ = H * 0.64

# --- sky: violet overhead, through rose, to gold at the horizon -------------
stops = [(0.00, '#24185A'), (0.22, '#46237A'), (0.42, '#8A2E8C'), (0.56, '#D2477F'),
         (0.66, '#FF6F6A'), (0.74, '#FF9A62'), (0.80, '#FFC37A')]
t = y / HZ * 0.80
sky = np.zeros((H, W, 3), np.float32) + hexc(stops[0][1])
for (a, ca), (b, cb) in zip(stops, stops[1:]):
    k = np.clip((t - a) / (b - a), 0, 1)
    sky = np.where((t >= a)[..., None], mix(hexc(ca), hexc(cb), smooth(0, 1, k)), sky)
# the sun
sx, sy, sr = W * 0.66, HZ - 150, 360.0
ds = np.hypot(x - sx, y - sy)
sky = sky + hexc('#FF8A5C')[None, None] * (np.exp(-np.maximum(ds - sr, 0) / 260.0) * 0.55)[..., None]
sky = sky + hexc('#FFD27A')[None, None] * (np.exp(-np.maximum(ds - sr, 0) / 60.0) * 0.45)[..., None]
# its bands: gaps across the lower half, each wider than the one above
cut = np.zeros((H, W), np.float32)
for k in range(9):
    yy = sy + 20 + k * 40
    gap = 5 + 4.5 * k
    cut = np.maximum(cut, cover(np.abs(y - yy) - gap / 2))
sun_cov = cover(ds - sr) * (1 - cut * (y > sy))
sun_col = mix(hexc('#FFF4B0'), hexc('#FF8F5A'), smooth(sy - sr, sy + sr, y))
img = mix(sky, sun_col, sun_cov)

# --- clouds: long brushed streaks, lit from below by the sun ------------------
for i, (yc, spread, dens, seed) in enumerate([(0.10, 0.10, 0.55, 1), (0.24, 0.08, 0.6, 2), (0.38, 0.07, 0.62, 3), (0.50, 0.05, 0.66, 4)]):
    n = noise2d(W, H, 3, 6, seed=600 + seed, aspect=7.0, persistence=0.58)
    shear = noise2d(W, H, 2, 2, seed=650 + seed, aspect=1.0)
    band = np.exp(-((y / HZ - yc - 0.05 * shear) / spread) ** 2)
    c = smooth(0.52, 0.72, n * 0.5 + 0.5 + (dens - 0.6) * 0.3) * band
    # lit underside: warmer and brighter near the sun's height and side
    warm = smooth(0.0, 0.9, y / HZ) * (0.55 + 0.45 * np.exp(-((x - sx) / 1600) ** 2))
    ccol = mix(hexc('#C55BA8'), hexc('#FFA48C'), warm)
    ccol = mix(ccol, hexc('#FFC58A'), np.clip(warm - 0.6, 0, 1) * 1.6)
    img = mix(img, ccol, np.clip(c * 0.75, 0, 1) * (y < HZ))

# --- the Simurgh, flying above it all -----------------------------------------
svg = simurgh_svg()
S = 760
png = cairosvg.svg2png(bytestring=svg.encode(), output_width=S, output_height=S)
m = np.asarray(Image.open(io.BytesIO(png)).convert('RGBA'), np.float32)[..., 3] / 255.0
px, py = int(W * 0.17), int(H * 0.08)
mask = np.zeros((H, W), np.float32)
mask[py:py + S, px:px + S] = m
rim = np.clip(mask - ndimage.shift(mask, (6, -6), order=1), 0, 1)
img = img + hexc('#FF9E7A')[None, None] * (ndimage.gaussian_filter(mask, 22) * 0.18)[..., None]
img = mix(img, hexc('#2A1548'), mask * 0.96)
img = img + hexc('#FFB089')[None, None] * (rim * 0.55)[..., None]

# --- the lake ------------------------------------------------------------------
lake_top = HZ
rows = np.arange(int(lake_top), H)
d = rows - lake_top
src = np.clip(lake_top - 1 - d * 0.9, 0, H - 1)
rip = noise2d(W, H - int(lake_top), 30, 4, seed=700, aspect=10.0)
ys = src[:, None] + rip * (1 + d[:, None] * 0.03)
xs = np.arange(W)[None, :] + rip * 3
refl = np.stack([ndimage.map_coordinates(img[..., i], [np.clip(ys, 0, H - 1), np.clip(xs, 0, W - 1)], order=1) for i in range(3)], -1)
refl = np.stack([ndimage.gaussian_filter(refl[..., i], (4, 2)) for i in range(3)], -1)
deep = hexc('#3A1E5E')
lake = mix(refl * 0.78, deep[None, None] * np.ones_like(refl), smooth(0, 700, d)[:, None] * 0.5)
# the sun's path on the water: broken gold lines
path = np.exp(-((np.arange(W)[None, :] - sx) / (230 + d[:, None] * 0.9)) ** 2)
gl = smooth(0.2, 0.8, noise2d(W, H - int(lake_top), 220, 2, seed=701, aspect=14.0) * 0.5 + 0.5)
lake = lake + hexc('#FFD48A')[None, None] * (path * gl * 0.75)[..., None]
img[int(lake_top):] = lake

# --- hills: rounded, far to near, a rose rim where the sun touches them -------
def hill(base, amp, freq, seed, col, rimc, rimw, xlim=None, lit=1.0):
    global img
    n = noise1d(W, 4, seed=seed, base=freq, persistence=0.45)
    top = base - amp * (0.5 + 0.5 * n)
    if xlim is not None:
        a, b, drop = xlim
        top = top + drop * (1 - smooth(a, b, X)) if a < b else top + drop * smooth(b, a, X)
    sl = np.gradient(top)
    dd = (y - top[None, :]) / np.sqrt(1 + sl[None, :] ** 2)
    c = cover(-dd)
    below = np.maximum(dd, 0)
    body = mix(hexc(col) * 1.15, hexc(col) * 0.8, smooth(0, 500, below))
    # rim light, strongest facing the sun
    face = np.clip(0.4 + 0.6 * np.exp(-((X - sx) / 1400) ** 2), 0, 1)[None, :] * lit
    body = body + hexc(rimc)[None, None] * (np.exp(-below / rimw) * face * 0.55)[..., None]
    img = mix(img, body, c)

hill(HZ + 4, 150, 3, 801, '#6A2E86', '#FF8C8C', 10, xlim=(W * 0.56, W * 0.26, 380))
hill(HZ + 10, 190, 2, 802, '#57267A', '#FF7A8A', 12, xlim=(W * 0.74, W * 0.98, 400))
hill(H * 0.86, 230, 2, 803, '#3A1A5E', '#F2709A', 14, xlim=(W * 0.30, W * 0.52, 300))
hill(H * 0.95, 180, 2, 804, '#28134A', '#D9608F', 16, xlim=(W * 0.92, W * 0.68, 240))
hill(H * 1.05, 200, 3, 805, '#1C0E36', '#B4507F', 18, lit=0.7)
# a warm haze over the horizon
img = img + hexc('#FF7A6A')[None, None] * (np.exp(-((y - HZ) / 140) ** 2) * 0.12)[..., None]
v = 1 - 0.18 * smooth(0.6, 1.35, np.hypot((x - W / 2) / (W / 2), (y - H * 0.5) / (H / 1.5)))
img = img * v[..., None]
out = sys.argv[1] if len(sys.argv) > 1 else 'sunset.png'
save(img, out)
print('saved', out)
