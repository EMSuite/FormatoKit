# tools/arina/make_fixtures.py — writes the DECTRIS ARINA scans of FormatoArinaTests and RosettaSciIO's reading of each
# (FormatoKit#95).
#
#   python -I -B make_fixtures.py <out dir>        (RosettaSciIO 0.16.0, h5py, hdf5plugin 7.1.0)
#
# Planted after the layout of real files (Zenodo 24289982, 8320619 and 24444990; none of their data is copied): a master file
# whose external links name the data files, one pattern per chunk. RosettaSciIO reads square patterns only and always casts uint32
# to uint16, so it is the truth for `square`; `wide` is the planted array with that cast, `strong` the planted array.
#   wide     3 x 4 scan in two data files (7 + 5 patterns), uint32 behind bitshuffle + LZ4, the scan shape stored by the detector
#            and one masked pixel (2^32 - 1). Patterns 24 rows x 40 columns, so no axis can be swapped
#   square   3 x 3 scan, uint16 behind LZ4 (filter 32004), no scan shape stored, and the companion `square.h5` with the scan step
#   strong   2 x 2 scan, uint32 with a saturation value above 65535 and counts to match: RosettaSciIO wraps them, the kit keeps them
#   odd      5 patterns without a scan shape: refused until one is given
import hashlib
import json
import sys
from pathlib import Path

import h5py
import hdf5plugin
import numpy as np
import rsciio
from rsciio.arina import file_reader

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)


def patterns(count, height, width, top, dtype):
    y, x = np.mgrid[0:height, 0:width]
    frames = []
    for n in range(count):
        disc = (y - height / 2 - n % 3) ** 2 + (x - width / 2 + n % 4) ** 2 < 25
        frames.append((x + 2 * y + 5 * n) % 7 + disc * (top - 3 * n))
    return np.stack(frames).astype(dtype)


def write(name, data, split, compression, saturation, scan=None):
    with h5py.File(out / f"{name}_master.h5", "w") as f:
        f["entry/definition"] = b"NXmx"
        detector = f.create_group("entry/instrument/detector")
        detector["description"] = b"Dectris ARINA Si"
        detector["saturation_value"] = np.int64(saturation)
        detector["detectorSpecific/photon_energy"] = 200000.0
        detector["detectorSpecific/data_collection_date"] = b"2026-02-03T14:50:52.341+01:00"
        detector["detectorSpecific/ntrigger"] = np.uint64(len(data))
        if scan:
            f["entry/instrument/scanning/n_slow"], f["entry/instrument/scanning/n_fast"] = scan
        group = f.create_group("entry/data")
        for i in range(len(split) - 1):
            file = f"{name}_data_{i + 1:06d}.h5"
            group[f"data_{i + 1:06d}"] = h5py.ExternalLink(file, "/entry/data/data")
            part = data[split[i]:split[i + 1]]
            with h5py.File(out / file, "w") as d:
                d.create_dataset("entry/data/data", data=part, chunks=(1,) + part.shape[1:], **compression)


def pin(array):
    return {"dtype": array.dtype.name, "shape": list(array.shape), "sha256": hashlib.sha256(array.tobytes()).hexdigest()}


bitshuffle, lz4 = hdf5plugin.Bitshuffle(cname="lz4"), hdf5plugin.LZ4()
wide = patterns(12, 24, 40, 9000, np.uint32)
wide[:, 3, 5] = 0xFFFFFFFF
write("wide", wide, [0, 7, 12], bitshuffle, 16656, scan=(3, 4))
square = patterns(9, 16, 16, 900, np.uint16)
write("square", square, [0, 9], lz4, 930)
with h5py.File(out / "square.h5", "w") as f:
    f.create_group("STEM Metadata").attrs["Pixel Size"] = np.array([0.125])
strong = patterns(4, 16, 16, 100000, np.uint32)
write("strong", strong, [0, 4], bitshuffle, 1 << 20)
write("odd", patterns(5, 8, 8, 100, np.uint16), [0, 5], bitshuffle, 930)

read = file_reader(str(out / "square_master.h5"))[0]
files = {
    "square": pin(read["data"]) | {"step": float(read["axes"][0]["scale"]), "units": read["axes"][0]["units"]},
    "wide": pin(wide.astype(np.uint16).reshape(3, 4, 24, 40)),
}
files["strong"] = pin(strong.reshape(2, 2, 16, 16))
(out / "truth.json").write_text(json.dumps({"rosettasciio": rsciio.__version__, "files": files}, indent=1) + "\n")
