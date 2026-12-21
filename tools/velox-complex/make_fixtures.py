#!/usr/bin/env python3
"""Velox's complex images (DPC, half FFT; FormatoKit#204): the planted files and RosettaSciIO's reading of them and of its public ones.

    python3 -I -B tools/velox-complex/make_fixtures.py <dir with the public files>   (RosettaSciIO 0.16.0, NumPy 2.5, h5py 3.16)

writes Tests/FormatoEMDTests/Fixtures/velox-complex/: the two planted files, a copy of RosettaSciIO's four public files that hold a
complex image (`rsciio/tests/data/emd` in its repository; their sha256 are checked against its registry.txt), and
`velox-complex-truth.json`.

  planted.emd    compounds of RosettaSciIO's three dtypes: a DPC stack chunked by frame, a half-even FFT, a half-odd FFT stack in one
                 chunk, and a DPC image of a negative zero, infinities and NaN; and a uint16 image beside them
  refused.emd    compounds that are none of the three (other names, big-endian, float64, the members swapped, a third member):
                 RosettaSciIO returns a structured array, the kit refuses the image by name

The truth is `rsciio.emd.file_reader(select_type="images")`: per image the dtype, shape, sha256 of its little-endian bytes, title and
axes (as Python's repr). `stored_sha256` is that of the stored bytes in RosettaSciIO's (frame, y, x) order, read with h5py; the
script stops unless the two are equal for every image but the special values, where `real + 1j * imag` changes the real part.
"""
import hashlib
import json
import sys
import tempfile
from pathlib import Path

import h5py
import numpy as np
import rsciio
from rsciio.emd import file_reader

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "Tests" / "FormatoEMDTests" / "Fixtures" / "velox-complex"
PUBLIC = {
    "FFTComplexEven.emd": "a71a041115f9bacd17a402b0f2915456540ad759091bedcc3280201277432760",
    "FFTComplexOdd.emd": "29e8e207caae04df4aa0b31a5e8784525b808f89bb568fb3398c888f699fd2a3",
    "fei_example_complex_fft.emd": "eec20bd422428dc498334143e2a721aa793e79f399bfe16c21cb8b0313ff0c07",
    "fei_example_dpc_titles.emd": "c06422c623e7a7b18ed8864c99d34590488b98fef85423ac33e1ea10bef66b2f",
}
SPECIAL = ("planted.emd", "d-special")
ROWS = 4096


def pair(real, imag, kind="<f4"):
    return np.dtype([(real, kind), (imag, kind)])


DPC = pair("realFloat", "imagFloat")
EVEN = pair("realFloatHalfEven", "imagFloatHalfEven")
ODD = pair("realFloatHalfOdd", "imagFloatHalfOdd")


def metadata(name):
    doc = {
        "BinaryResult": {"Detector": name, "DetectorIndex": "0", "PixelSize": {"width": "2.5e-10", "height": "4e-10"},
                         "Offset": {"x": "7e-10", "y": "-3e-10"}, "PixelUnitX": "m", "PixelUnitY": "m"},
        "Detectors": {"Detector-0": {"DetectorName": name, "DetectorType": "ScanningDetector"}},
        "Acquisition": {"AcquisitionStartDatetime": {"DateTime": "1600000000"}},
        "Optics": {"AccelerationVoltage": "200000"}, "Scan": {"FrameTime": "0.5"},
    }
    raw = json.dumps(doc).encode()
    return np.frombuffer(raw + b"\0" * (ROWS - len(raw)), dtype=np.uint8).reshape(ROWS, 1)


def compound(dtype, shape, seed):
    """Distinct finite values, the two parts of other sizes and signs."""
    n = int(np.prod(shape))
    a = np.zeros(n, dtype)
    k = np.arange(n) + seed
    a[dtype.names[0]] = (k * 0.3 - 1.7) * 1e3
    for name in dtype.names[1:]:
        a[name] = 0.01 - k * 0.7
    return a.reshape(shape)


def write(path, images):
    with h5py.File(path, "w") as f:
        f.create_dataset("Version", data=[json.dumps({"version": "11", "format": "Velox"})], dtype=h5py.string_dtype())
        for gid, (data, chunks) in images.items():
            g = f.create_group(f"Data/Image/{gid}")
            g.create_dataset("Data", data=data, chunks=chunks, track_times=False)
            g.create_dataset("Metadata", data=metadata("det-" + gid), track_times=False)


def planted(path):
    special = np.zeros(6, DPC)
    special["realFloat"] = [-0.0, 1.5, 2.5, np.nan, -np.inf, 3.5]
    special["imagFloat"] = [1.0, np.inf, np.nan, 2.0, -0.0, -1.0]
    write(path, {
        "a-dpc-stack": (compound(DPC, (3, 5, 3), 1), (3, 5, 1)),
        "b-fft-even": (compound(EVEN, (4, 3, 1), 100), None),
        "c-fft-odd": (compound(ODD, (5, 2, 2), 200), (5, 2, 2)),
        "d-special": (special.reshape(2, 3, 1), None),
        "e-counts": ((np.arange(12, dtype=np.uint16) * 5461).reshape(3, 4, 1), None),
    })


def refused(path):
    write(path, {
        "a-names": (compound(pair("real", "imag"), (2, 3, 1), 1), None),
        "b-big-endian": (compound(pair("realFloat", "imagFloat", ">f4"), (2, 3, 1), 1), None),
        "c-float64": (compound(pair("realFloat", "imagFloat", "<f8"), (2, 3, 1), 1), None),
        "d-swapped": (compound(pair("imagFloat", "realFloat"), (2, 3, 1), 1), None),
        "e-three": (compound(np.dtype(DPC.descr + [("more", "<f4")]), (2, 3, 1), 1), None),
    })


def sha(a):
    return hashlib.sha256(np.ascontiguousarray(a).tobytes()).hexdigest()


def truth(path, name):
    out = []
    with h5py.File(path) as f:
        signals = file_reader(str(path), select_type="images")
        ids = list(f["Data/Image"])
        assert len(ids) == len(signals), name
        for gid, s in zip(ids, signals):
            data = s["data"]
            record = {"id": gid, "dtype": str(data.dtype) if data.dtype.names is None else "structured", "shape": list(data.shape)}
            if data.dtype.names is None:
                stored = np.moveaxis(f[f"Data/Image/{gid}/Data"][()], 2, 0).reshape(data.shape)
                record |= {"sha256": sha(data), "stored_sha256": sha(stored), "title": s["metadata"]["General"].get("title"),
                           "axes": [{"name": a["name"], "size": a["size"], "scale": repr(float(a["scale"])),
                                     "offset": repr(float(a["offset"])), "units": str(a["units"]), "navigate": a["navigate"]}
                                    for a in s["axes"]]}
                assert (record["sha256"] == record["stored_sha256"]) == ((name, gid) != SPECIAL), (name, gid)
            out.append(record)
    return out


def main():
    assert rsciio.__version__ == "0.16.0", rsciio.__version__
    OUT.mkdir(parents=True, exist_ok=True)
    for name, want in PUBLIC.items():
        raw = (Path(sys.argv[1]) / name).read_bytes()
        assert hashlib.sha256(raw).hexdigest() == want, name
        (OUT / name).write_bytes(raw)
    for name, make in (("planted.emd", planted), ("refused.emd", refused)):
        make(OUT / name)
        with tempfile.TemporaryDirectory() as again:
            make(Path(again) / name)
            assert (Path(again) / name).read_bytes() == (OUT / name).read_bytes(), f"{name} is not reproducible"
    files = {name: truth(OUT / name, name) for name in [*PUBLIC, "planted.emd", "refused.emd"]}
    (OUT / "velox-complex-truth.json").write_text(
        json.dumps({"generator": "tools/velox-complex/make_fixtures.py", "rosettasciio": rsciio.__version__, "files": files},
                   indent=1, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
