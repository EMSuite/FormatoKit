"""Planted BMP files and Pillow's reading of them (FormatoKit#190).

Run with the environment of tools/requirements.txt:  References/venv/bin/python -I -B tools/bmp/generate.py
Writes Tests/FormatoTIFFTests/Fixtures/bmp/*.bmp and pins.json: for each file the picture as Pillow decodes it, `grey` (rows of
one value per pixel) where red, green and blue are equal everywhere, else `rgb`. Pillow writes the plain layouts; the ones it cannot
write (top-down rows, the OS/2 header, 32 bits with masks, a short colour table) are written here from the format's own definition.
"""
import json
import pathlib
import struct

import numpy as np
from PIL import Image

OUT = pathlib.Path(__file__).resolve().parents[2] / "Tests" / "FormatoTIFFTests" / "Fixtures" / "bmp"
H, W = 5, 7   # an odd width, so every row is padded
GREY = (np.arange(H * W, dtype=np.uint8).reshape(H, W) * 7 + 3)
COLOUR = np.stack([GREY, GREY[::-1], GREY[:, ::-1]], axis=-1)


def rows(a, top_down=False):
    out = b""
    for row in (a if top_down else a[::-1]):
        line = row.tobytes()
        out += line + b"\0" * (-len(line) % 4)
    return out


def bmp(pixels, bits, height, header=40, scheme=0, table=b"", used=0, masks=b""):
    if header == 12:
        info = struct.pack("<IHHHH", 12, W, height, 1, bits)
    else:
        info = struct.pack("<IiiHHIIiiII", header, W, height, 1, bits, scheme, len(pixels), 10000, 10000, used, 0)
        info += b"\0" * (header - 40)
    start = 14 + len(info) + len(masks) + len(table)
    return b"BM" + struct.pack("<IHHI", start + len(pixels), 0, 0, start) + info + masks + table + pixels


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    Image.fromarray(GREY).save(OUT / "grey-8.bmp")
    Image.fromarray(np.repeat(GREY[..., None], 3, axis=-1)).save(OUT / "grey-24.bmp")
    Image.fromarray(COLOUR).save(OUT / "colour-24.bmp")
    ramp = b"".join(bytes([i, i, i, 0]) for i in range(256))
    bgrx = np.concatenate([np.repeat(GREY[..., None], 3, axis=-1), np.full((H, W, 1), 0, np.uint8)], axis=-1)
    index = (np.arange(H * W, dtype=np.uint8).reshape(H, W) % 4)
    made = {
        "grey-8-top-down": bmp(rows(GREY, True), 8, -H, table=ramp),
        "grey-8-v5": bmp(rows(GREY), 8, H, header=124, table=ramp),
        "grey-8-os2": bmp(rows(GREY), 8, H, header=12, table=b"".join(bytes([i, i, i]) for i in range(256))),
        "grey-32": bmp(rows(bgrx), 32, H),
        "grey-32-masks": bmp(rows(bgrx), 32, H, scheme=3, masks=struct.pack("<III", 0xFF0000, 0xFF00, 0xFF)),
        "greys-in-a-table-of-4": bmp(rows(index), 8, H, used=4, table=bytes([200, 200, 200, 0, 9, 9, 9, 0, 90, 90, 90, 0, 0, 0, 0, 0])),
        "colours-in-a-table-of-4": bmp(rows(index), 8, H, used=4, table=bytes([200, 100, 0, 0, 9, 9, 9, 0, 90, 90, 91, 0, 0, 0, 0, 0])),
    }
    for name, data in made.items():
        (OUT / f"{name}.bmp").write_bytes(data)
    pins = {}
    for path in sorted(OUT.glob("*.bmp")):
        rgb = np.asarray(Image.open(path).convert("RGB")).astype(int)
        assert rgb.shape == (H, W, 3)
        is_grey = (rgb == rgb[..., :1]).all()
        pins[path.stem] = {"grey": rgb[..., 0].tolist()} if is_grey else {"rgb": rgb.tolist()}
    assert pins["grey-8-os2"]["grey"] == pins["grey-32-masks"]["grey"] == GREY.astype(int).tolist()
    (OUT / "pins.json").write_text(json.dumps(pins, sort_keys=True, separators=(",", ":")) + "\n")
    print({k: next(iter(v)) for k, v in pins.items()})


if __name__ == "__main__":
    main()
