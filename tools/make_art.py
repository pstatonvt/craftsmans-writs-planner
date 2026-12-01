"""Draw Craftsman's Writs Planner's logo, banner and in-game icon.

Emblem: a parchment writ with an orange route joining three stops (one trip, several writs).

Needs Pillow and the wow-addon skill's make_brand_assets.py.
Run: python tools/make_art.py
"""
import os
import sys

sys.path.insert(0, os.path.expanduser("~/.claude/skills/wow-addon/scripts"))
import make_brand_assets as mba  # noqa: E402
from PIL import Image, ImageChops, ImageDraw, ImageFilter  # noqa: E402

REPO = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")


def mask(size, draw):
    m = Image.new("L", size, 0)
    draw(ImageDraw.Draw(m))
    return m


def paint(img, m, color):
    layer = Image.new("RGBA", img.size, color)
    layer.putalpha(m)
    img.alpha_composite(layer)


def emblem(img, title):
    W = img.size[0]
    # Sheet with a roll at the top and bottom
    x0, y0, x1, y1 = W * 0.22, W * 0.18, W * 0.78, W * 0.82
    roll = W * 0.06
    sheet = mask(img.size, lambda d: d.rectangle((x0, y0 + roll * 0.5, x1, y1 - roll * 0.5), fill=255))
    rolls = mask(img.size, lambda d: (
        d.rounded_rectangle((x0 - W * 0.04, y0 - roll * 0.5, x1 + W * 0.04, y0 + roll * 1.1), radius=roll * 0.8, fill=255),
        d.rounded_rectangle((x0 - W * 0.04, y1 - roll * 1.1, x1 + W * 0.04, y1 + roll * 0.5), radius=roll * 0.8, fill=255)))
    shape = ImageChops.lighter(sheet, rolls)
    glow = shape.filter(ImageFilter.GaussianBlur(W * 0.035))
    paint(img, glow.point(lambda v: int(v * 0.45)), (255, 140, 30, 255))
    outline = shape.filter(ImageFilter.MaxFilter(int(W * 0.022) | 1))
    paint(img, outline, (16, 17, 22, 255))
    img.paste(mba.vgradient(img.size, (246, 230, 196), (214, 186, 136)), (0, 0), shape)
    paint(img, rolls, (0, 0, 0, 0))
    img.paste(mba.vgradient(img.size, (226, 204, 160), (176, 146, 98)), (0, 0), rolls)
    # Roll shadows where the sheet meets them
    shade = mask(img.size, lambda d: (
        d.rectangle((x0, y0 + roll * 1.1, x1, y0 + roll * 1.5), fill=70),
        d.rectangle((x0, y1 - roll * 1.5, x1, y1 - roll * 1.1), fill=70)))
    paint(img, ImageChops.multiply(shade, sheet), (90, 60, 20, 255))

    # Route: three stops joined by a thick orange path
    stops = [(W * 0.36, W * 0.66), (W * 0.62, W * 0.55), (W * 0.42, W * 0.36)]
    path = mask(img.size, lambda d: d.line(stops, fill=255, width=int(W * 0.045), joint="curve"))
    path_outline = path.filter(ImageFilter.MaxFilter(int(W * 0.018) | 1))
    paint(img, path_outline, (60, 32, 8, 255))
    img.paste(mba.vgradient(img.size, mba.ACCENT_TOP, mba.ACCENT_BOTTOM), (0, 0), path)
    r = W * 0.062
    for i, (cx, cy) in enumerate(stops):
        ring = mask(img.size, lambda d: d.ellipse((cx - r - W * 0.02, cy - r - W * 0.02, cx + r + W * 0.02, cy + r + W * 0.02), fill=255))
        paint(img, ring, (24, 22, 26, 255))
        dot = mask(img.size, lambda d: d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=255))
        color = ((255, 226, 120), (210, 120, 10)) if i == len(stops) - 1 else (mba.ACCENT_TOP, mba.ACCENT_BOTTOM)
        img.paste(mba.vgradient(img.size, *color), (0, 0), dot)


mba.draw_emblem = emblem

if __name__ == "__main__":
    os.makedirs(os.path.join(REPO, "media"), exist_ok=True)
    os.makedirs(os.path.join(REPO, "assets"), exist_ok=True)
    logo = mba.make_logo("Craftsman's Writs Planner")
    logo.save(os.path.join(REPO, "assets", "logo.png"))
    logo.resize((64, 64), Image.LANCZOS).save(os.path.join(REPO, "media", "icon.tga"))
    mba.make_banner(logo, "Craftsman's Writs Planner", "Batch your writs: one continent, one trip.", "Writs").save(
        os.path.join(REPO, "assets", "banner.png"))
    preview = os.environ.get("ART_PREVIEW", REPO)
    logo.resize((64, 64), Image.LANCZOS).resize((256, 256), Image.NEAREST).save(os.path.join(preview, "icon_preview.png"))
    print("ok")
