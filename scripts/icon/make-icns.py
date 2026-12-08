#!/usr/bin/env python3
"""Builds Packaging/Lyris.icns from Packaging/Icon/LyrisIcon.svg.

Renders the master once at 1024 px with Chromium (render-svg.js), scales it
down with Pillow and packs every size Finder, the Dock and the About window
ask for, 16 px through 1024 px, as PNG entries.

usage: python3 scripts/icon/make-icns.py [--png out.png]
"""
import argparse
import io
import pathlib
import shutil
import struct
import subprocess
import tempfile

from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parents[2]
SVG = ROOT / "Packaging/Icon/LyrisIcon.svg"
ICNS = ROOT / "Packaging/Lyris.icns"

# OSType -> pixel size. icp4/icp5 are the 1x 16/32 slots; ic11-ic14 are @2x.
ENTRIES = [
    (b"icp4", 16), (b"icp5", 32), (b"ic11", 32), (b"ic12", 64),
    (b"ic07", 128), (b"ic13", 256), (b"ic08", 256), (b"ic14", 512),
    (b"ic09", 512), (b"ic10", 1024),
]


def png_bytes(image: Image.Image) -> bytes:
    out = io.BytesIO()
    image.save(out, "png", optimize=True)
    return out.getvalue()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--png", help="also save the 1024 px render here")
    args = parser.parse_args()

    with tempfile.TemporaryDirectory() as tmp:
        master_path = pathlib.Path(tmp) / "icon-1024.png"
        subprocess.run(
            ["node", str(ROOT / "scripts/icon/render-svg.js"), str(SVG), str(master_path), "1024"],
            check=True,
        )
        master = Image.open(master_path).convert("RGBA")
        master.load()

    if args.png:
        master.save(args.png)

    # Prefer macOS iconutil when available so 16/32 px slots are written as
    # ARGB ic04/ic05 entries instead of raw PNG icp4/icp5 (which glitch in
    # macOS SecurityAgent / Keychain dialogs).
    if shutil.which("iconutil"):
        iconset_sizes = [
            ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            iconset = pathlib.Path(tmp) / "Lyris.iconset"
            iconset.mkdir()
            for name, size in iconset_sizes:
                image = master if size == 1024 else master.resize((size, size), Image.LANCZOS)
                image.save(iconset / name, "png")
            subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(ICNS)], check=True)
        print(f"wrote {ICNS.relative_to(ROOT)} via iconutil ({ICNS.stat().st_size // 1024} KB)")
        return

    streams = {}
    for _, size in ENTRIES:
        if size not in streams:
            image = master if size == 1024 else master.resize((size, size), Image.LANCZOS)
            streams[size] = png_bytes(image)

    body = b"".join(
        kind + struct.pack(">I", 8 + len(streams[size])) + streams[size]
        for kind, size in ENTRIES
    )
    ICNS.write_bytes(b"icns" + struct.pack(">I", 8 + len(body)) + body)
    print(f"wrote {ICNS.relative_to(ROOT)} ({ICNS.stat().st_size // 1024} KB)")


if __name__ == "__main__":
    main()
