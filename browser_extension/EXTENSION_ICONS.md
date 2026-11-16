# NexxPass extension icons

The source of truth is `assets/images/logo_white.png`, the existing app's
transparent white NexxPass mark. Do not redraw it or substitute a generic lock.

- **Browser toolbar and popup branding:** the official white mark centered on a
  solid black circle, transparent outside the circle. Packaged at 16, 32, 48,
  and 128 pixels as `assets/icons/icon-{size}.png`.
- **Autofill fields:** `assets/icons/logo-white.png`, a byte-for-byte copy of the
  app's white logo, with no circle or background. The manifest exposes only this
  image to web pages so the content script can load it.

## Refresh assets

With Python and Pillow installed, run from the project root:

```sh
python3 browser_extension/assets/icons/create_lock_icons.py
```

The script resizes and composites the existing PNG; it does not generate a new
logo or use a replacement SVG. Reload the extension and refresh open web pages
to see updated toolbar and autofill assets.
