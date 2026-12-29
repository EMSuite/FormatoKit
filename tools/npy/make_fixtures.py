# tools/npy/make_fixtures.py — writes the NumPy files of FormatoNPYTests and what numpy.load and RosettaSciIO return for each
# (FormatoKit#194).
#
#   python -I -B make_fixtures.py <out dir>        (NumPy 2.5.5, RosettaSciIO 0.16.0)
#
#   scan      2 x 3 patterns of 5 x 7, uint16
#   big       the same values, big-endian
#   order4    2 x 3 patterns of 4 x 5, big-endian float64
#   stack     6 patterns of 5 x 7, float32
#   half      every kind of float16: zeros, subnormal, largest, infinite and not a number
#   half_big  the same, big-endian
#   mask      a bool image
#   signed    int8; `wide64` big-endian int64 beyond 2^53
#   version2  a header of format 2.0; `version3` of format 3.0
#   single    1 x 1 patterns of 5 x 7: the dimensions of length 1 stay
#   turned    `scan` transposed, 7 x 5 x 3 x 2, which NumPy saves in Fortran order: given as `scan` again
#   turned3   `stack` transposed, 7 x 5 x 6; `turned2` an image of 5 x 7 in Fortran order: given as it is
# and files that are refused: complex, record, objects, line (one dimension), empty.
import hashlib
import json
import sys
from pathlib import Path

import numpy as np
import rsciio
from rsciio.numpy import file_reader

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
rng = np.random.default_rng(194)
scan = rng.integers(0, 65536, (2, 3, 5, 7), dtype=np.uint16)
half = np.array([[0x0000, 0x8000, 0x0001, 0x83FF, 0x0400, 0x3C00], [0x3555, 0xC248, 0x7BFF, 0x7C00, 0xFC00, 0x7E01]], np.uint16).view(np.float16)
arrays = {
    "scan": scan,
    "big": scan.astype(">u2"),
    "order4": rng.normal(size=(2, 3, 4, 5)).astype(">f8"),
    "stack": rng.normal(size=(6, 5, 7)).astype(np.float32),
    "half": half,
    "half_big": half.astype(">f2"),
    "mask": rng.random((4, 9)) > 0.5,
    "signed": rng.integers(-128, 128, (3, 4), dtype=np.int8),
    "wide64": np.array([[-(2**63), 2**63 - 1, 2**53 + 1], [0, -1, 1]], dtype=">i8"),
    "single": scan[:1, :1],
    "turned": scan.T,
    "turned2": np.asfortranarray(scan[1, 1]).astype(">u2", order="F"),
}
arrays["turned3"] = arrays["stack"].T
for name, array in arrays.items():
    np.save(out / f"{name}.npy", array)
for version in [2, 3]:
    with open(out / f"version{version}.npy", "wb") as f:
        np.lib.format.write_array(f, scan[0], version=(version, 0))
    arrays[f"version{version}"] = scan[0]
assert all(np.load(out / f"{name}.npy").flags.f_contiguous for name in ["turned", "turned2", "turned3"])
np.save(out / "complex.npy", np.ones((2, 3), np.complex64))
np.save(out / "record.npy", np.zeros((2, 3), [("shape", "<u2"), ("b", "<f4")]))
np.save(out / "objects.npy", np.array([[{}, None]], dtype=object), allow_pickle=True)
np.save(out / "line.npy", np.arange(5.0))
np.save(out / "empty.npy", np.zeros((0, 4, 4), np.uint16))

truth = {}
for name, array in arrays.items():
    read = np.load(out / f"{name}.npy")
    assert np.array_equal(read, array, equal_nan=read.dtype.kind == "f")
    for lazy in [False, True]:
        rosetta = np.asarray(file_reader(str(out / f"{name}.npy"), lazy=lazy)[0]["data"])
        if lazy and name.startswith("turned"):  # RosettaSciIO 0.16.0 passes over the order here
            assert rosetta.shape == read.shape and not np.array_equal(rosetta, read), name
            continue
        assert rosetta.dtype == read.dtype and rosetta.tobytes() == read.tobytes(), name
    given = {"f2": np.float32, "b1": np.uint8}.get(read.dtype.str[1:], read.dtype.newbyteorder("<"))
    values = (read.T if name in ["turned", "turned3"] else read).astype(given)
    truth[name] = {"stored": read.dtype.str, "dtype": np.dtype(given).name, "shape": list(read.shape), "given": list(values.shape),
                   "sha256": hashlib.sha256(values.tobytes()).hexdigest()}
(out / "truth.json").write_text(json.dumps({"numpy": np.__version__, "rosettasciio": rsciio.__version__, "files": truth}, indent=1) + "\n")
