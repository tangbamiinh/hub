#!/usr/bin/env python3
"""Apply the SuperApp brand pack to the Android resources.

Reproducible: every PNG under android/app/src/main/res is regenerated from the SVGs in this
directory, so `python3 brand/superapp/apply_android.py` is the single source of truth for launcher art.

What it writes
  mipmap-<dpi>/ic_launcher.png              48 dp  legacy launcher icon (dark squircle plate)
  drawable-<dpi>/ic_launcher_foreground.png 108 dp  adaptive foreground (transparent, safe zone)
  drawable-<dpi>/ic_launcher_monochrome.png 108 dp  Android 13 themed-icon layer
  drawable-<dpi>/android12splash.png        288 dp  splash icon, light theme (ink mark)
  drawable-night-<dpi>/android12splash.png  288 dp  splash icon, dark theme (gradient mark)

It also rewrites mipmap-anydpi-v26/ic_launcher.xml (drop the 16 % inset, add <monochrome>).
"""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
RES = os.path.join(ROOT, "android", "app", "src", "main", "res")

DENSITY = {"mdpi": 1.0, "hdpi": 1.5, "xhdpi": 2.0, "xxhdpi": 3.0, "xxxhdpi": 4.0}


def render(svg: str, px: int, out_png: str) -> None:
    os.makedirs(os.path.dirname(out_png), exist_ok=True)
    subprocess.run(["rsvg-convert", "-w", str(px), "-h", str(px), svg, "-o", out_png], check=True)


def main() -> int:
    icon_svg = os.path.join(HERE, "superapp-icon.svg")
    fg_svg = os.path.join(HERE, "superapp-adaptive-foreground.svg")
    mono_svg = os.path.join(HERE, "superapp-adaptive-monochrome.svg")
    for p in (icon_svg, fg_svg, mono_svg):
        if not os.path.exists(p):
            sys.exit(f"missing {p} — run the brand pack first")

    written = []
    for dpi, scale in DENSITY.items():
        targets = [
            (icon_svg, int(48 * scale), os.path.join(RES, f"mipmap-{dpi}", "ic_launcher.png")),
            (fg_svg, int(108 * scale), os.path.join(RES, f"drawable-{dpi}", "ic_launcher_foreground.png")),
            (mono_svg, int(108 * scale), os.path.join(RES, f"drawable-{dpi}", "ic_launcher_monochrome.png")),
        ]
        for svg, px, out in targets:
            render(svg, px, out)
            written.append(out)

        # splash: light theme uses the ink mark, dark theme the gradient mark
        for theme in ("", "-night"):
            out = os.path.join(RES, f"drawable{theme}-{dpi}", "android12splash.png")
            if os.path.isdir(os.path.dirname(out)):
                render(fg_svg if theme else os.path.join(HERE, "superapp-splash-light.svg"),
                       int(288 * scale), out)
                written.append(out)

    # adaptive icon xml: no inset (the art already sits inside the safe circle) + monochrome
    xml = """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
  <background android:drawable="@color/ic_launcher_background"/>
  <foreground android:drawable="@drawable/ic_launcher_foreground"/>
  <monochrome android:drawable="@drawable/ic_launcher_monochrome"/>
</adaptive-icon>
"""
    xml_path = os.path.join(RES, "mipmap-anydpi-v26", "ic_launcher.xml")
    open(xml_path, "w").write(xml)
    written.append(xml_path)

    # background colour used by the adaptive icon
    colors = os.path.join(RES, "values", "colors.xml")
    body = open(colors).read()
    if 'name="ic_launcher_background"' in body:
        import re
        body = re.sub(r'(<color name="ic_launcher_background">)[^<]*(</color>)',
                      r"\g<1>#0B131F\g<2>", body)
    else:
        body = body.replace("</resources>",
                            '    <color name="ic_launcher_background">#0B131F</color>\n</resources>')
    open(colors, "w").write(body)
    written.append(colors)

    print(f"wrote {len(written)} files under {os.path.relpath(RES, ROOT)}")
    for p in written:
        print("  ", os.path.relpath(p, ROOT))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
