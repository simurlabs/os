# Tokyo Night's pictures

The three pictures in `themes/tokyo/wallpapers/` are drawn by these
scripts, at 3840 x 2160, with no source image (ADR 0285):

    python3 sunset.py 1-tokyo-sunset.jpg   # a striped sun over a lake, the Simurgh in flight
    python3 swirl.py 2-tokyo-swirl.jpg     # the Simurgh in a swirl of rose and violet
    python3 road.py 3-tokyo-road.jpg       # a road winding into the sun, pines either side

They need Python 3 with numpy, scipy, Pillow and cairosvg. Every shape is
drawn from its exact distance or coverage, so each edge is one pixel of
soft blend at 4K, never a stair; colour is mixed in linear light, kept in
floats and dithered once to 8 bits, so no gradient bands; the JPEG keeps
full colour resolution (4:4:4, quality 95).
