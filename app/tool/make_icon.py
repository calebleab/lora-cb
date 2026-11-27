"""Draws the LoRa CB launcher icon: an amber walkie-talkie with radio waves on a dark background.

Writes assets/icon/icon.png (full icon) and assets/icon/icon_foreground.png (adaptive-icon layer,
artwork kept inside the central safe zone). Run: python tool/make_icon.py
"""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

SIZE = 1024
AMBER = (242, 179, 61, 255)
AMBER_DARK = (196, 132, 28, 255)
INK = (21, 18, 12, 255)          # app background colour
SCREEN = (44, 37, 24, 255)
OUT = Path(__file__).resolve().parent.parent / "assets" / "icon"


def draw_radio(img: Image.Image, scale: float, cx: float, cy: float) -> None:
    d = ImageDraw.Draw(img)

    def box(x0, y0, x1, y1):  # coordinates in a 100x100 design grid centred on (cx, cy)
        return [cx + (x0 - 50) * scale, cy + (y0 - 50) * scale, cx + (x1 - 50) * scale, cy + (y1 - 50) * scale]

    # radio waves from the antenna tip
    for r in (13, 22):
        w = int(4.2 * scale)
        d.arc(box(40 - r, 7 - r, 40 + r, 7 + r), start=-50, end=25, fill=AMBER, width=w)    # right side
        d.arc(box(40 - r, 7 - r, 40 + r, 7 + r), start=155, end=230, fill=AMBER, width=w)   # left side
    # antenna
    d.rounded_rectangle(box(37, 6, 43, 34), radius=3 * scale, fill=AMBER)
    d.ellipse(box(35.5, 3, 44.5, 12), fill=AMBER)
    # body
    d.rounded_rectangle(box(30, 30, 70, 96), radius=9 * scale, fill=AMBER)
    # side PTT button
    d.rounded_rectangle(box(26, 44, 31, 62), radius=2 * scale, fill=AMBER_DARK)
    # screen
    d.rounded_rectangle(box(36, 37, 64, 54), radius=3.5 * scale, fill=SCREEN)
    # "signal" bars on the screen
    for j, h in enumerate((4, 7, 10)):
        x = 41 + j * 6
        d.rectangle(box(x, 50 - h, x + 3.5, 50), fill=AMBER)
    # speaker grille
    for k in range(4):
        y = 62 + k * 7
        d.rounded_rectangle(box(37, y, 63, y + 3.4), radius=1.6 * scale, fill=INK)


def soft_glow(img: Image.Image) -> Image.Image:
    glow = Image.new("RGBA", img.size, (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse([SIZE * 0.18, SIZE * 0.18, SIZE * 0.82, SIZE * 0.82], fill=(242, 179, 61, 70))
    return Image.alpha_composite(img, glow.filter(ImageFilter.GaussianBlur(SIZE * 0.08)))


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)

    # Full icon (legacy launchers / Play-style square): dark rounded square, glow, radio.
    full = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    ImageDraw.Draw(full).rounded_rectangle([0, 0, SIZE - 1, SIZE - 1], radius=SIZE * 0.22, fill=INK)
    full = soft_glow(full)
    # Artwork spans y = -15 (outer wave) .. 96 (body) in the design grid; centre that span.
    full_scale = SIZE / 135
    draw_radio(full, scale=full_scale, cx=SIZE / 2, cy=SIZE / 2 + (50 - 40.5) * full_scale)
    full.save(OUT / "icon.png")

    # Adaptive foreground: transparent, artwork within the inner ~60% safe zone.
    fg = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    fg = soft_glow(fg)
    fg_scale = SIZE / 190
    draw_radio(fg, scale=fg_scale, cx=SIZE / 2, cy=SIZE / 2 + (50 - 40.5) * fg_scale)
    fg.save(OUT / "icon_foreground.png")
    print("wrote", OUT / "icon.png", "and", OUT / "icon_foreground.png")


if __name__ == "__main__":
    main()
