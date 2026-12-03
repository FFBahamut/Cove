#!/usr/bin/env python3
"""Renders the Cove app icon and writes Resources/AppIcon.png + AppIcon.icns.

Design: a midnight squircle (macOS icon grid: 824 px body on a 1024 px
canvas) lit by a soft aurora. In the middle, a thick glowing "C" - the
letter, and the curve of a sheltered cove - sweeps from coral through
violet to cyan and mint. Resting in its mouth is the island itself: a
black glass capsule with five live bars, the same shape the app floats
under the menu bar.

Requires Pillow + NumPy (only to *regenerate* the icon; the generated files are
committed, so building the app needs neither).

    python3 Tools/make_icon.py
"""
from __future__ import annotations

import io
import math
import os
import struct
import sys

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES = os.path.join(ROOT, "Resources")

S = 3                      # supersampling factor
N = 1024 * S               # working canvas
BODY = 824 * S             # squircle size (Apple macOS icon grid)
OFF = (N - BODY) // 2

CORAL = (255, 122, 138)
MAGENTA = (236, 92, 214)
VIOLET = (140, 116, 255)
CYAN = (40, 214, 255)
MINT = (96, 255, 204)


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)


def squircle_mask(size: int, exponent: float = 5.0) -> Image.Image:
    """Superellipse |x|^n + |y|^n <= 1 (close to Apple's continuous squircle)."""
    ys, xs = np.mgrid[0:size, 0:size].astype(np.float64)
    c = (size - 1) / 2
    x = np.abs((xs - c) / c)
    y = np.abs((ys - c) / c)
    inside = x ** exponent + y ** exponent
    edge = 1.5 / c * exponent
    alpha = np.clip((1 - inside) / edge + 0.5, 0, 1)
    return Image.fromarray((alpha * 255).astype(np.uint8), "L")


def rgba(color, alpha: np.ndarray) -> Image.Image:
    h, w = alpha.shape
    out = np.zeros((h, w, 4), dtype=np.uint8)
    out[..., 0], out[..., 1], out[..., 2] = color
    out[..., 3] = np.clip(alpha * 255, 0, 255).astype(np.uint8)
    return Image.fromarray(out, "RGBA")


def ramp(t: np.ndarray, stops) -> np.ndarray:
    """Piecewise-linear colour ramp; t in [0, 1] -> (h, w, 3) floats."""
    out = np.zeros(t.shape + (3,), dtype=np.float64)
    for (p0, c0), (p1, c1) in zip(stops, stops[1:]):
        m = (t >= p0) & (t <= p1)
        local = (t - p0) / max(p1 - p0, 1e-9)
        for k in range(3):
            out[..., k] = np.where(m, c0[k] + (c1[k] - c0[k]) * local, out[..., k])
    return out


def background(size: int) -> Image.Image:
    ys, xs = np.mgrid[0:size, 0:size].astype(np.float64) / size
    # Midnight, a touch lighter at the top.
    base = ramp(ys, [(0.0, (30, 26, 64)), (0.5, (13, 12, 32)), (1.0, (6, 7, 18))])

    def glow(cx, cy, r, color, k):
        d = np.sqrt((xs - cx) ** 2 + (ys - cy) ** 2) / r
        a = np.clip(1 - d, 0, 1) ** 2.2 * k
        for i in range(3):
            base[..., i] += color[i] * a

    glow(0.88, 0.05, 0.75, MAGENTA, 0.30)   # aurora, top right
    glow(0.10, 0.98, 0.80, (0, 160, 190), 0.30)  # deep teal, bottom left
    glow(0.50, 0.52, 0.42, VIOLET, 0.16)    # behind the mark
    return Image.fromarray(np.clip(base, 0, 255).astype(np.uint8), "RGB").convert("RGBA")


def cove_ring(size: int):
    """The "C": a thick arc opening to the right with round ends and a
    gradient along its length. Returns (colour layer, alpha array)."""
    ys, xs = np.mgrid[0:size, 0:size].astype(np.float64)
    cx, cy = size * 0.5, size * 0.5
    radius, half = size * 0.285, size * 0.072
    gap = math.radians(62)                     # half-opening on the right
    dx, dy = xs - cx, ys - cy
    ang = np.arctan2(dy, dx)                   # 0 = right, +pi/2 = down
    # Distance to the arc (angles outside the opening) or to its end caps.
    r = np.sqrt(dx * dx + dy * dy)
    on_arc = np.abs(ang) >= gap
    d_arc = np.abs(r - radius)
    ends = []
    for sign in (1, -1):
        ex, ey = cx + radius * math.cos(sign * gap), cy + radius * math.sin(sign * gap)
        ends.append(np.sqrt((xs - ex) ** 2 + (ys - ey) ** 2))
    d = np.where(on_arc, d_arc, np.minimum(*ends))
    aa = 1.2 * S
    alpha = np.clip((half - d) / aa + 0.5, 0, 1)
    # Gradient along the sweep: bottom end -> left -> top end.
    sweep = (ang % (2 * math.pi))              # 0..2pi, clockwise from right (y down)
    t = np.clip((sweep - gap) / (2 * math.pi - 2 * gap), 0, 1)
    color = ramp(t, [(0.0, MINT), (0.3, CYAN), (0.62, VIOLET), (0.84, MAGENTA), (1.0, CORAL)])
    # Tube shading: brighter on the inner-top edge, darker underneath.
    across = np.clip((r - radius) / half, -1, 1)
    light = 1.0 + 0.22 * (1 - np.abs(across)) ** 2 - 0.18 * np.clip(across, 0, 1)
    color = np.clip(color * light[..., None], 0, 255)
    layer = np.zeros((size, size, 4), dtype=np.uint8)
    layer[..., :3] = color.astype(np.uint8)
    layer[..., 3] = (alpha * 255).astype(np.uint8)
    return Image.fromarray(layer, "RGBA"), alpha


def capsule(size: int) -> Image.Image:
    """The island: black glass capsule, hairline rim, five glowing bars."""
    layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    w, h = size * 0.43, size * 0.15
    x0, y0 = size * 0.5 - w * 0.36, size * 0.5 - h / 2
    box = [x0, y0, x0 + w, y0 + h]

    shadow = Image.new("L", (size, size), 0)
    ImageDraw.Draw(shadow).rounded_rectangle([box[0], box[1] + 14 * S, box[2], box[3] + 14 * S], radius=h / 2, fill=255)
    shadow = shadow.filter(ImageFilter.GaussianBlur(22 * S)).point(lambda a: int(a * 0.7))
    layer.alpha_composite(Image.merge("RGBA", [Image.new("L", (size, size), 0)] * 3 + [shadow]))

    body = Image.new("L", (size, size), 0)
    ImageDraw.Draw(body).rounded_rectangle(box, radius=h / 2, fill=255)
    ys = np.mgrid[0:size, 0:size][0].astype(np.float64)
    shade = ramp(np.clip((ys - y0) / h, 0, 1), [(0.0, (34, 34, 44)), (0.5, (8, 8, 12)), (1.0, (2, 2, 4))])
    fill = np.zeros((size, size, 4), dtype=np.uint8)
    fill[..., :3] = shade.astype(np.uint8)
    fill[..., 3] = np.array(body)
    layer.alpha_composite(Image.fromarray(fill, "RGBA"))

    rim = ImageChops.subtract(body, body.filter(ImageFilter.MinFilter(2 * S + 1)))
    rim_grad = Image.fromarray((ramp(np.clip((ys - y0) / h, 0, 1), [(0.0, (150, 150, 150)), (0.6, (30, 30, 30)), (1.0, (60, 60, 60))])[..., 0]).astype(np.uint8), "L")
    layer.alpha_composite(Image.merge("RGBA", [Image.new("L", (size, size), 255)] * 3 + [ImageChops.multiply(rim, rim_grad)]))

    # Bars, left aligned after an artwork dot, like the playing capsule.
    bars = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    bd = ImageDraw.Draw(bars)
    dot_r = h * 0.30
    dcx, dcy = x0 + h / 2, y0 + h / 2
    art = Image.new("L", (size, size), 0)
    ImageDraw.Draw(art).ellipse([dcx - dot_r, dcy - dot_r, dcx + dot_r, dcy + dot_r], fill=255)
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float64)
    tt = np.clip(((xx - (dcx - dot_r)) + (yy - (dcy - dot_r))) / (4 * dot_r), 0, 1)
    art_col = ramp(tt, [(0.0, CORAL), (0.5, MAGENTA), (1.0, VIOLET)])
    art_rgba = np.zeros((size, size, 4), dtype=np.uint8)
    art_rgba[..., :3] = art_col.astype(np.uint8)
    art_rgba[..., 3] = np.array(art)
    bars.alpha_composite(Image.fromarray(art_rgba, "RGBA"))

    heights = [0.42, 0.78, 1.0, 0.62, 0.86, 0.48]
    colors = [CYAN, CYAN, MINT, MINT, CYAN, VIOLET]
    bw = h * 0.13
    gap = h * 0.13
    start = dcx + dot_r + h * 0.34
    for i, (hv, col) in enumerate(zip(heights, colors)):
        x = start + i * (bw + gap)
        bh = max(bw, hv * h * 0.56)
        bd.rounded_rectangle([x, dcy - bh / 2, x + bw, dcy + bh / 2], radius=bw / 2, fill=col + (255,))
    halo = bars.filter(ImageFilter.GaussianBlur(9 * S))
    layer.alpha_composite(halo)
    layer.alpha_composite(bars)
    return layer


def render() -> Image.Image:
    canvas = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    body = background(BODY)

    ring, _ = cove_ring(BODY)
    # Wide soft bloom, then a tighter glow, then the ring itself.
    for radius, k in ((70 * S, 0.55), (22 * S, 0.65)):
        bloom = ring.filter(ImageFilter.GaussianBlur(radius))
        bloom.putalpha(bloom.getchannel("A").point(lambda a, k=k: int(a * k)))
        body.alpha_composite(bloom)
    body.alpha_composite(ring)

    ys = np.mgrid[0:BODY, 0:BODY][0].astype(np.float64) / BODY
    body.alpha_composite(capsule(BODY))

    # Glass: top sheen and a hairline rim.
    mask = squircle_mask(BODY)
    sheen = rgba((255, 255, 255), smoothstep(0.42, 0.0, ys) * 0.10)
    body.alpha_composite(sheen)
    rim = ImageChops.subtract(mask, mask.filter(ImageFilter.MinFilter(2 * S + 1)))
    rim_grad = Image.fromarray((ramp(ys, [(0.0, (140, 140, 140)), (0.5, (34, 34, 34)), (1.0, (80, 80, 80))])[..., 0]).astype(np.uint8), "L")
    body.alpha_composite(Image.merge("RGBA", [Image.new("L", (BODY, BODY), 255)] * 3 + [ImageChops.multiply(rim, rim_grad)]))

    body.putalpha(ImageChops.multiply(body.getchannel("A"), mask))

    drop_alpha = Image.new("L", (N, N), 0)
    drop_alpha.paste(mask, (OFF, OFF + 10 * S))
    drop_alpha = drop_alpha.filter(ImageFilter.GaussianBlur(18 * S)).point(lambda a: int(a * 0.45))
    canvas.alpha_composite(Image.merge("RGBA", [Image.new("L", (N, N), 0)] * 3 + [drop_alpha]))
    canvas.alpha_composite(body, (OFF, OFF))
    return canvas.resize((1024, 1024), Image.LANCZOS)


def png_bytes(img: Image.Image, size: int) -> bytes:
    buf = io.BytesIO()
    img.resize((size, size), Image.LANCZOS).save(buf, format="PNG", optimize=True)
    return buf.getvalue()


def write_icns(master: Image.Image, path: str) -> None:
    # (OSType, pixel size). PNG payloads are valid for all of these on
    # macOS 10.7+; ic10..ic14 are the @2x variants.
    entries = [
        (b"icp4", 16), (b"icp5", 32), (b"icp6", 64),
        (b"ic07", 128), (b"ic08", 256), (b"ic09", 512), (b"ic10", 1024),
        (b"ic11", 32), (b"ic12", 64), (b"ic13", 256), (b"ic14", 512),
    ]
    chunks = b""
    for ostype, size in entries:
        data = png_bytes(master, size)
        chunks += ostype + struct.pack(">I", len(data) + 8) + data
    with open(path, "wb") as f:
        f.write(b"icns" + struct.pack(">I", len(chunks) + 8) + chunks)


def main() -> int:
    os.makedirs(RES, exist_ok=True)
    master = render()
    master.save(os.path.join(RES, "AppIcon.png"), optimize=True)
    write_icns(master, os.path.join(RES, "AppIcon.icns"))
    print("wrote Resources/AppIcon.png and Resources/AppIcon.icns")
    return 0


if __name__ == "__main__":
    sys.exit(main())
