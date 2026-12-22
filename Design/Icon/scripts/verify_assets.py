#!/usr/bin/env python3
"""Validate the Chim app icon deliverables against the macOS AppIcon contract.

Checks sources, JSON, filenames, pixel dimensions, RGBA mode, alpha channel,
transparent surround, opaque center, the 824 px continuous body and preview.
Exits non-zero on the first failed group and prints a table of evidence.

Usage: /opt/local/bin/python3 Design/Icon/scripts/verify_assets.py
"""

from __future__ import annotations

import hashlib
import json
import struct
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
REPO = ROOT.parents[1]
CATALOG = REPO / "macos" / "Chim" / "Resources" / "Assets.xcassets"
APPICON = CATALOG / "AppIcon.appiconset"

# (point size, scale, expected pixel size, filename)
EXPECTED = [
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
SOURCES = ["ChimIcon.svg", "ChimIcon-Small.svg"]

failures: list[str] = []
checks = 0


def check(condition: bool, message: str) -> None:
    global checks
    checks += 1
    if not condition:
        failures.append(message)


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def png_color_type(path: Path) -> int:
    with path.open("rb") as handle:
        signature = handle.read(8)
        if signature != b"\x89PNG\r\n\x1a\n":
            return -1
        handle.read(8)  # IHDR length + type
        _width, _height, bit_depth, color_type = struct.unpack(">IIBB", handle.read(10))
    return color_type if bit_depth == 8 else -1


def bbox_of_alpha(alpha: Image.Image, threshold: int) -> tuple[int, int, int, int] | None:
    return alpha.point(lambda value: 255 if value > threshold else 0).getbbox()


def validate_sources() -> None:
    for name in SOURCES:
        path = ROOT / name
        check(path.is_file(), f"missing source {name}")
        if not path.is_file():
            continue
        root = ET.parse(path).getroot()
        check(root.tag.endswith("svg"), f"{name}: root is not <svg>")
        check(root.get("viewBox") == "0 0 1024 1024", f"{name}: viewBox is {root.get('viewBox')}")
        check(root.get("width") == "1024" and root.get("height") == "1024", f"{name}: canvas size")
        check('id="bell"' in path.read_text(encoding="utf-8"), f"{name}: bell shape missing")
    concept_dir = ROOT / "concepts"
    concepts = sorted(p.name for p in concept_dir.glob("*.svg")) if concept_dir.is_dir() else []
    check(len(concepts) >= 3, f"expected at least 3 concept SVGs, found {concepts}")
    for concept in concepts:
        ET.parse(concept_dir / concept)
    check((ROOT / "design-notes.md").is_file(), "missing Design/Icon/design-notes.md")


def validate_catalog() -> None:
    root_contents = json.loads((CATALOG / "Contents.json").read_text(encoding="utf-8"))
    check(root_contents.get("info", {}).get("author") == "xcode", "root Contents.json author")
    check(isinstance(root_contents.get("info", {}).get("version"), int), "root Contents.json version")
    app_contents = json.loads((APPICON / "Contents.json").read_text(encoding="utf-8"))
    check(app_contents.get("info") == {"author": "xcode", "version": 1}, "AppIcon Contents.json info")
    images = app_contents.get("images", [])
    check(len(images) == len(EXPECTED), f"expected {len(EXPECTED)} images, found {len(images)}")

    listed_files = set()
    for item in images:
        filename = item.get("filename", "")
        listed_files.add(filename)
        check(item.get("idiom") == "mac", f"{filename}: idiom is not mac")
        check(set(item.keys()) == {"filename", "idiom", "scale", "size"}, f"{filename}: unexpected keys {sorted(item)}")
        point, scale = item.get("size"), item.get("scale")
        match = [e for e in EXPECTED if e[0] == point and e[1] == scale]
        check(len(match) == 1, f"{filename}: unknown size/scale {point}/{scale}")
        if match:
            _p, _s, px, expected_name = match[0]
            check(filename == expected_name, f"{filename}: expected canonical name {expected_name}")

    expected_files = {e[3] for e in EXPECTED}
    check(listed_files == expected_files, f"Contents.json file set differs: {listed_files ^ expected_files}")
    actual_files = {p.name for p in APPICON.glob("*.png")}
    check(actual_files == expected_files, f"appiconset PNG set differs: {actual_files ^ expected_files}")
    check(not (APPICON / ".DS_Store").exists(), "appiconset contains .DS_Store")

    for _point, _scale, px, filename in EXPECTED:
        path = APPICON / filename
        if not path.is_file():
            continue
        with Image.open(path) as image:
            check(image.size == (px, px), f"{filename}: {image.size} != {(px, px)}")
            check(image.mode == "RGBA", f"{filename}: mode {image.mode} is not RGBA")
            check(png_color_type(path) == 6, f"{filename}: PNG IHDR is not 8-bit RGBA (type 6)")
            alpha = image.getchannel("A")
            low, high = alpha.getextrema()
            check(low == 0 and high == 255, f"{filename}: alpha extrema {(low, high)}")
            corners = [image.getpixel(xy)[3] for xy in ((0, 0), (px - 1, 0), (0, px - 1), (px - 1, px - 1))]
            check(corners == [0, 0, 0, 0], f"{filename}: corners not fully transparent {corners}")
            check(image.getpixel((px // 2, px // 2))[3] >= 250, f"{filename}: center not opaque")
            solid = bbox_of_alpha(alpha, 250)
            soft = bbox_of_alpha(alpha, 8)
            check(solid is not None and soft is not None, f"{filename}: empty alpha")
            if solid and soft:
                # The opaque artwork never touches the canvas edge; a soft shadow may reach further.
                check(solid[0] >= 1 and solid[1] >= 1 and solid[2] <= px - 1 and solid[3] <= px - 1,
                      f"{filename}: opaque artwork touches canvas edge {solid}")
                check(soft[0] >= 0 and soft[1] >= 0 and soft[2] <= px and soft[3] <= px,
                      f"{filename}: alpha outside canvas? {soft}")
                inset = px * 0.037
                check(solid[0] >= inset - 2 and solid[1] >= inset - 2,
                      f"{filename}: opaque bounds {solid} violate ~3.7% safe margin")
                # Visual body: the opaque region spans ~80.5% of the canvas on the master.
                if px == 1024:
                    check(solid == (100, 100, 924, 924), f"master opaque body {solid} != (100,100,924,924)")
                    check(solid[2] - solid[0] == 824 and solid[3] - solid[1] == 824,
                          f"master body is {solid[2] - solid[0]} x {solid[3] - solid[1]}, expected 824 x 824")

    # duplicate pixel slots are rendered from the same vector source and must agree byte-for-byte
    for a_name, b_name in (("icon_16x16@2x.png", "icon_32x32.png"),
                           ("icon_128x128@2x.png", "icon_256x256.png"),
                           ("icon_256x256@2x.png", "icon_512x512.png")):
        check(sha256(APPICON / a_name) == sha256(APPICON / b_name), f"{a_name} and {b_name} differ")
    master_copy = ROOT / "ChimIcon-1024.png"
    check(master_copy.is_file(), "missing Design/Icon/ChimIcon-1024.png")
    if master_copy.is_file():
        check(sha256(master_copy) == sha256(APPICON / "icon_512x512@2x.png"),
              "ChimIcon-1024.png differs from icon_512x512@2x.png")


def validate_preview() -> None:
    preview = ROOT / "preview.png"
    check(preview.is_file(), "missing Design/Icon/preview.png")
    if preview.is_file():
        with Image.open(preview) as image:
            check(image.size == (1800, 1180), f"preview size {image.size} != (1800, 1180)")
            check(image.mode in ("RGB", "RGBA"), f"preview mode {image.mode}")


def main() -> int:
    validate_sources()
    validate_catalog()
    validate_preview()

    print(f"{'file':<24}{'pixels':>8}{'mode':>6}{'alpha':>12}  {'opaque bbox':<28}{'sha256':<12}")
    for _point, _scale, px, filename in EXPECTED:
        path = APPICON / filename
        if not path.is_file():
            continue
        with Image.open(path) as image:
            alpha = image.getchannel("A")
            solid = bbox_of_alpha(alpha, 250)
            print(f"{filename:<24}{f'{px}x{px}':>8}{image.mode:>6}{str(alpha.getextrema()):>12}  "
                  f"{str(solid):<28}{sha256(path)[:12]:<12}")
    with Image.open(ROOT / "preview.png") as preview:
        print(f"{'preview.png':<24}{f'{preview.width}x{preview.height}':>8}{preview.mode:>6}  design review board")
    print()
    if failures:
        print(f"FAILED {len(failures)} of {checks} checks:")
        for failure in failures:
            print("  -", failure)
        return 1
    print(f"PASS: {checks} checks across sources, catalog JSON, 10 PNGs, master and preview.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
