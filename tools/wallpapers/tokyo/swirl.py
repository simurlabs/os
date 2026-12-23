import sys, io
import numpy as np
import cairosvg
from PIL import Image
from scipy import ndimage
from common import *  # noqa: F403

x, y = grid()
cx, cy = W * 0.62, H * 0.46
dx, dy = x - cx, y - cy
r = np.hypot(dx, dy * 1.12)
th = np.arctan2(dy, dx)

# a field whose level lines are the bands: rings near the middle, pulled
# into a swirl further out, waved so no two bands run alike
twist = 2.2 * smooth(0, 2600, r)
phi = r / 90.0 + 3.4 * np.sin(th + twist * 1.6) * smooth(120, 2000, r) + 2.2 * np.sin(th * 2 - r / 480.0) * smooth(500, 2600, r)
phi = phi + 0.25 * noise2d(W, H, 4, 3, seed=900)
gy, gx = np.gradient(phi)
g = np.hypot(gx, gy) + 1e-6
k = np.floor(phi)
f = phi - k
# distance to the nearest band edge, in pixels: an exact soft edge
edge_d = np.minimum(f, 1 - f) / g
even = (k.astype(np.int64) % 2 == 0)

# colours: hot pink and peach in the middle, through rose and orchid, to
# deep violet at the edge
rr = np.clip(r / 2600.0, 0, 1)
stops = [(0.0, '#FFE1C2'), (0.12, '#FFB0B8'), (0.30, '#F2709E'), (0.55, '#B8489E'), (0.78, '#6E2D8C'), (1.0, '#3A1D66')]
base = np.zeros((H, W, 3), np.float32) + hexc(stops[0][1])
for (a, ca), (b, cb) in zip(stops, stops[1:]):
    kk = np.clip((rr - a) / (b - a), 0, 1)
    base = np.where((rr >= a)[..., None], mix(hexc(ca), hexc(cb), smooth(0, 1, kk)), base)
# alternate bands a step apart, each with a soft inner shade toward its edge
shade = 1 - 0.10 * smooth(0, 0.5, np.minimum(f, 1 - f))
levels = np.array([1.10, 0.80, 0.97, 0.70, 1.04, 0.86], np.float32)
warmth = np.array([0.0, 0.0, 0.35, 0.0, 0.15, 0.0], np.float32)
ki = k.astype(np.int64)
def band(idx):
    lv = levels[idx % 6][..., None]
    wm = warmth[idx % 6][..., None]
    return mix(base, base * 0.6 + hexc('#FF9E64') * 0.55, wm[..., 0]) * lv * shade[..., None]
here, nxt = band(ki), band(ki + np.where(f > 0.5, 1, -1))
t_edge = np.clip(0.5 - edge_d, 0, 0.5)
img = mix(here, nxt, t_edge)
# a glow at the heart
img = img + hexc('#FFD7B0')[None, None] * (np.exp(-(r / 520.0) ** 2) * 0.55)[..., None]

# the Simurgh rising out of the light
svg = simurgh_svg()
S = 1500
png = cairosvg.svg2png(bytestring=svg.encode(), output_width=S, output_height=S)
m = np.asarray(Image.open(io.BytesIO(png)).convert('RGBA'), np.float32)[..., 3] / 255.0
px, py = int(cx - S * 0.52), int(cy - S * 0.52)
mask = np.zeros((H, W), np.float32)
ys0, xs0 = max(0, py), max(0, px)
mask[ys0:min(H, py + S), xs0:min(W, px + S)] = m[ys0 - py:min(H, py + S) - py, xs0 - px:min(W, px + S) - px]
img = img * (1 - 0.35 * ndimage.gaussian_filter(mask, 40))[..., None]
img = mix(img, hexc('#3B1450'), mask * 0.97)
rim = np.clip(mask - ndimage.shift(mask, (7, -7), order=1), 0, 1)
img = img + hexc('#FFC2A8')[None, None] * (rim * 0.6)[..., None]

v = 1 - 0.22 * smooth(0.55, 1.35, np.hypot((x - W / 2) / (W / 2), (y - H * 0.5) / (H / 1.5)))
img = img * v[..., None]
out = sys.argv[1] if len(sys.argv) > 1 else 'swirl.png'
save(img, out)
print('saved', out)
