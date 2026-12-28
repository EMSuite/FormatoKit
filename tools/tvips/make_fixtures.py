# tools/tvips/make_fixtures.py — writes the TVIPS recordings of FormatoTVIPSTests and RosettaSciIO's reading of each
# (FormatoKit#97). No recording from a camera was available: every file here is synthetic.
#
#   python -I -B make_fixtures.py <out dir>        (RosettaSciIO 0.16.0)
#
#   movie_000 .. _002.tvips    11 frames of 5 x 6 uint16 in three parts, written by RosettaSciIO's `file_writer`
#   scan_000.tvips             3 idle frames and a 4 x 5 scan of 4 x 6 uint8 patterns, 80 further header bytes, with the scan
#                              positions planted where LiberTEM's reader looks for them
#   old_000.tvips              version 1 of the format (12-byte frame headers), 3 frames of 4 x 4 uint8; RosettaSciIO refuses it
#                              (its frame header is longer), so the truth is the planted array, in LiberTEM's layout
# `truth.json`: RosettaSciIO's stacks, and `scan` cut as a 4 x 5 scan from frame 3 in every winding.
import hashlib
import json
import struct
import sys
from pathlib import Path

import numpy as np
import rsciio
from rsciio.tvips import file_reader, file_writer

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)


def signal(data, energy, step):
    count, height, width = data.shape
    return {
        "data": data,
        "axes": [
            {"name": "time", "size": count, "scale": step, "offset": 0.0, "units": "ms", "navigate": True},
            {"name": "dy", "size": height, "scale": 2.0, "offset": 3.0, "units": "1/nm", "navigate": False},
            {"name": "dx", "size": width, "scale": 2.0, "offset": 7.0, "units": "1/nm", "navigate": False},
        ],
        "metadata": {"General": {"date": "2026-03-04", "time": "05:06:07", "time_zone": "UTC"},
                     "Acquisition_instrument": {"TEM": {"beam_energy": energy, "camera_length": 80, "tilt_alpha": 1.25, "tilt_beta": -3.5, "Stage": {"x": 1.5, "y": -2.0, "z": 0.25}}}},
        "original_metadata": {}, "attributes": {"_lazy": False},
    }


def pin(read):
    data = read["data"]
    return {"dtype": data.dtype.name, "shape": list(data.shape), "sha256": hashlib.sha256(np.ascontiguousarray(data).tobytes()).hexdigest(),
            "stage": {k: float(v) for k, v in read["metadata"]["Acquisition_instrument"]["TEM"]["Stage"].items()},
            "axes": [{"name": a["name"], "size": int(a["size"]), "scale": float(a["scale"]), "offset": float(a["offset"]), "units": a["units"],
                      "navigate": bool(a["navigate"])} for a in read["axes"]]}


truth = {}
movie = ((np.arange(11 * 5 * 6) * 211) % 65521).astype(np.uint16).reshape(11, 5, 6)
file_writer(str(out / "movie.tvips"), signal(movie, 200, 100.0), max_file_size=256 + 4 * (60 + 60) + 5, show_progressbar=False)
truth["movie"] = pin(file_reader(str(out / "movie_000.tvips"))[0])

scan = ((np.arange(23 * 4 * 6) * 5) % 253).astype(np.uint8).reshape(23, 4, 6)
file_writer(str(out / "scan.tvips"), signal(scan, 300, 5.0), frame_header_extra_bytes=80, show_progressbar=False)
path = out / "scan_000.tvips"
raw = bytearray(path.read_bytes())
for frame in range(23):
    # Idle frames sit at the origin; then x runs along each row.
    row, column = divmod(max(frame - 3, 0), 5)
    struct.pack_into("<ff", raw, 256 + frame * (140 + 24) + 68, column, row)
path.write_bytes(raw)
truth["scan"] = pin(file_reader(str(path))[0])
for name, options in {"scan flyback": {}, "scan rows": {"winding_scan_axis": "x"}, "scan rows 2": {"winding_scan_axis": "x", "hysteresis": 2},
                      "scan columns": {"winding_scan_axis": "y"}, "scan columns -1": {"winding_scan_axis": "y", "hysteresis": -1}}.items():
    truth[name] = pin(file_reader(str(path), scan_shape=(4, 5), scan_start_frame=3, **options)[0])

old = ((np.arange(3 * 4 * 4) * 3) % 97).astype(np.uint8).reshape(3, 4, 4)
head = struct.pack("<13I", 256, 1, 4, 4, 8, 0, 0, 1, 1, 14, 200, 5000, 0).ljust(256, b"\0")
(out / "old_000.tvips").write_bytes(head + b"".join(struct.pack("<3I", i + 1, 1700000000, 250 * i) + f.tobytes() for i, f in enumerate(old)))
truth["old"] = {"dtype": "uint8", "shape": [3, 4, 4], "sha256": hashlib.sha256(old.tobytes()).hexdigest()}
(out / "truth.json").write_text(json.dumps({"rosettasciio": rsciio.__version__, "files": truth}, indent=1, ensure_ascii=False) + "\n")
