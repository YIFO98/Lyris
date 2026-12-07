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
