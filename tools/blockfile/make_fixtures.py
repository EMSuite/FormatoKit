# tools/blockfile/make_fixtures.py — writes the blockfiles of FormatoBlockfileTests and RosettaSciIO's reading of each
# (FormatoKit#96).
#
#   python -I -B make_fixtures.py <out dir>        (RosettaSciIO 0.16.0)
#
# Planted, small and byte-reproducible:
#   scan.blo      3 x 4 scan of 6 x 6 patterns written by RosettaSciIO's own `file_writer`, with an energy, rotation, camera
#                 length, date and note
#   short.blo     the same file ending inside its 9th pattern: RosettaSciIO fills the missing ones with zeros
#   deep.blo      2 x 3 scan of 4 x 4 uint16 patterns in the newer layout (signature 0x0103, the note line "Blo Bit
#                 Depth: 16 bits") that LiberTEM's reader knows; RosettaSciIO reads 8 bits only, so its truth is the planted
#                 array, which LiberTEM 0.16.0 reads the same
# `truth.json`: type, shape, SHA-256 of the data's bytes, axes and metadata. Dates are read in UTC (TZ is set here), as the kit
# gives them.
import hashlib
import json
import os
import sys
import warnings
from pathlib import Path

os.environ["TZ"] = "UTC"
import numpy as np
import rsciio
from rsciio.blockfile import file_reader, file_writer

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)


def flat(tree, prefix=""):
    for key, value in tree.items():
        if isinstance(value, dict):
            yield from flat(value, prefix + key + ".")
        else:
            yield prefix + key, value


def truth(path):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        # Eager, which pads a short file. No extent is 1, so nothing is squeezed.
        read = file_reader(str(path))[0]
    data = read["data"]
    header = read["original_metadata"]["blockfile_header"]
    metadata = dict(flat(read["metadata"]))
    for source, (target, rule) in read["mapping"].items():
        metadata[target] = float(rule(header[source.split(".")[1]]))
    return {
        "dtype": data.dtype.name, "shape": list(data.shape), "sha256": hashlib.sha256(data.tobytes()).hexdigest(),
        "axes": [{"name": a["name"], "size": int(a["size"]), "scale": float(a["scale"]), "units": a["units"], "navigate": a["navigate"]}
                 for a in read["axes"]],
        "metadata": metadata,
    }


rows, columns, side = 3, 4, 6
data = ((np.arange(rows * columns * side * side) * 7) % 251).astype(np.uint8).reshape(rows, columns, side, side)
header = {"Beam_energy": 200000, "Camera_length": 1500, "Scan_rotation": 9050, "DP_rotation": 125,
          "Acquisition_time": 45412.695775463, "Note": "CL150mm,precession 0.8°"}
file_writer(str(out / "scan.blo"), {
    "data": data,
    "axes": [
        {"name": "y", "size": rows, "scale": 2.5, "offset": 0.0, "units": "nm", "navigate": True},
        {"name": "x", "size": columns, "scale": 4.0, "offset": 0.0, "units": "nm", "navigate": True},
        {"name": "dy", "size": side, "scale": 0.0125, "offset": 0.0, "units": "cm", "navigate": False},
        {"name": "dx", "size": side, "scale": 0.0125, "offset": 0.0, "units": "cm", "navigate": False},
    ],
    "metadata": {}, "original_metadata": {"blockfile_header": header}, "attributes": {"_lazy": False},
}, navigator=None)
# RosettaSciIO's writer encodes the note as UTF-8 and its reader decodes latin-1; ASTAR's files are latin-1.
whole = bytearray((out / "scan.blo").read_bytes())
note = header["Note"].encode("latin-1")
whole[240:240 + 64] = note.ljust(64, b"\0")
(out / "scan.blo").write_bytes(whole)

start = int.from_bytes(whole[12:16], "little")
(out / "short.blo").write_bytes(whole[: start + 8 * (6 + side * side) + 20])

deep = ((np.arange(2 * 3 * 4 * 4) * 977) % 65521).astype("<u2").reshape(2, 3, 4, 4)
head = bytearray(whole[:4096])
head[6:8] = (0x0103).to_bytes(2, "little")
head[12:16] = (4096 + 16).to_bytes(4, "little")
head[20:22] = (4).to_bytes(2, "little")
head[24:26], head[26:28] = (3).to_bytes(2, "little"), (2).to_bytes(2, "little")
head[240:4096] = b"Software: planted\r\nBlo Bit Depth: 16 bits\r\n".ljust(4096 - 240, b"\0")
frames = b"".join(b"\xaa\x55" + i.to_bytes(4, "little") + p.tobytes() for i, p in enumerate(deep.reshape(6, 4, 4)))
(out / "deep.blo").write_bytes(bytes(head) + bytes(16) + frames)

files = {"scan": truth(out / "scan.blo"), "short": truth(out / "short.blo"),
         "deep": {"dtype": "uint16", "shape": [2, 3, 4, 4], "sha256": hashlib.sha256(deep.tobytes()).hexdigest()}}
(out / "truth.json").write_text(json.dumps({"rosettasciio": rsciio.__version__, "files": files}, indent=1, ensure_ascii=False) + "\n")
