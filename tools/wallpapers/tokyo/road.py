import sys
import numpy as np
from scipy import ndimage
from common import *  # noqa: F403

x, y = grid()
X = np.arange(W, dtype=np.float32)
HZ = H * 0.47

# --- sky: lilac overhead into rose and a band of gold low down ---------------
stops = [(0.0, '#3A2378'), (0.30, '#6A3496'), (0.55, '#B24E9E'), (0.75, '#F2768E'), (0.90, '#FFA27A'), (1.0, '#FFC88A')]
tt = np.clip(y / HZ, 0, 1)
img = np.zeros((H, W, 3), np.float32) + hexc(stops[0][1])
for (a, ca), (b, cb) in zip(stops, stops[1:]):
    k = np.clip((tt - a) / (b - a), 0, 1)
    img = np.where((tt >= a)[..., None], mix(hexc(ca), hexc(cb), smooth(0, 1, k)), img)
# long ribbons of cloud swept across, lit rose and peach
for i, (yc, amp, th, seed) in enumerate([(0.14, 0.05, 0.55, 1), (0.30, 0.06, 0.6, 2), (0.42, 0.03, 0.62, 3)]):
    n = noise2d(W, H, 2, 6, seed=1000 + seed, aspect=9.0, persistence=0.6)
    wave = H * (yc + amp * np.sin(x / W * 5.2 + seed * 1.7))
    band = np.exp(-((y - wave) / (H * 0.07)) ** 2)
    c = smooth(th, th + 0.18, n * 0.5 + 0.5) * band
    col = mix(hexc('#E0609E'), hexc('#FFB08A'), smooth(0.05, 0.45, y / H))
    img = mix(img, col, np.clip(c * 0.85, 0, 1))
# the low sun behind the far hills
sx, sy, sr = W * 0.56, HZ + 40, 250.0
ds = np.hypot(x - sx, y - sy)
img = img + hexc('#FFB070')[None, None] * (np.exp(-np.maximum(ds - sr, 0) / 300.0) * 0.5)[..., None]
img = mix(img, mix(hexc('#FFF2B0'), hexc('#FFB070'), smooth(sy - sr, sy + sr * 0.3, y)), cover(ds - sr))

# --- hills, far to near ---------------------------------------------------------
def hills(base, amp, freq, seed, col, rimc, valley=None):
    global img
    n = noise1d(W, 4, seed=seed, base=freq, persistence=0.45)
    top = base - amp * (0.55 + 0.45 * n)
    if valley is not None:
        vx, vw, depth = valley
        top = top + depth * np.exp(-((X - vx) / vw) ** 2)
    sl = np.gradient(top)
    dd = (y - top[None, :]) / np.sqrt(1 + sl[None, :] ** 2)
    c = cover(-dd)
    below = np.maximum(dd, 0)
    body = mix(hexc(col) * 1.12, hexc(col) * 0.82, smooth(0, 600, below))
    body = body + hexc(rimc)[None, None] * (np.exp(-below / 12) * 0.5)[..., None]
    img = mix(img, body, c)
    return top

hills(HZ + 30, 110, 4, 1101, '#9A4A9E', '#FFA0A0', (W * 0.56, 380, 70))
hills(HZ + 60, 170, 3, 1102, '#7A3A92', '#FF8A9A', (W * 0.52, 520, 120))

# --- the road: a ribbon winding toward the sun ----------------------------------
F = 900.0
rows = y > HZ + 2
z = F / np.maximum(y - HZ, 1e-3)            # depth
def centre(z):
    return W * 0.55 + (260.0 / z) * (7.5 * np.sin(z * 0.33 + 0.9) * smooth(0.3, 5, z) - 0.8)
xc = centre(z)
half = F / z * 1.15 * 260 / F * 3.0
half = 260 * 3.2 / z
# the ground: meadow either side, darker near
ground = mix(hexc('#6A3088'), hexc('#2C1450'), smooth(HZ, H, y))
gn = noise2d(W, H, 8, 4, seed=1103, aspect=5.0)
ground = ground * (0.94 + 0.08 * gn)[..., None]
groundc = cover(-(y - (HZ + 120 + 60 * noise1d(W, 3, seed=1104, base=3)[None, :])))
img = mix(img, ground, groundc * rows)
dxr = np.abs(x - xc)
road = cover(dxr - half) * rows
tarmac = mix(hexc('#5A2E7E'), hexc('#2A1648'), smooth(HZ, H, y))
img = mix(img, tarmac, road * groundc)
# its edges, lit warm by the sun, and the dashes down the middle
lw = np.maximum(half * 0.035, 0.6)
edges = (cover(np.abs(dxr - half * 0.94) - lw)) * rows * groundc
img = mix(img, hexc('#FFC08A'), edges * 0.9)
dash = (np.sin(z * 9.0) > 0.2).astype(np.float32)
mid = cover(dxr - lw * 0.9) * dash * rows * groundc
img = mix(img, hexc('#FFE2A8'), mid * 0.85)
# the sun's sheen along the road
img = img + hexc('#FFA070')[None, None] * (road * groundc * np.exp(-(np.maximum(y - HZ, 0) / 700)) * 0.25)[..., None]

# --- pines on the near slopes ---------------------------------------------------
rng = np.random.default_rng(1105)
for i in range(70):
    side = -1 if rng.random() < 0.5 else 1
    ty = HZ + 150 + rng.random() ** 1.7 * (H - HZ - 150)
    zt = F / (ty - HZ)
    tx = centre(np.array([zt]))[0] + side * (260 * 3.2 / zt * rng.uniform(1.6, 5.5))
    sc = (ty - HZ) / (H - HZ)
    th_ = 40 + 520 * sc ** 1.3
    tw = th_ * 0.32
    # a pine: three stacked triangles and a trunk, in its own box
    x0, x1 = int(max(0, tx - tw)), int(min(W, tx + tw + 2))
    y0, y1 = int(max(0, ty - th_ - 2)), int(min(H, ty + 2))
    if x1 <= x0 or y1 <= y0:
        continue
    sub = (slice(y0, y1), slice(x0, x1))
    Xs, Ys = x[sub], y[sub]
    yy = (ty - Ys) / th_
    halfw = np.zeros_like(yy)
    for s0, s1, w0 in ((0.05, 0.55, 1.0), (0.35, 0.8, 0.75), (0.6, 1.0, 0.5)):
        seg = np.clip((s1 - yy) / (s1 - s0), 0, 1) * ((yy >= s0) & (yy <= s1))
        halfw = np.maximum(halfw, seg * w0 * tw * 0.5)
    trunk = (yy >= 0) & (yy < 0.08)
    halfw = np.maximum(halfw, trunk * tw * 0.06)
    tc = cover(np.abs(Xs - tx) - halfw) * (halfw > 0)
    img[sub] = mix(img[sub], mix(hexc('#2A1046'), hexc('#4A2068'), 0.3 * (1 - sc)), tc)

img = img + hexc('#FF8A7A')[None, None] * (np.exp(-((y - HZ) / 120) ** 2) * 0.10)[..., None]
v = 1 - 0.20 * smooth(0.6, 1.35, np.hypot((x - W / 2) / (W / 2), (y - H * 0.5) / (H / 1.5)))
img = img * v[..., None]
out = sys.argv[1] if len(sys.argv) > 1 else 'road.png'
save(img, out)
print('saved', out)
