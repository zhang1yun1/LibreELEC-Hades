#!/usr/bin/env python3
"""Generate lightweight Dark Cinema GRUB2 graphical theme PNGs using pure Python stdlib."""

import math
import os
import struct
import zlib

THEME_DIR = os.path.dirname(os.path.abspath(__file__))
ICONS_DIR = os.path.join(THEME_DIR, "icons")


def write_png(path, width, height, rgba_bytes):
    """Write an RGBA PNG file from raw bytes/bytearray (width * height * 4)."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    stride = width * 4
    raw = bytearray((stride + 1) * height)
    for y in range(height):
        src_off = y * stride
        dst_off = y * (stride + 1)
        raw[dst_off] = 0  # Filter type 0 (None)
        raw[dst_off + 1 : dst_off + 1 + stride] = rgba_bytes[src_off : src_off + stride]

    def chunk(tag, data):
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    compressed = zlib.compress(bytes(raw), level=9)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", compressed) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def clamp_byte(v):
    return 0 if v < 0 else (255 if v > 255 else int(v + 0.5))


def blend_pixel(buf, width, x, y, r, g, b, a):
    if a <= 0 or x < 0 or y < 0 or x >= width:
        return
    idx = (y * width + x) * 4
    if idx < 0 or idx + 3 >= len(buf):
        return
    sa = a / 255.0
    da = buf[idx + 3] / 255.0
    out_a = sa + da * (1.0 - sa)
    if out_a <= 1e-6:
        return
    buf[idx] = clamp_byte((r * sa + buf[idx] * da * (1.0 - sa)) / out_a)
    buf[idx + 1] = clamp_byte((g * sa + buf[idx + 1] * da * (1.0 - sa)) / out_a)
    buf[idx + 2] = clamp_byte((b * sa + buf[idx + 2] * da * (1.0 - sa)) / out_a)
    buf[idx + 3] = clamp_byte(out_a * 255.0)


def sd_rounded_box(px, py, cx, cy, half_w, half_h, radius):
    dx = abs(px - cx) - (half_w - radius)
    dy = abs(py - cy) - (half_h - radius)
    ox = max(dx, 0.0)
    oy = max(dy, 0.0)
    return math.hypot(ox, oy) + min(max(dx, dy), 0.0) - radius


def coverage_from_sd(sd):
    return max(0.0, min(1.0, 0.5 - sd))


def draw_rounded_box(buf, width, height, x0, y0, x1, y1, radius, fill_rgba, border_rgba=None, border_w=1.0):
    cx = (x0 + x1) * 0.5
    cy = (y0 + y1) * 0.5
    hw = (x1 - x0) * 0.5
    hh = (y1 - y0) * 0.5
    fr, fg, fb, fa = fill_rgba
    for y in range(max(0, int(y0) - 2), min(height, int(math.ceil(y1)) + 2)):
        for x in range(max(0, int(x0) - 2), min(width, int(math.ceil(x1)) + 2)):
            sd = sd_rounded_box(x + 0.5, y + 0.5, cx, cy, hw, hh, radius)
            outer_cov = coverage_from_sd(sd)
            if outer_cov <= 0:
                continue
            if border_rgba is not None:
                inner_cov = coverage_from_sd(sd + border_w)
                if inner_cov > 0:
                    blend_pixel(buf, width, x, y, fr, fg, fb, fa * inner_cov)
                b_cov = max(0.0, outer_cov - inner_cov)
                if b_cov > 0:
                    br, bg, bb, ba = border_rgba
                    blend_pixel(buf, width, x, y, br, bg, bb, ba * b_cov)
            else:
                blend_pixel(buf, width, x, y, fr, fg, fb, fa * outer_cov)


def save_nine_slice(prefix, total_size, corner, radius, fill_rgba, border_rgba, left_accent=None):
    buf = bytearray(total_size * total_size * 4)
    draw_rounded_box(
        buf, total_size, total_size,
        0.0, 0.0, float(total_size), float(total_size),
        float(radius), fill_rgba, border_rgba, border_w=1.2
    )
    if left_accent is not None:
        # Subtle glowing cyan accent bar inside the left edge
        ar, ag, ab, aa = left_accent
        draw_rounded_box(
            buf, total_size, total_size,
            3.0, 6.0, 7.0, float(total_size) - 6.0,
            2.0, (ar, ag, ab, aa), None
        )

    c = corner
    m = total_size - 2 * c

    def crop(cx, cy, cw, ch):
        out = bytearray(cw * ch * 4)
        for row in range(ch):
            src = ((cy + row) * total_size + cx) * 4
            dst = (row * cw) * 4
            out[dst : dst + cw * 4] = buf[src : src + cw * 4]
        return out

    slices = {
        "nw": (0, 0, c, c),
        "n":  (c, 0, m, c),
        "ne": (c + m, 0, c, c),
        "w":  (0, c, c, m),
        "c":  (c, c, m, m),
        "e":  (c + m, c, c, m),
        "sw": (0, c + m, c, c),
        "s":  (c, c + m, m, c),
        "se": (c + m, c + m, c, c),
    }
    for suffix, (sx, sy, sw, sh) in slices.items():
        write_png(os.path.join(THEME_DIR, f"{prefix}_{suffix}.png"), sw, sh, crop(sx, sy, sw, sh))


def generate_background():
    w, h = 1920, 1080
    # Generate compact gradient per-pixel with fast precomputed row/col math
    buf = bytearray(w * h * 4)
    cx = w * 0.5
    cy = h * 0.22
    max_d = math.hypot(w * 0.65, h * 0.85)
    # Precompute vertical base profile
    y_norm_list = [y / float(h - 1) for y in range(h)]
    dx2_list = [((x - cx) / (w * 0.65)) ** 2 for x in range(w)]
    for y in range(h):
        yn = y_norm_list[y]
        dy2 = ((y - cy) / (h * 0.85)) ** 2
        row_off = y * w * 4
        # Top cinema ambient sheen fading down
        base_r = 7.0 + 4.0 * (1.0 - yn)
        base_g = 11.0 + 8.0 * (1.0 - yn)
        base_b = 20.0 + 18.0 * (1.0 - yn)
        for x in range(w):
            d2 = dx2_list[x] + dy2
            glow = max(0.0, 1.0 - math.sqrt(d2))
            glow2 = glow * glow
            r = clamp_byte(base_r + 16.0 * glow2)
            g = clamp_byte(base_g + 34.0 * glow2)
            b = clamp_byte(base_b + 62.0 * glow2)
            off = row_off + x * 4
            buf[off] = r
            buf[off + 1] = g
            buf[off + 2] = b
            buf[off + 3] = 255
    write_png(os.path.join(THEME_DIR, "background.png"), w, h, buf)


def generate_progress_bars():
    # Track: bar_{w,c,e}.png (16px high, cap 8px)
    h = 16
    w = 32
    buf = bytearray(w * h * 4)
    draw_rounded_box(buf, w, h, 0.0, 1.0, float(w), float(h - 1), 7.0, (30, 41, 59, 210), (51, 65, 85, 220), 1.0)
    cap = 8
    mid = w - 2 * cap

    def crop(sx, sw):
        out = bytearray(sw * h * 4)
        for row in range(h):
            s_off = (row * w + sx) * 4
            d_off = row * sw * 4
            out[d_off : d_off + sw * 4] = buf[s_off : s_off + sw * 4]
        return out

    write_png(os.path.join(THEME_DIR, "bar_w.png"), cap, h, crop(0, cap))
    write_png(os.path.join(THEME_DIR, "bar_c.png"), mid, h, crop(cap, mid))
    write_png(os.path.join(THEME_DIR, "bar_e.png"), cap, h, crop(cap + mid, cap))

    # Fill: glow_{w,c,e}.png
    gbuf = bytearray(w * h * 4)
    draw_rounded_box(gbuf, w, h, 0.0, 1.0, float(w), float(h - 1), 7.0, (56, 189, 248, 255), (125, 211, 252, 230), 1.0)

    def crop_g(sx, sw):
        out = bytearray(sw * h * 4)
        for row in range(h):
            s_off = (row * w + sx) * 4
            d_off = row * sw * 4
            out[d_off : d_off + sw * 4] = gbuf[s_off : s_off + sw * 4]
        return out

    write_png(os.path.join(THEME_DIR, "glow_w.png"), cap, h, crop_g(0, cap))
    write_png(os.path.join(THEME_DIR, "glow_c.png"), mid, h, crop_g(cap, mid))
    write_png(os.path.join(THEME_DIR, "glow_e.png"), cap, h, crop_g(cap + mid, cap))


def draw_circle(buf, width, height, cx, cy, radius, fill_rgba):
    r, g, b, a = fill_rgba
    for y in range(max(0, int(cy - radius) - 2), min(height, int(math.ceil(cy + radius)) + 2)):
        for x in range(max(0, int(cx - radius) - 2), min(width, int(math.ceil(cx + radius)) + 2)):
            sd = math.hypot((x + 0.5) - cx, (y + 0.5) - cy) - radius
            cov = coverage_from_sd(sd)
            if cov > 0:
                blend_pixel(buf, width, x, y, r, g, b, a * cov)


def draw_capsule(buf, width, height, x0, y0, x1, y1, radius, fill_rgba):
    r, g, b, a = fill_rgba
    vx, vy = x1 - x0, y1 - y0
    vlen2 = vx * vx + vy * vy
    minx = max(0, int(min(x0, x1) - radius) - 2)
    maxx = min(width, int(math.ceil(max(x0, x1) + radius)) + 2)
    miny = max(0, int(min(y0, y1) - radius) - 2)
    maxy = min(height, int(math.ceil(max(y0, y1) + radius)) + 2)
    for y in range(miny, maxy):
        for x in range(minx, maxx):
            px, py = (x + 0.5) - x0, (y + 0.5) - y0
            t = 0.0 if vlen2 <= 1e-9 else max(0.0, min(1.0, (px * vx + py * vy) / vlen2))
            sd = math.hypot(px - vx * t, py - vy * t) - radius
            cov = coverage_from_sd(sd)
            if cov > 0:
                blend_pixel(buf, width, x, y, r, g, b, a * cov)


def draw_letter_badge(path, bg_fill, bg_border, segments):
    s = 48
    buf = bytearray(s * s * 4)
    draw_rounded_box(buf, s, s, 3.0, 3.0, 45.0, 45.0, 11.0, bg_fill, bg_border, 1.5)
    for (x0, y0, x1, y1, rad) in segments:
        draw_rounded_box(buf, s, s, x0, y0, x1, y1, rad, (248, 250, 252, 255), None)
    write_png(path, s, s, buf)


def generate_icons():
    # Windows 11 modern 4-pane blue emblem
    s = 48
    wbuf = bytearray(s * s * 4)
    draw_rounded_box(wbuf, s, s, 3.0, 3.0, 45.0, 45.0, 11.0, (15, 36, 72, 235), (56, 189, 248, 210), 1.4)
    # Four rounded panes inside
    draw_rounded_box(wbuf, s, s, 11.0, 11.0, 22.5, 22.5, 2.0, (56, 189, 248, 255), None)
    draw_rounded_box(wbuf, s, s, 25.5, 11.0, 37.0, 22.5, 2.0, (96, 165, 250, 255), None)
    draw_rounded_box(wbuf, s, s, 11.0, 25.5, 22.5, 37.0, 2.0, (37, 99, 235, 255), None)
    draw_rounded_box(wbuf, s, s, 25.5, 25.5, 37.0, 37.0, 2.0, (59, 130, 246, 255), None)
    write_png(os.path.join(ICONS_DIR, "windows.png"), s, s, wbuf)

    # Hades: Amber-Gold badge with bold 'H'
    draw_letter_badge(
        os.path.join(ICONS_DIR, "hades.png"),
        (146, 64, 14, 240),
        (251, 191, 36, 230),
        [
            (13.0, 12.0, 18.5, 36.0, 1.5),
            (29.5, 12.0, 35.0, 36.0, 1.5),
            (16.0, 21.2, 32.0, 26.8, 1.0),
        ],
    )

    # Hades-F (flhs): Emerald-Teal badge with bold 'F'
    draw_letter_badge(
        os.path.join(ICONS_DIR, "flhs.png"),
        (17, 94, 89, 240),
        (45, 212, 191, 230),
        [
            (14.5, 12.0, 20.0, 36.0, 1.5),
            (16.0, 12.0, 34.0, 17.2, 1.5),
            (16.0, 21.5, 30.5, 26.5, 1.5),
        ],
    )

    # CB1: Indigo-Violet badge with bold stylized 'C'
    draw_letter_badge(
        os.path.join(ICONS_DIR, "cb1.png"),
        (67, 56, 202, 240),
        (165, 180, 252, 230),
        [
            (13.5, 12.0, 19.2, 36.0, 2.2),
            (15.0, 12.0, 34.0, 17.4, 2.0),
            (15.0, 30.6, 34.0, 36.0, 2.0),
        ],
    )

    # LineageOS PC: Teal-Emerald badge with LineageOS arc + 3-node emblem
    lbuf = bytearray(s * s * 4)
    draw_rounded_box(lbuf, s, s, 3.0, 3.0, 45.0, 45.0, 11.0, (15, 118, 110, 240), (45, 212, 191, 235), 1.5)
    # Curved bridge connecting left/center/right nodes
    draw_capsule(lbuf, s, s, 12.5, 28.5, 24.0, 20.5, 1.8, (204, 251, 241, 255))
    draw_capsule(lbuf, s, s, 24.0, 20.5, 35.5, 28.5, 1.8, (204, 251, 241, 255))
    # Outer left and right nodes
    draw_circle(lbuf, s, s, 12.5, 28.5, 3.8, (248, 250, 252, 255))
    draw_circle(lbuf, s, s, 35.5, 28.5, 3.8, (248, 250, 252, 255))
    # Larger central node with teal accent core
    draw_circle(lbuf, s, s, 24.0, 20.5, 5.6, (248, 250, 252, 255))
    draw_circle(lbuf, s, s, 24.0, 20.5, 2.4, (13, 148, 136, 255))
    write_png(os.path.join(ICONS_DIR, "lineage.png"), s, s, lbuf)

    # Debian: Crimson-Rose badge with parametric spiral swirl emblem
    dbuf = bytearray(s * s * 4)
    draw_rounded_box(dbuf, s, s, 3.0, 3.0, 45.0, 45.0, 11.0, (136, 19, 55, 240), (251, 113, 133, 235), 1.5)
    pts = []
    steps = 36
    for idx in range(steps + 1):
        t = idx / float(steps)
        theta = 0.7 + t * (2.65 * math.pi)
        rad = 1.6 + t * 11.2
        px = 24.0 + rad * math.cos(theta)
        py = 23.8 + rad * math.sin(theta)
        thick = 1.35 + 0.85 * t * (1.0 - 0.35 * t)
        pts.append((px, py, thick))
    for i in range(len(pts) - 1):
        x0, y0, r0 = pts[i]
        x1, y1, r1 = pts[i + 1]
        draw_capsule(dbuf, s, s, x0, y0, x1, y1, (r0 + r1) * 0.5, (255, 241, 242, 255))
    write_png(os.path.join(ICONS_DIR, "debian.png"), s, s, dbuf)


def main():
    generate_background()
    # Menu card: 64x64 9-slice, corner=18, radius=16
    save_nine_slice(
        "menu", 64, 18, 16,
        fill_rgba=(13, 21, 38, 225),
        border_rgba=(42, 60, 94, 230),
    )
    # Selected highlight: 64x64 9-slice, corner=14, radius=11, cyan left bar
    save_nine_slice(
        "select", 64, 14, 11,
        fill_rgba=(30, 64, 175, 120),
        border_rgba=(56, 189, 248, 225),
        left_accent=(56, 189, 248, 255),
    )
    generate_progress_bars()
    generate_icons()
    print("Dark Cinema GRUB2 theme assets generated successfully in", THEME_DIR)


if __name__ == "__main__":
    main()
