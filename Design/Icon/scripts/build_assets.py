#!/usr/bin/env python3
"""Build every Chim app-icon raster from the editable SVG sources.

Outputs:
  Design/Icon/ChimIcon-1024.png                              1024 px master
  macos/Chim/Resources/Assets.xcassets/Contents.json          catalog root
  macos/Chim/Resources/Assets.xcassets/AppIcon.appiconset/    ten macOS slots
  Design/Icon/preview.png                                    review board

The 16 and 32 px slots use the optically adjusted ChimIcon-Small.svg; all
larger slots use the ChimIcon.svg master. PNGs are rasterized as RGBA with a
transparent surround (no matte). Requires rsvg-convert (librsvg) and Pillow.

Usage: /opt/local/bin/python3 Design/Icon/scripts/build_assets.py
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
REPO = ROOT.parents[1]
MASTER_SVG = ROOT / "ChimIcon.svg"
SMALL_SVG = ROOT / "ChimIcon-Small.svg"
MASTER_PNG = ROOT / "ChimIcon-1024.png"

CATALOG = REPO / "macos" / "Chim" / "Resources" / "Assets.xcassets"
APPICON = CATALOG / "AppIcon.appiconset"

# filename, pixel size, point size, scale, source
SLOTS = [
    ("icon_16x16.png", 16, "16x16", "1x", "small"),
    ("icon_16x16@2x.png", 32, "16x16", "2x", "small"),
    ("icon_32x32.png", 32, "32x32", "1x", "small"),
    ("icon_32x32@2x.png", 64, "32x32", "2x", "master"),
    ("icon_128x128.png", 128, "128x128", "1x", "master"),
    ("icon_128x128@2x.png", 256, "128x128", "2x", "master"),
    ("icon_256x256.png", 256, "256x256", "1x", "master"),
    ("icon_256x256@2x.png", 512, "256x256", "2x", "master"),
    ("icon_512x512.png", 512, "512x512", "1x", "master"),
    ("icon_512x512@2x.png", 1024, "512x512", "2x", "master"),
]

ROOT_CONTENTS = {
    "info": {
        "author": "xcode",
        "version": 1,
    }
}


def find_rsvg() -> str:
    for candidate in (shutil.which("rsvg-convert"), "/opt/local/bin/rsvg-convert"):
        if candidate and Path(candidate).is_file():
            return candidate
    raise SystemExit("rsvg-convert (librsvg) is required to rasterize the SVG sources.")


def render(rsvg: str, svg: Path, png: Path, size: int) -> None:
    png.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [rsvg, "--width", str(size), "--height", str(size), "--output", str(png), str(svg)],
        check=True,
    )


def catalog_contents() -> dict:
    images = []
    for filename, _px, point_size, scale, _source in SLOTS:
        images.append({
            "filename": filename,
            "idiom": "mac",
            "scale": scale,
            "size": point_size,
        })
    return {
        "images": images,
        "info": {
            "author": "xcode",
            "version": 1,
        },
    }


def main() -> int:
    rsvg = find_rsvg()
    sources = {"master": MASTER_SVG, "small": SMALL_SVG}
    for source in sources.values():
        if not source.is_file():
            raise SystemExit(f"Missing source {source}")

    APPICON.mkdir(parents=True, exist_ok=True)

    # 1024 px master export next to the editable source
    render(rsvg, MASTER_SVG, MASTER_PNG, 1024)

    expected = set()
    for filename, px, _point_size, _scale, source_key in SLOTS:
        destination = APPICON / filename
        render(rsvg, sources[source_key], destination, px)
        expected.add(filename)
        with Image.open(destination) as image:
            if image.size != (px, px) or image.mode != "RGBA":
                raise SystemExit(f"{filename}: expected {px}x{px} RGBA, got {image.size} {image.mode}")
        print(f"rendered {filename:<22} {px:>4}px  <- {sources[source_key].name}")

    # remove stale PNGs that are not part of the slot table
    for stale in sorted(APPICON.glob("*.png")):
        if stale.name not in expected:
            stale.unlink()
            print(f"removed stale {stale.name}")

    (APPICON / "Contents.json").write_text(json.dumps(catalog_contents(), indent=2) + "\n", encoding="utf-8")

    root_contents = CATALOG / "Contents.json"
    if not root_contents.exists():
        root_contents.write_text(json.dumps(ROOT_CONTENTS, indent=2) + "\n", encoding="utf-8")
        print(f"wrote    {root_contents.relative_to(REPO)}")

    # review board
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from make_preview import build_preview

    build_preview()

    print(f"master   {MASTER_PNG.relative_to(REPO)}")
    print(f"catalog  {APPICON.relative_to(REPO)} ({len(SLOTS)} PNGs + Contents.json)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
