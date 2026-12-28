#!/usr/bin/env python3
"""Single-source MuseGhost icon & artwork generator.

Generates:
  - Tools/museghost-icon.svg (canonical vector source)
  - iOS/App/Assets.xcassets/AppIcon.appiconset/{Icon,Icon-Dark,Icon-Tinted}.png + Contents.json
  - iOS/App/Assets.xcassets/LaunchMark.imageset/Art@{1,2,3}x.png + Contents.json
  - iOS/App/Assets.xcassets/LaunchInk.colorset/Contents.json
  - iOS/Controls/Assets.xcassets/Ghost.symbolset/{Ghost.svg,Contents.json}
  - macOS/App/Assets.xcassets/AppIcon.appiconset/icon_*.png + Contents.json
  - macOS/App/Assets.xcassets/AccentColor.colorset/Contents.json
  - macOS/App/Assets.xcassets/MenuBarGhost.imageset/Ghost@{1,2}x.png + Contents.json

All artwork is original to MuseGhost (Apache-2.0). No upstream artwork,
no Apple/Meta/OpenAI logos.
"""

from __future__ import annotations

import json
import math
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter

REPO = Path(__file__).resolve().parent.parent

# Canonical MuseGhost palette
BG_TOP = (44, 30, 102)       # #2C1E66 twilight indigo
BG_MID = (26, 19, 64)        # #1A1340 deep midnight indigo
BG_BOT = (13, 10, 34)        # #0D0A22 near-black indigo
GLOW_COLOR = (106, 82, 232)  # #6A52E8 soft violet aura
GHOST_WHITE = (255, 255, 255)
EYE_INK = (24, 18, 56)       # #181238
ACCENT_HEX = (75, 52, 199)   # #4B34C7
LAUNCH_BG = (0.953, 0.945, 0.980)  # #F3F1FA matching FlightPalette.ground

# Canonical ghost outline cubic Bezier segments in normalized [0, 1] x [0, 1] space.
# Matches SwiftUI GhostMark shape exactly.
# Starts at left shoulder (0.225, 0.440) and traces clockwise.
GHOST_START = (0.225, 0.440)
GHOST_BEZIERS = [
    # Left dome up to crown (0.500, 0.160)
    ((0.225, 0.285), (0.348, 0.160), (0.500, 0.160)),
    # Right dome down to right shoulder (0.775, 0.440)
    ((0.652, 0.160), (0.775, 0.285), (0.775, 0.440)),
    # Right side flowing gently down to right hem
    ((0.775, 0.560), (0.785, 0.665), (0.785, 0.745)),
    # Right scallop rounding under to right-center valley
    ((0.785, 0.820), (0.742, 0.848), (0.692, 0.842)),
    ((0.652, 0.837), (0.625, 0.790), (0.595, 0.790)),
    # Center scallop
    ((0.565, 0.790), (0.542, 0.848), (0.500, 0.848)),
    ((0.458, 0.848), (0.435, 0.790), (0.405, 0.790)),
    # Left scallop rounding up to left hem
    ((0.375, 0.790), (0.348, 0.837), (0.308, 0.842)),
    ((0.258, 0.848), (0.215, 0.820), (0.215, 0.745)),
    # Left side flowing back up to left shoulder
    ((0.215, 0.665), (0.225, 0.560), (0.225, 0.440)),
]

# Eyes: (cx, cy, rx, ry) in normalized [0, 1] space
GHOST_EYES = [
    (0.405, 0.450, 0.044, 0.064),
    (0.595, 0.450, 0.044, 0.064),
]


def sample_cubic(p0, p1, p2, p3, steps=48):
    pts = []
    for i in range(1, steps + 1):
        t = i / steps
        mt = 1.0 - t
        x = (mt**3) * p0[0] + 3 * (mt**2) * t * p1[0] + 3 * mt * (t**2) * p2[0] + (t**3) * p3[0]
        y = (mt**3) * p0[1] + 3 * (mt**2) * t * p1[1] + 3 * mt * (t**2) * p2[1] + (t**3) * p3[1]
        pts.append((x, y))
    return pts


def ghost_polygon(size: float, scale: float = 1.0, ox: float = 0.0, oy: float = 0.0, steps: int = 48):
    raw = [GHOST_START]
    cur = GHOST_START
    for c1, c2, end in GHOST_BEZIERS:
        raw.extend(sample_cubic(cur, c1, c2, end, steps=steps))
        cur = end
    cx, cy = 0.5, 0.5
    return [
        ((cx + (x - cx) * scale + ox) * size, (cy + (y - cy) * scale + oy) * size)
        for x, y in raw
    ]


def ghost_eye_boxes(size: float, scale: float = 1.0, ox: float = 0.0, oy: float = 0.0):
    cx, cy = 0.5, 0.5
    boxes = []
    for ex, ey, rx, ry in GHOST_EYES:
        x = (cx + (ex - cx) * scale + ox) * size
        y = (cy + (ey - cy) * scale + oy) * size
        r_x = rx * scale * size
        r_y = ry * scale * size
        boxes.append((x - r_x, y - r_y, x + r_x, y + r_y))
    return boxes


def make_background(size: int, dark_mode: bool = False) -> Image.Image:
    """Create a rich midnight indigo/violet gradient with a soft central aura."""
    # Render gradient at 256x256 and smoothly upscale for speed + zero banding
    g_size = min(size, 256)
    img = Image.new("RGB", (g_size, g_size))
    px = img.load()
    top = (24, 17, 56) if dark_mode else BG_TOP
    mid = (14, 10, 36) if dark_mode else BG_MID
    bot = (7, 5, 20) if dark_mode else BG_BOT
    glow = (92, 72, 224) if dark_mode else GLOW_COLOR
    glow_strength = 0.28 if dark_mode else 0.34

    for y in range(g_size):
        ny = y / max(1, g_size - 1)
        for x in range(g_size):
            nx = x / max(1, g_size - 1)
            # Diagonal gradient top-left -> bottom-right
            t = 0.35 * nx + 0.65 * ny
            if t < 0.5:
                u = t * 2.0
                r = top[0] + (mid[0] - top[0]) * u
                g = top[1] + (mid[1] - top[1]) * u
                b = top[2] + (mid[2] - top[2]) * u
            else:
                u = (t - 0.5) * 2.0
                r = mid[0] + (bot[0] - mid[0]) * u
                g = mid[1] + (bot[1] - mid[1]) * u
                b = mid[2] + (bot[2] - mid[2]) * u

            # Soft violet radial glow behind the ghost
            dx = (nx - 0.50) / 0.42
            dy = (ny - 0.46) / 0.42
            d2 = dx * dx + dy * dy
            if d2 < 2.2:
                w = math.exp(-d2 * 1.45) * glow_strength
                r = r * (1 - w) + glow[0] * w
                g = g * (1 - w) + glow[1] * w
                b = b * (1 - w) + glow[2] * w

            px[x, y] = (
                max(0, min(255, int(round(r)))),
                max(0, min(255, int(round(g)))),
                max(0, min(255, int(round(b)))),
            )

    if g_size != size:
        img = img.resize((size, size), Image.Resampling.BICUBIC)
    return img


def render_ghost_mask(size: int, scale: float = 1.0, oy: float = 0.0, ss: int = 4) -> Image.Image:
    """Render an antialiased alpha mask of the ghost with transparent eye cutouts."""
    hi = size * ss
    mask = Image.new("L", (hi, hi), 0)
    draw = ImageDraw.Draw(mask)
    poly = ghost_polygon(hi, scale=scale, oy=oy)
    draw.polygon(poly, fill=255)
    for box in ghost_eye_boxes(hi, scale=scale, oy=oy):
        draw.ellipse(box, fill=0)
    return mask.resize((size, size), Image.Resampling.LANCZOS)


def render_ghost_body_mask(size: int, scale: float = 1.0, oy: float = 0.0, ss: int = 4) -> Image.Image:
    """Render an antialiased alpha mask of the solid ghost body (without eyes)."""
    hi = size * ss
    mask = Image.new("L", (hi, hi), 0)
    draw = ImageDraw.Draw(mask)
    draw.polygon(ghost_polygon(hi, scale=scale, oy=oy), fill=255)
    return mask.resize((size, size), Image.Resampling.LANCZOS)


def render_ios_icon(size: int = 1024, variant: str = "default") -> Image.Image:
    """Render iOS AppIcon (1024x1024): default (RGB), dark (RGB), or tinted (RGBA grayscale)."""
    if variant == "tinted":
        # Grayscale white ghost on transparent background for iOS tinted home screen
        canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        mask = render_ghost_mask(size, scale=1.06, oy=0.0, ss=4)
        white = Image.new("RGBA", (size, size), (255, 255, 255, 255))
        canvas.paste(white, (0, 0), mask)
        return canvas

    dark = variant == "dark"
    bg = make_background(size, dark_mode=dark).convert("RGBA")

    # Subtle outer ethereal halo around the ghost
    body_mask = render_ghost_body_mask(size, scale=1.04, oy=0.0, ss=2)
    halo = Image.new("RGBA", (size, size), (150, 134, 255, 90 if dark else 75))
    halo_layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    halo_layer.paste(halo, (0, 0), body_mask)
    halo_layer = halo_layer.filter(ImageFilter.GaussianBlur(radius=size * 0.032))
    bg = Image.alpha_composite(bg, halo_layer)

    # Crisp white sheet ghost with deep indigo eyes
    ghost_mask = render_ghost_mask(size, scale=1.04, oy=0.0, ss=4)
    # Fill body first with subtle eye backing so eyes are crisp dark indigo
    body_solid = render_ghost_body_mask(size, scale=1.04, oy=0.0, ss=4)
    eye_backing = Image.new("RGBA", (size, size), (*EYE_INK, 255))
    bg.paste(eye_backing, (0, 0), body_solid)

    ghost_color = (244, 242, 255, 255) if dark else (255, 255, 255, 255)
    ghost_fill = Image.new("RGBA", (size, size), ghost_color)
    bg.paste(ghost_fill, (0, 0), ghost_mask)

    return bg.convert("RGB")


def squircle_mask(size: int, inset_ratio: float = 0.09765625, radius_ratio: float = 0.225, ss: int = 4) -> Image.Image:
    """macOS Big Sur+ / Sequoia squircle icon mask (~824x824 centered on 1024x1024)."""
    hi = size * ss
    pad = int(round(hi * inset_ratio))
    rect = (pad, pad, hi - pad, hi - pad)
    side = rect[2] - rect[0]
    radius = int(round(side * radius_ratio))
    m = Image.new("L", (hi, hi), 0)
    draw = ImageDraw.Draw(m)
    draw.rounded_rectangle(rect, radius=radius, fill=255)
    return m.resize((size, size), Image.Resampling.LANCZOS)


def render_macos_icon(size: int) -> Image.Image:
    """Render a macOS icon with HIG-compliant rounded tile, soft shadow, and white ghost."""
    base_size = 1024
    tile = render_ios_icon(base_size, variant="default").convert("RGBA")
    # Slightly larger ghost inside the squircle for crispness at 16x16 and 32x32
    bg = make_background(base_size, dark_mode=False).convert("RGBA")
    body_solid = render_ghost_body_mask(base_size, scale=0.88, oy=0.0, ss=4)
    halo = Image.new("RGBA", (base_size, base_size), (150, 134, 255, 80))
    halo_layer = Image.new("RGBA", (base_size, base_size), (0, 0, 0, 0))
    halo_layer.paste(halo, (0, 0), body_solid)
    halo_layer = halo_layer.filter(ImageFilter.GaussianBlur(radius=base_size * 0.028))
    bg = Image.alpha_composite(bg, halo_layer)
    bg.paste(Image.new("RGBA", (base_size, base_size), (*EYE_INK, 255)), (0, 0), body_solid)
    ghost_mask = render_ghost_mask(base_size, scale=0.88, oy=0.0, ss=4)
    bg.paste(Image.new("RGBA", (base_size, base_size), (255, 255, 255, 255)), (0, 0), ghost_mask)
    tile = bg

    mask = squircle_mask(base_size)
    canvas = Image.new("RGBA", (base_size, base_size), (0, 0, 0, 0))

    # Subtle HIG drop shadow behind the tile
    shadow = Image.new("RGBA", (base_size, base_size), (0, 0, 0, 0))
    shadow.paste(Image.new("RGBA", (base_size, base_size), (10, 6, 28, 72)), (0, 16), mask)
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=18))
    canvas = Image.alpha_composite(canvas, shadow)

    # Paste squircle tile
    clipped = Image.new("RGBA", (base_size, base_size), (0, 0, 0, 0))
    clipped.paste(tile, (0, 0), mask)

    # Subtle 1px-equivalent specular inner rim
    rim = Image.new("RGBA", (base_size, base_size), (255, 255, 255, 34))
    inner = squircle_mask(base_size, inset_ratio=0.1005, radius_ratio=0.223, ss=2)
    rim_mask = Image.new("L", (base_size, base_size), 0)
    m_px, i_px, r_px = mask.load(), inner.load(), rim_mask.load()
    for y in range(base_size):
        for x in range(base_size):
            r_px[x, y] = max(0, m_px[x, y] - i_px[x, y])
    rim_layer = Image.new("RGBA", (base_size, base_size), (0, 0, 0, 0))
    rim_layer.paste(rim, (0, 0), rim_mask)

    canvas = Image.alpha_composite(canvas, clipped)
    canvas = Image.alpha_composite(canvas, rim_layer)

    if size != base_size:
        return canvas.resize((size, size), Image.Resampling.LANCZOS)
    return canvas


def render_launch_mark(size: int) -> Image.Image:
    """Render LaunchMark.imageset: deep indigo rounded badge with white ghost."""
    base = 512
    tile = render_ios_icon(base, variant="default").convert("RGBA")
    mask = squircle_mask(base, inset_ratio=0.05, radius_ratio=0.26, ss=4)
    out = Image.new("RGBA", (base, base), (0, 0, 0, 0))
    out.paste(tile, (0, 0), mask)
    return out.resize((size, size), Image.Resampling.LANCZOS)


def render_menubar_template(size: int) -> Image.Image:
    """Render crisp monochrome black template ghost for macOS MenuBarExtra."""
    # Use slightly bolder eyes at tiny menu-bar sizes so they stay legible at 18pt
    hi = size * 8
    mask = Image.new("L", (hi, hi), 0)
    draw = ImageDraw.Draw(mask)
    draw.polygon(ghost_polygon(hi, scale=1.18, oy=0.0), fill=255)
    cx, cy = 0.5, 0.5
    scale = 1.18
    for ex, ey, rx, ry in GHOST_EYES:
        x = (cx + (ex - cx) * scale) * hi
        y = (cy + (ey - cy) * scale) * hi
        r_x = rx * 1.18 * scale * hi
        r_y = ry * 1.12 * scale * hi
        draw.ellipse((x - r_x, y - r_y, x + r_x, y + r_y), fill=0)
    alpha = mask.resize((size, size), Image.Resampling.LANCZOS)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.paste(Image.new("RGBA", (size, size), (0, 0, 0, 255)), (0, 0), alpha)
    return out


def svg_path_data(scale: float = 1024.0, tx: float = 0.0, ty: float = 0.0) -> str:
    def pt(p):
        return f"{tx + p[0] * scale:.2f} {ty + p[1] * scale:.2f}"

    parts = [f"M {pt(GHOST_START)}"]
    for c1, c2, end in GHOST_BEZIERS:
        parts.append(f"C {pt(c1)}, {pt(c2)}, {pt(end)}")
    parts.append("Z")
    return " ".join(parts)


def write_canonical_svg(path: Path) -> None:
    outline = svg_path_data(1024.0)
    eyes = "\n".join(
        f'  <ellipse cx="{ex * 1024:.2f}" cy="{ey * 1024:.2f}" rx="{rx * 1024:.2f}" ry="{ry * 1024:.2f}" fill="#181238"/>'
        for ex, ey, rx, ry in GHOST_EYES
    )
    svg = f"""<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="bg" x1="15%" y1="0%" x2="85%" y2="100%">
      <stop offset="0%" stop-color="#2C1E66"/>
      <stop offset="50%" stop-color="#1A1340"/>
      <stop offset="100%" stop-color="#0D0A22"/>
    </linearGradient>
    <radialGradient id="aura" cx="50%" cy="46%" r="44%">
      <stop offset="0%" stop-color="#6A52E8" stop-opacity="0.38"/>
      <stop offset="100%" stop-color="#6A52E8" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="1024" height="1024" fill="url(#bg)"/>
  <rect width="1024" height="1024" fill="url(#aura)"/>
  <path d="{outline}" fill="#FFFFFF"/>
{eyes}
</svg>
"""
    path.write_text(svg, encoding="utf-8")


def write_control_symbol_svg(path: Path) -> None:
    """Write an Apple Symbol Template v3.0 SVG for Control Center & Dynamic Island."""
    # Map normalized ghost [0..1] into the SF Symbol small cap-height box (~96 units tall, centered around y=-36)
    s = 104.0
    tx = -s * 0.5
    ty = -88.0

    def pt(p):
        return f"{tx + p[0] * s:.2f} {ty + p[1] * s:.2f}"

    # Outer ghost clockwise + inner eye ovals counter-clockwise (so even-odd / nonzero fill punches out eyes)
    outer = [f"M {pt(GHOST_START)}"]
    for c1, c2, end in GHOST_BEZIERS:
        outer.append(f"C {pt(c1)}, {pt(c2)}, {pt(end)}")
    outer.append("Z")

    eye_paths = []
    for ex, ey, rx, ry in GHOST_EYES:
        cx = tx + ex * s
        cy = ty + ey * s
        rx_s = rx * s * 1.15
        ry_s = ry * s * 1.10
        # Counter-clockwise oval using 2 arcs (sweep=0)
        eye_paths.append(
            f"M {cx:.2f} {cy - ry_s:.2f} "
            f"A {rx_s:.2f} {ry_s:.2f} 0 1 0 {cx:.2f} {cy + ry_s:.2f} "
            f"A {rx_s:.2f} {ry_s:.2f} 0 1 0 {cx:.2f} {cy - ry_s:.2f} Z"
        )
    d = " ".join(outer + eye_paths)

    svg = f"""<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="3300" height="2200" viewBox="0 0 3300 2200">
  <g id="Notes">
    <text id="template-version" x="40" y="2160">Template v.3.0</text>
  </g>
  <g id="Guides" stroke="#27AAE1" stroke-width="0.5">
    <line id="Baseline-S" x1="263" y1="696" x2="3036" y2="696"/>
    <line id="Capline-S" x1="263" y1="625.54" x2="3036" y2="625.54"/>
    <line id="Baseline-M" x1="263" y1="1126" x2="3036" y2="1126"/>
    <line id="Capline-M" x1="263" y1="1055.54" x2="3036" y2="1055.54"/>
    <line id="Baseline-L" x1="263" y1="1556" x2="3036" y2="1556"/>
    <line id="Capline-L" x1="263" y1="1485.54" x2="3036" y2="1485.54"/>
    <line id="left-margin-Ultralight-S" x1="477" y1="600" x2="477" y2="720"/>
    <line id="right-margin-Ultralight-S" x1="583" y1="600" x2="583" y2="720"/>
    <line id="left-margin-Regular-S" x1="1347" y1="600" x2="1347" y2="720"/>
    <line id="right-margin-Regular-S" x1="1453" y1="600" x2="1453" y2="720"/>
    <line id="left-margin-Black-S" x1="2797" y1="600" x2="2797" y2="720"/>
    <line id="right-margin-Black-S" x1="2903" y1="600" x2="2903" y2="720"/>
  </g>
  <g id="Symbols">
    <g id="Ultralight-S" transform="translate(530 696)">
      <path d="{d}"/>
    </g>
    <g id="Regular-S" transform="translate(1400 696)">
      <path d="{d}"/>
    </g>
    <g id="Black-S" transform="translate(2850 696)">
      <path d="{d}"/>
    </g>
  </g>
</svg>
"""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(svg, encoding="utf-8")


def write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def main() -> None:
    # 1. Canonical SVG
    write_canonical_svg(REPO / "Tools/museghost-icon.svg")

    # 2. iOS AppIcon (universal 1024x1024: default, dark, tinted)
    ios_icon_dir = REPO / "iOS/App/Assets.xcassets/AppIcon.appiconset"
    ios_icon_dir.mkdir(parents=True, exist_ok=True)
    render_ios_icon(1024, "default").save(ios_icon_dir / "Icon.png", optimize=True)
    render_ios_icon(1024, "dark").save(ios_icon_dir / "Icon-Dark.png", optimize=True)
    render_ios_icon(1024, "tinted").save(ios_icon_dir / "Icon-Tinted.png", optimize=True)
    write_json(
        ios_icon_dir / "Contents.json",
        {
            "images": [
                {"filename": "Icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"},
                {
                    "appearances": [{"appearance": "luminosity", "value": "dark"}],
                    "filename": "Icon-Dark.png",
                    "idiom": "universal",
                    "platform": "ios",
                    "size": "1024x1024",
                },
                {
                    "appearances": [{"appearance": "luminosity", "value": "tinted"}],
                    "filename": "Icon-Tinted.png",
                    "idiom": "universal",
                    "platform": "ios",
                    "size": "1024x1024",
                },
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )

    # 3. iOS LaunchMark & LaunchInk
    launch_dir = REPO / "iOS/App/Assets.xcassets/LaunchMark.imageset"
    launch_dir.mkdir(parents=True, exist_ok=True)
    for scale, px in [("1x", 116), ("2x", 232), ("3x", 348)]:
        render_launch_mark(px).save(launch_dir / f"Art@{scale}.png", optimize=True)
    write_json(
        launch_dir / "Contents.json",
        {
            "images": [
                {"filename": "Art@1x.png", "idiom": "universal", "scale": "1x"},
                {"filename": "Art@2x.png", "idiom": "universal", "scale": "2x"},
                {"filename": "Art@3x.png", "idiom": "universal", "scale": "3x"},
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )
    write_json(
        REPO / "iOS/App/Assets.xcassets/LaunchInk.colorset/Contents.json",
        {
            "colors": [
                {
                    "color": {
                        "color-space": "srgb",
                        "components": {
                            "alpha": "1.000",
                            "blue": f"{LAUNCH_BG[2]:.3f}",
                            "green": f"{LAUNCH_BG[1]:.3f}",
                            "red": f"{LAUNCH_BG[0]:.3f}",
                        },
                    },
                    "idiom": "universal",
                }
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )

    # 4. iOS Control Center & Dynamic Island Ghost symbolset
    symbol_dir = REPO / "iOS/Controls/Assets.xcassets/Ghost.symbolset"
    write_control_symbol_svg(symbol_dir / "Ghost.svg")
    write_json(
        symbol_dir / "Contents.json",
        {
            "info": {"author": "xcode", "version": 1},
            "symbols": [{"filename": "Ghost.svg", "idiom": "universal"}],
        },
    )

    # 5. macOS Assets.xcassets (AppIcon all 10 slots, AccentColor, MenuBarGhost)
    mac_assets = REPO / "macOS/App/Assets.xcassets"
    write_json(mac_assets / "Contents.json", {"info": {"author": "xcode", "version": 1}})

    mac_icon_dir = mac_assets / "AppIcon.appiconset"
    mac_icon_dir.mkdir(parents=True, exist_ok=True)
    mac_slots = [
        ("16x16", "1x", 16, "icon_16x16.png"),
        ("16x16", "2x", 32, "icon_16x16@2x.png"),
        ("32x32", "1x", 32, "icon_32x32.png"),
        ("32x32", "2x", 64, "icon_32x32@2x.png"),
        ("128x128", "1x", 128, "icon_128x128.png"),
        ("128x128", "2x", 256, "icon_128x128@2x.png"),
        ("256x256", "1x", 256, "icon_256x256.png"),
        ("256x256", "2x", 512, "icon_256x256@2x.png"),
        ("512x512", "1x", 512, "icon_512x512.png"),
        ("512x512", "2x", 1024, "icon_512x512@2x.png"),
    ]
    mac_images_json = []
    cache: dict[int, Image.Image] = {}
    for pt_size, scale, px, fname in mac_slots:
        if px not in cache:
            cache[px] = render_macos_icon(px)
        cache[px].save(mac_icon_dir / fname, optimize=True)
        mac_images_json.append(
            {"filename": fname, "idiom": "mac", "scale": scale, "size": pt_size}
        )
    write_json(
        mac_icon_dir / "Contents.json",
        {"images": mac_images_json, "info": {"author": "xcode", "version": 1}},
    )

    write_json(
        mac_assets / "AccentColor.colorset/Contents.json",
        {
            "colors": [
                {
                    "color": {
                        "color-space": "srgb",
                        "components": {"alpha": "1.000", "blue": "0.780", "green": "0.204", "red": "0.294"},
                    },
                    "idiom": "universal",
                },
                {
                    "appearances": [{"appearance": "luminosity", "value": "dark"}],
                    "color": {
                        "color-space": "srgb",
                        "components": {"alpha": "1.000", "blue": "1.000", "green": "0.482", "red": "0.545"},
                    },
                    "idiom": "universal",
                },
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )

    menubar_dir = mac_assets / "MenuBarGhost.imageset"
    menubar_dir.mkdir(parents=True, exist_ok=True)
    render_menubar_template(18).save(menubar_dir / "Ghost@1x.png", optimize=True)
    render_menubar_template(36).save(menubar_dir / "Ghost@2x.png", optimize=True)
    write_json(
        menubar_dir / "Contents.json",
        {
            "images": [
                {"filename": "Ghost@1x.png", "idiom": "mac", "scale": "1x"},
                {"filename": "Ghost@2x.png", "idiom": "mac", "scale": "2x"},
            ],
            "info": {"author": "xcode", "version": 1},
            "properties": {"template-rendering-intent": "template"},
        },
    )

    print("Generated MuseGhost SVG, iOS icons/launch/symbol assets, and macOS icon/accent/menubar assets.")


if __name__ == "__main__":
    main()
