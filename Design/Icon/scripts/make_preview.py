#!/usr/bin/env python3
"""Compose Design/Icon/preview.png from the raster assets shipped in AppIcon.appiconset.

The board shows the 1024 px master in a dark hero panel, a Dock-style shelf,
the native size ladder and nearest-neighbour enlargements of the 16/32/64 px
rasters. Requires Pillow and the system fonts SF Pro (SFNS.ttf) and New York.

Run directly or through build_assets.py.
"""

from __future__ import annotations

import math
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[1]
REPO = ROOT.parents[1]
APPICON = REPO / "macos" / "Chim" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset"
OUT = ROOT / "preview.png"

SF_PATH = "/System/Library/Fonts/SFNS.ttf"
NY_PATH = "/System/Library/Fonts/NewYork.ttf"

W, H = 1800, 1180
MARGIN = 48

INK = (17, 33, 38)
INK_SOFT = (82, 97, 98)
PAPER = (236, 233, 226)
CARD_LIGHT = (250, 248, 243)
CARD_STROKE = (218, 213, 203)
GOLD_TEXT = (246, 202, 124)
MUTED_ON_DARK = (158, 186, 188)


# --------------------------------------------------------------------------- helpers
def sf(size: int, weight: str = "Regular") -> ImageFont.FreeTypeFont:
    font = ImageFont.truetype(SF_PATH, size)
    font.set_variation_by_name(weight)
    return font


def ny(size: int, weight: str = "Semibold") -> ImageFont.FreeTypeFont:
    font = ImageFont.truetype(NY_PATH, size)
    font.set_variation_by_name(weight)
    return font


def rgba(hex_color: str, alpha: int = 255) -> tuple[int, int, int, int]:
    value = hex_color.lstrip("#")
    return (int(value[0:2], 16), int(value[2:4], 16), int(value[4:6], 16), alpha)


def lerp(a: float, b: float, t: float) -> float:
    return a + (b - a) * t


def gradient_image(size: tuple[int, int], top_left: str, bottom_right: str,
                   mid: tuple[str, float] | None = None) -> Image.Image:
    """Linear RGB gradient running from the top-left to the bottom-right corner."""
    w, h = size
    c0 = rgba(top_left)
    c2 = rgba(bottom_right)
    c1 = rgba(mid[0]) if mid else None
    mid_t = mid[1] if mid else 0.5
    pixels = bytearray(w * h * 4)
    row_span = (w - 1) + (h - 1)
    for y in range(h):
        for x in range(w):
            t = (x + y) / row_span
            if c1 and t <= mid_t:
                u = t / mid_t
                r = lerp(c0[0], c1[0], u)
                g = lerp(c0[1], c1[1], u)
                b = lerp(c0[2], c1[2], u)
            elif c1:
                u = (t - mid_t) / (1 - mid_t)
                r = lerp(c1[0], c2[0], u)
                g = lerp(c1[1], c2[1], u)
                b = lerp(c1[2], c2[2], u)
            else:
                r = lerp(c0[0], c2[0], t)
                g = lerp(c0[1], c2[1], t)
                b = lerp(c0[2], c2[2], t)
            i = (y * w + x) * 4
            pixels[i] = int(r)
            pixels[i + 1] = int(g)
            pixels[i + 2] = int(b)
            pixels[i + 3] = 255
    return Image.frombytes("RGBA", size, bytes(pixels))


def rounded_mask(size: tuple[int, int], radius: int) -> Image.Image:
    mask = Image.new("L", size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, size[0] - 1, size[1] - 1], radius=radius, fill=255)
    return mask


def paste_rounded(canvas: Image.Image, layer: Image.Image, pos: tuple[int, int], radius: int) -> None:
    """Alpha-composite layer onto canvas with its corners rounded."""
    layer = layer.copy()
    alpha = ImageChops.multiply(layer.getchannel("A"), rounded_mask(layer.size, radius))
    layer.putalpha(alpha)
    canvas.alpha_composite(layer, dest=pos)


def add_rounded_shadow(canvas: Image.Image, box: tuple[int, int, int, int], radius: int,
                       blur: int = 18, offset: tuple[int, int] = (0, 10),
                       opacity: int = 34) -> None:
    x0, y0, x1, y1 = box
    pad = blur * 3
    sh = Image.new("RGBA", (x1 - x0 + 2 * pad, y1 - y0 + 2 * pad), (0, 0, 0, 0))
    d = ImageDraw.Draw(sh)
    d.rounded_rectangle([pad, pad, pad + (x1 - x0), pad + (y1 - y0)], radius=radius,
                        fill=(24, 34, 38, opacity))
    sh = sh.filter(ImageFilter.GaussianBlur(blur))
    canvas.alpha_composite(sh, dest=(x0 - pad + offset[0], y0 - pad + offset[1]))


def draw_tracked(draw: ImageDraw.ImageDraw, pos: tuple[float, float], text: str,
                 font: ImageFont.FreeTypeFont, fill: tuple, tracking: float = 0.0,
                 anchor: str = "la") -> None:
    """Draw text with letter-spacing. anchor supports 'la' (left) and 'ra' (right)."""
    widths = [draw.textlength(ch, font=font) for ch in text]
    total = sum(widths) + tracking * max(0, len(text) - 1)
    x, y = pos
    if anchor == "ra":
        x -= total
    for ch, w in zip(text, widths):
        draw.text((x, y), ch, font=font, fill=fill)
        x += w + tracking


def load_icon(name: str) -> Image.Image:
    return Image.open(APPICON / name).convert("RGBA")


def radial_glow(canvas: Image.Image, cx: int, cy: int, radius: int, color: tuple[int, int, int],
                strength: float) -> None:
    """Soft additive-looking colour bloom composited with alpha falloff."""
    glow = Image.new("RGBA", (radius * 2, radius * 2), (0, 0, 0, 0))
    px = glow.load()
    for y in range(radius * 2):
        for x in range(radius * 2):
            d = math.hypot(x - radius, y - radius) / radius
            if d < 1:
                a = int(255 * strength * (1 - d) ** 2.2)
                px[x, y] = (color[0], color[1], color[2], a)
    canvas.alpha_composite(glow, dest=(cx - radius, cy - radius))


# --------------------------------------------------------------------------- boards
def hero_panel(canvas: Image.Image) -> None:
    x0, y0, w, h = MARGIN, MARGIN, 840, 1084
    x1, y1 = x0 + w, y0 + h
    add_rounded_shadow(canvas, (x0, y0, x1, y1), 40, blur=22, offset=(0, 14), opacity=44)

    panel = gradient_image((w, h), "#1B5A66", "#04141C", mid=("#0C3743", 0.55))
    radial_glow(panel, int(w * 0.5), 360, 430, (255, 224, 158), 0.20)
    radial_glow(panel, int(w * 0.78), 120, 360, (104, 224, 207), 0.15)
    # faint chime arcs echoing the mark behind the icon
    arcs = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    ad = ImageDraw.Draw(arcs)
    for radius, alpha in ((344, 52), (404, 34), (464, 22)):
        ad.arc([420 - radius, 372 - radius, 420 + radius, 372 + radius],
               start=205, end=335, fill=(255, 226, 166, alpha), width=3)
    panel = Image.alpha_composite(panel, arcs)
    paste_rounded(canvas, panel, (x0, y0), 40)

    # top label
    d = ImageDraw.Draw(canvas)
    draw_tracked(d, (x0 + 64, y0 + 36), "CHIM  /  APPLICATION ICON", sf(17, "Semibold"),
                 (151, 196, 193, 255), tracking=2.4)

    # icon
    icon = load_icon("icon_512x512@2x.png").resize((560, 560), Image.LANCZOS)
    canvas.alpha_composite(icon, dest=(x0 + (w - 560) // 2, y0 + 64))

    # wordmark
    d = ImageDraw.Draw(canvas)
    d.text((x0 + 64, y0 + 670), "Chim", font=ny(112, "Semibold"), fill=(249, 245, 234, 255))
    d.text((x0 + 68, y0 + 816), "Vesper Bell  ·  application icon", font=sf(28, "Medium"),
           fill=(*GOLD_TEXT, 255))

    body = sf(24, "Regular")
    body_fill = (192, 215, 212, 255)
    d.text((x0 + 68, y0 + 876), "A porcelain library bell with a gilded open-book inlay,", font=body, fill=body_fill)
    d.text((x0 + 68, y0 + 912), "a gold clapper bead and three chime arcs.", font=body, fill=body_fill)

    # rule
    d.line([(x0 + 68, y0 + 982), (x1 - 64, y0 + 982)], fill=(255, 255, 255, 40), width=2)

    # palette
    palette = [
        ("#1E6D79", "TIDE"),
        ("#0D3F4C", "DEEP"),
        ("#F4E3C5", "PORCELAIN"),
        ("#F2B454", "GILT"),
        ("#E99E35", "CLAPPER"),
    ]
    chip_y = y0 + 1020
    for i, (hex_value, label) in enumerate(palette):
        cx = x0 + 84 + i * 132
        d.ellipse([cx - 17, chip_y - 17, cx + 17, chip_y + 17], fill=rgba(hex_value), outline=(255, 255, 255, 70), width=2)
        d.text((cx + 26, chip_y - 17), label, font=sf(13, "Semibold"), fill=(206, 226, 222, 230))
        d.text((cx + 26, chip_y + 1), hex_value, font=sf(15, "Regular"), fill=(139, 174, 176, 235))


def dock_panel(canvas: Image.Image) -> None:
    x0, y0, w, h = 912, 48, 840, 252
    x1, y1 = x0 + w, y0 + h
    add_rounded_shadow(canvas, (x0, y0, x1, y1), 32, blur=18, offset=(0, 8), opacity=34)

    panel = gradient_image((w, h), "#274766", "#111F32", mid=("#1B3552", 0.55))
    radial_glow(panel, 180, 260, 330, (112, 178, 214), 0.22)
    radial_glow(panel, 700, 30, 300, (150, 150, 214), 0.16)
    paste_rounded(canvas, panel, (x0, y0), 32)

    d = ImageDraw.Draw(canvas)
    d.text((x0 + 34, y0 + 22), "In the Dock", font=sf(25, "Semibold"), fill=(249, 247, 240, 255))
    draw_tracked(d, (x1 - 34, y0 + 31), "128 PX AND 64 PX ON A FROSTED SHELF", sf(14, "Semibold"),
                 (170, 194, 216, 220), tracking=1.6, anchor="ra")

    # frosted shelf with soft drop shadow
    sx0, sy0, sw, sh = x0 + 24, y0 + 80, w - 48, 146
    shelf_shadow = Image.new("RGBA", (sw + 80, sh + 80), (0, 0, 0, 0))
    ImageDraw.Draw(shelf_shadow).rounded_rectangle([40, 40, 40 + sw, 40 + sh], radius=30, fill=(4, 10, 18, 100))
    shelf_shadow = shelf_shadow.filter(ImageFilter.GaussianBlur(14))
    canvas.alpha_composite(shelf_shadow, dest=(sx0 - 40, sy0 - 32))

    shelf = Image.new("RGBA", (sw, sh), (0, 0, 0, 0))
    mask = rounded_mask((sw, sh), 30)
    fill = gradient_image((sw, sh), "#EAF2FB", "#9EB4CC")
    fill.putalpha(255)
    wash = Image.new("RGBA", (sw, sh), (236, 244, 252, 58))
    shelf = Image.alpha_composite(fill, wash)
    shelf.putalpha(mask.point(lambda v: int(v * 0.30)))
    canvas.alpha_composite(shelf, dest=(sx0, sy0))
    d = ImageDraw.Draw(canvas)
    d.rounded_rectangle([sx0, sy0, sx0 + sw - 1, sy0 + sh - 1], radius=30, outline=(255, 255, 255, 78), width=2)
    d.line([(sx0 + 30, sy0 + 2), (sx0 + sw - 30, sy0 + 2)], fill=(255, 255, 255, 92), width=2)

    # icons on the shelf
    icon128 = load_icon("icon_128x128.png")
    icon64 = load_icon("icon_32x32@2x.png")
    group_w = 128 + 46 + 2 + 46 + 64
    gx = x0 + (w - group_w) // 2
    base_y = sy0 + sh - 12
    canvas.alpha_composite(icon128, dest=(gx, base_y - 128))
    divider_x = gx + 128 + 46
    d.line([(divider_x, sy0 + 28), (divider_x, sy0 + sh - 28)], fill=(255, 255, 255, 46), width=2)
    canvas.alpha_composite(icon64, dest=(divider_x + 48, base_y - 64))
    # running-app indicator
    dot_cx = gx + 64
    d.ellipse([dot_cx - 3, sy0 + sh - 9, dot_cx + 3, sy0 + sh - 3], fill=(240, 246, 252, 215))


def sizes_panel(canvas: Image.Image) -> None:
    x0, y0, w, h = 912, 322, 840, 398
    x1, y1 = x0 + w, y0 + h
    add_rounded_shadow(canvas, (x0, y0, x1, y1), 32, blur=18, offset=(0, 8), opacity=30)
    panel = Image.new("RGBA", (w, h), (*CARD_LIGHT, 255))
    paste_rounded(canvas, panel, (x0, y0), 32)
    d = ImageDraw.Draw(canvas)
    d.rounded_rectangle([x0, y0, x1 - 1, y1 - 1], radius=32, outline=(*CARD_STROKE, 255), width=2)

    d.text((x0 + 34, y0 + 22), "Native sizes", font=sf(25, "Semibold"), fill=(*INK, 255))
    draw_tracked(d, (x1 - 34, y0 + 31), "AS SHIPPED IN APPICON.APPICONSET", sf(14, "Semibold"),
                 (110, 121, 119, 255), tracking=1.6, anchor="ra")

    items = [(256, "icon_128x128@2x.png", "256 px"),
             (128, "icon_128x128.png", "128 px"),
             (64, "icon_32x32@2x.png", "64 px"),
             (32, "icon_16x16@2x.png", "32 px"),
             (16, "icon_16x16.png", "16 px")]
    gap = 40
    total = sum(s for s, _, _ in items) + gap * (len(items) - 1)
    x = x0 + (w - total) // 2
    center_y = y0 + 212
    label_font = sf(17, "Medium")
    for size, filename, label in items:
        icon = load_icon(filename)
        if icon.size != (size, size):
            raise SystemExit(f"{filename}: expected {size}px, found {icon.size}")
        canvas.alpha_composite(icon, dest=(x, center_y - size // 2))
        tw = d.textlength(label, font=label_font)
        d.text((x + size / 2 - tw / 2, y0 + 344), label, font=label_font, fill=(*INK_SOFT, 255))
        x += size + gap


def detail_panel(canvas: Image.Image) -> None:
    x0, y0, w, h = 912, 742, 840, 390
    x1, y1 = x0 + w, y0 + h
    add_rounded_shadow(canvas, (x0, y0, x1, y1), 32, blur=20, offset=(0, 10), opacity=44)
    panel = gradient_image((w, h), "#142930", "#0B171C", mid=("#102228", 0.5))
    paste_rounded(canvas, panel, (x0, y0), 32)

    d = ImageDraw.Draw(canvas)
    d.text((x0 + 34, y0 + 22), "Pixel detail", font=sf(25, "Semibold"), fill=(246, 243, 234, 255))
    draw_tracked(d, (x1 - 34, y0 + 31), "NEAREST-NEIGHBOUR ENLARGEMENT", sf(14, "Semibold"),
                 (151, 180, 182, 255), tracking=1.6, anchor="ra")

    tiles = [
        ("icon_16x16.png", 16, 10, "16 px  ·  ×10"),
        ("icon_16x16@2x.png", 32, 5, "32 px  ·  ×5"),
        ("icon_32x32@2x.png", 64, 3, "64 px  ·  ×3"),
    ]
    tile = 224
    gap = 32
    total = tile * 3 + gap * 2
    x = x0 + (w - total) // 2
    ty = y0 + 88
    for filename, size, zoom, caption in tiles:
        icon = load_icon(filename)
        zoomed = icon.resize((size * zoom, size * zoom), Image.NEAREST)
        tile_img = gradient_image((tile, tile), "#0C323C", "#07222B")
        paste_rounded(canvas, tile_img, (x, ty), 26)
        canvas.alpha_composite(zoomed, dest=(x + (tile - zoomed.width) // 2, ty + (tile - zoomed.height) // 2))
        d.rounded_rectangle([x, ty, x + tile - 1, ty + tile - 1], radius=26, outline=(143, 206, 200, 46), width=2)
        tw = d.textlength(caption, font=sf(17, "Medium"))
        d.text((x + tile / 2 - tw / 2, ty + tile + 14), caption, font=sf(17, "Medium"), fill=(*MUTED_ON_DARK, 255))
        x += tile + gap


def build_preview(output: Path = OUT) -> Path:
    if not APPICON.is_dir():
        raise SystemExit(f"Missing appiconset at {APPICON}; run build_assets.py first.")
    canvas = Image.new("RGBA", (W, H), (*PAPER, 255))
    # warm paper tone with a hint of vignette
    draw_bg = ImageDraw.Draw(canvas)
    draw_bg.ellipse([-400, -500, 1400, 1000], fill=(243, 240, 233, 90))
    hero_panel(canvas)
    dock_panel(canvas)
    sizes_panel(canvas)
    detail_panel(canvas)

    # gentle deterministic grain over the paper backdrop only (icons are already composited;
    # keep amplitude low so type stays crisp)
    import random

    rng = random.Random(7)
    px = canvas.load()
    for _ in range(52000):
        x = rng.randrange(W)
        y = rng.randrange(H)
        r, g, b, a = px[x, y]
        delta = rng.choice((-3, -2, -1, 1, 2, 3))
        px[x, y] = (max(0, min(255, r + delta)), max(0, min(255, g + delta)), max(0, min(255, b + delta)), a)

    output.parent.mkdir(parents=True, exist_ok=True)
    canvas.convert("RGB").save(output, "PNG", optimize=True)
    print(f"preview  {output}  ({W}×{H})")
    return output


if __name__ == "__main__":
    build_preview()
