#!/usr/bin/env python3
"""Build the widget extension's images from the app's own artwork.

Reads Shared/Assets.xcassets (Dr. Vix poses + specialty stickers), trims the
transparent margins, downsizes them to what a widget actually draws (widgets
have a tight memory limit) and writes CurionWidgets/Assets.xcassets.

Run from the repo root:   python3 -I Tools/widgets/make_widget_assets.py
Needs Pillow.
"""
import json
import os
import shutil
import sys

from PIL import Image

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
SRC = os.path.join(ROOT, "Shared", "Assets.xcassets")
DST = os.path.join(ROOT, "CurionWidgets", "Assets.xcassets")

# Widget asset name -> (source imageset, max height in px)
POSES = {
    "wvix-wave":  ("vix-standing", 540),
    "wvix-idea":  ("DrVix-idea", 540),
}
STICKER_PX = 144


def load(imageset):
    folder = os.path.join(SRC, f"{imageset}.imageset")
    png = next(f for f in os.listdir(folder) if f.lower().endswith(".png"))
    img = Image.open(os.path.join(folder, png)).convert("RGBA")
    return img.crop(img.getbbox())          # trim transparent margins


def write(name, img):
    folder = os.path.join(DST, f"{name}.imageset")
    os.makedirs(folder, exist_ok=True)
    img.save(os.path.join(folder, f"{name}.png"), optimize=True)
    with open(os.path.join(folder, "Contents.json"), "w") as f:
        json.dump({"images": [{"filename": f"{name}.png", "idiom": "universal"}],
                   "info": {"author": "xcode", "version": 1}}, f, indent=2)


def fit_height(img, h):
    if img.height <= h:
        return img
    return img.resize((round(img.width * h / img.height), h), Image.LANCZOS)


def main():
    if os.path.isdir(DST):
        shutil.rmtree(DST)
    os.makedirs(DST)
    with open(os.path.join(DST, "Contents.json"), "w") as f:
        json.dump({"info": {"author": "xcode", "version": 1}}, f, indent=2)

    for name, (src, h) in POSES.items():
        write(name, fit_height(load(src), h))

    # Head-and-shoulders crop of the standing pose, for small round avatars.
    stand = load("DrVix")
    w = stand.width
    side = round(w * 0.62)
    left = round((w - side) / 2)
    head = stand.crop((left, 0, left + side, side))
    write("wvix-head", head.resize((180, 180), Image.LANCZOS))

    count = 0
    for entry in sorted(os.listdir(SRC)):
        if entry.startswith("spec-") and entry.endswith(".imageset"):
            name = entry[: -len(".imageset")]
            img = load(name)
            img.thumbnail((STICKER_PX, STICKER_PX), Image.LANCZOS)
            write("w" + name, img)
            count += 1
    print(f"wrote {len(POSES) + 1} Dr. Vix images and {count} stickers to {DST}")


if __name__ == "__main__":
    sys.exit(main())
