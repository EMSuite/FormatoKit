# tools/ripple/make_fixtures.py — writes the Ripple (.rpl/.raw) fixtures of FormatoRippleTests and RosettaSciIO's reading of
# each (FormatoKit#189).
#
#   python -I -B make_fixtures.py <out dir>        (RosettaSciIO 0.16.0, NumPy 2.5)
#
# The pinned reference is RosettaSciIO's `ripple` plugin (rsciio/ripple/_api.py, 0.16.0): `parse_ripple` (with
# `correct_INCA_format`), `read_raw` and `file_reader`. The files are planted, small and byte-reproducible; each exercises a part of
# the reader, and `ripple-truth.json` is what `rsciio.ripple.file_reader` returns for it: the data's type, shape and sha256 (of its
# little-endian bytes), every axis, the metadata flattened to dotted keys in
# RosettaSciIO's order and the original metadata (the header's keys, typed as RosettaSciIO types them). Numbers are written as
# Python's repr, which the Swift test parses exactly.
#   ripple-eds-si        an EDS spectrum image written by RosettaSciIO's own `file_writer` (uint16, 3 x 4 x 16, EDS_SEM metadata)
#   ripple-eels-be       an EELS spectrum image, float32 big-endian, a 64-byte offset, HyperSpy's axis keys and EELS keys
#   ripple-stack         a stack of images (record-by image), int32 little-endian, 3 x 4 x 5, CR LF lines, a comment, an
#                        unknown key and Bruker's spelling `data-Length`
#   ripple-line          a line scan (height 1, squeezed), int64 dont-care byte order, `ev-per-chan` the only calibration,
#                        `<undefined>` units
#   ripple-image         one image (record-by dont-care, depth 1), uint8
#   ripple-inca          INCA's `(MLX::key : value)` header, uint16 little-endian 2 x 3 x 8
import hashlib
import json
import sys
from pathlib import Path

import numpy as np
import rsciio
from rsciio.ripple import file_reader, file_writer

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)


def raw(name, array, offset=b""):
    (out / f"{name}.raw").write_bytes(offset + array.tobytes())


def rpl(name, text, newline="\n"):
    (out / f"{name}.rpl").write_bytes(text.replace("\n", newline).encode("latin-1"))


# 1. Written by RosettaSciIO: an EDS SEM spectrum image.
ny, nx, ch = 3, 4, 16
eds = ((np.arange(ny * nx * ch) * 5) % 23).astype(np.uint16).reshape(ny, nx, ch)
eds[1, 2, 7] = 60000
file_writer(str(out / "ripple-eds-si.rpl"), {
    "data": eds,
    "axes": [
        {"name": "y", "size": ny, "scale": 0.5, "offset": 1.25, "units": "µm", "navigate": True},
        {"name": "x", "size": nx, "scale": 0.25, "offset": -0.5, "units": "µm", "navigate": True},
        {"name": "Energy", "size": ch, "scale": 0.01, "offset": -0.125, "units": "keV", "navigate": False},
    ],
    "metadata": {
        "General": {"title": "EDS map", "date": "2026-12-07", "time": "10:20:30"},
        "Signal": {"signal_type": "EDS_SEM"},
        "Acquisition_instrument": {"SEM": {
            "beam_energy": 15.0,
            "Stage": {"tilt_alpha": 2.5},
            "Detector": {"EDS": {"elevation_angle": 35.0, "azimuth_angle": 45.0, "live_time": 12.5,
                                 "energy_resolution_MnKa": 130.0}},
        }},
    },
})
# RosettaSciIO writes its version into the first line; the fixture keeps the version it was made with, so the file is the same
# bytes whatever RosettaSciIO version reruns this (the line is a comment either way).
text = (out / "ripple-eds-si.rpl").read_text(encoding="latin-1")
first, rest = text.split("\n", 1)
assert first.startswith(";File created by RosettaSciIO version "), first
(out / "ripple-eds-si.rpl").write_text(";File created by RosettaSciIO version 0.16.0\n" + rest, encoding="latin-1")

# 2. EELS, float32 big-endian behind a 64-byte offset.
ny, nx, ch = 2, 3, 10
eels = (np.arange(ny * nx * ch, dtype=np.float32) * 0.25 - 3).reshape(ny, nx, ch)
eels[0, 1, 2] = np.float32(1e-30)
raw("ripple-eels-be", eels.astype(">f4"), offset=bytes(range(64)))
rpl("ripple-eels-be", """; EELS spectrum image, big-endian float32
key\tvalue
width\t3
height\t2
depth\t10
offset\t64
data-length\t4
data-type\tfloat
byte-order\tbig-endian
record-by\tvector
signal\tEELS
title\tEELS SI
depth-scale\t0.5
depth-origin\t280.25
depth-units\teV
depth-name\tEnergy loss
width-scale\t0.125
width-origin\t0
width-units\tnm
height-scale\t0.125
height-units\tnm
beam-energy\t200
collection-angle\t25.5
convergence-angle\t21.75
tilt-stage\t-5
""")

# 3. A stack of images, CR LF.
nd, ny, nx = 3, 4, 5
stack = (np.arange(nd * ny * nx, dtype=np.int32) * -7 + 11).reshape(nd, ny, nx)
raw("ripple-stack", stack.astype("<i4"))
rpl("ripple-stack", """;a stack of images
;comment line
width\t5
height\t4\t; trailing comment
depth\t3
offset\t0
data-Length\t4
data-type\tsigned
byte-order\tlittle-endian
record-by\timage
vendor-note\tsomething not a ripple key
date\t2026-12-07
time\t08:00:00
""", newline="\r\n")

# 4. A line scan: height 1 is squeezed away.
nx, ch = 5, 8
line = (np.arange(nx * ch, dtype=np.int64) * 3 - 10).reshape(nx, ch)
raw("ripple-line", line.astype("<i8"))
rpl("ripple-line", """width\t5
height\t1
depth\t8
offset\t0
data-length\t8
data-type\tsigned
byte-order\tdont-care
record-by\tvector
ev-per-chan\t20
detector-peak-width-ev\t133
width-units\t<undefined>
signal\tEDS_TEM
live-time\t4.5
elevation-angle\t18
azimuth-angle\t90
""")

# 5. One image (depth 1, dont-care), uint8.
ny, nx = 4, 6
image = ((np.arange(ny * nx) * 37) % 256).astype(np.uint8).reshape(ny, nx)
raw("ripple-image", image)
rpl("ripple-image", """width\t6
height\t4
depth\t1
offset\t0
data-length\t1
data-type\tunsigned
byte-order\tdont-care
record-by\tdont-care
width-scale\t2.5
height-scale\t2.5
width-units\tnm
height-units\tnm
""")

# 6. INCA's header: `(MLX::key : value)` lines after a first line holding "(", lowercased; record-by last (INCA's rewrite of
# that line drops its line break).
ny, nx, ch = 2, 3, 8
inca = ((np.arange(ny * nx * ch) * 11) % 97).astype(np.uint16).reshape(ny, nx, ch)
raw("ripple-inca", inca.astype("<u2"))
rpl("ripple-inca", """(MLX::
(MLX::width : 3)
(MLX::height : 2)
(MLX::depth : 8)
(MLX::offset : 0)
(MLX::data-length : 2)
(MLX::data-type : unsigned)
(MLX::byte-order : little-endian)
(MLX::ev-per-chan : 10)
(MLX::record-by : vector)
""")


def flatten(tree, prefix=""):
    flat = {}
    for key, value in tree.items():
        if isinstance(value, dict):
            flat.update(flatten(value, prefix + key + "."))
        else:
            flat[prefix + key] = value
    return flat


def plain(value):
    """A number as the string Python's repr gives (the Swift test parses it, exact), text as is."""
    if isinstance(value, (bool, np.bool_)):
        return value
    if isinstance(value, (int, float, np.integer, np.floating)):
        return repr(float(value)) if isinstance(value, (float, np.floating)) else str(int(value))
    return value


truth = {"rosettasciio": rsciio.__version__, "files": {}}
for name in ["ripple-eds-si", "ripple-eels-be", "ripple-stack", "ripple-line", "ripple-image", "ripple-inca"]:
    (signal,) = file_reader(str(out / f"{name}.rpl"))
    data = np.asarray(signal["data"])
    little = data.astype(data.dtype.newbyteorder("<"))
    truth["files"][name] = {
        "dtype": data.dtype.newbyteorder("=").name,
        "shape": list(data.shape),
        "sha256": hashlib.sha256(little.tobytes()).hexdigest(),
        "first": [plain(v) for v in data.ravel()[:4].tolist()],
        "axes": [{"name": a["name"], "size": a["size"], "scale": plain(a["scale"]), "offset": plain(a["offset"]),
                  "units": a["units"], "navigate": a["navigate"]} for a in signal["axes"]],
        "metadata": [[k, plain(v)] for k, v in flatten(signal["metadata"]).items()],
        "original_metadata": [[k, plain(v)] for k, v in signal["original_metadata"].items()],
    }
(out / "ripple-truth.json").write_text(json.dumps(truth, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
for p in sorted(out.glob("ripple-*")):
    print(p.name, p.stat().st_size, hashlib.sha256(p.read_bytes()).hexdigest())
