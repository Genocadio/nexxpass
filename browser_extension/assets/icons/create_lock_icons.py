#!/usr/bin/env python3
"""Package the official NexxPass white logo; never redraw the brand mark.

Requires Pillow. Run from any directory with python3 create_lock_icons.py.
"""

from pathlib import Path

from PIL import Image, ImageDraw


ICONS_DIR = Path(__file__).resolve().parent
SOURCE = ICONS_DIR.parents[2] / 'assets' / 'images' / 'logo_white.png'
SIZES = (16, 32, 48, 128)


def create_toolbar_icon(logo, size):
    # Composite at high resolution so the circle and logo remain antialiased.
    resolution = max(512, size * 4)
    icon = Image.new('RGBA', (resolution, resolution))
    ImageDraw.Draw(icon).ellipse(
        (0, 0, resolution - 1, resolution - 1), fill='#000000'
    )
    mark = logo.crop(logo.getbbox())
    mark.thumbnail(
        (round(resolution * 0.74), round(resolution * 0.74)),
        Image.Resampling.LANCZOS,
    )
    icon.alpha_composite(
        mark, ((resolution - mark.width) // 2, (resolution - mark.height) // 2)
    )
    return icon.resize((size, size), Image.Resampling.LANCZOS)


def main():
    logo = Image.open(SOURCE).convert('RGBA')
    # Keep the field icon byte-for-byte identical to the app's white asset.
    (ICONS_DIR / 'logo-white.png').write_bytes(SOURCE.read_bytes())
    for size in SIZES:
        create_toolbar_icon(logo, size).save(ICONS_DIR / f'icon-{size}.png')
        print(f'Packaged official NexxPass toolbar icon: {size}x{size}')


if __name__ == '__main__':
    main()
