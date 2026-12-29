#!/usr/bin/env python3
"""Small HDF5 files, one for each kind of index the library has, for every-byte.c (EMSuite/FormatoKit#214).

    small-files.py <folder>          needs h5py (made with 3.16.0)
"""
import sys
from pathlib import Path

import h5py
import numpy as np

folder = Path(sys.argv[1])
folder.mkdir(parents=True, exist_ok=True)


def new(name, **options):
    return h5py.File(folder / name, "w", libver="latest", **options)


square = np.arange(64, dtype="u2").reshape(8, 8)
line = np.arange(1200, dtype="u1")
datasets = {
    "single-chunk": (square, dict(chunks=(8, 8), compression="gzip")),
    "fixed-array": (square, dict(chunks=(4, 4))),
    "fixed-array-gzip": (square, dict(chunks=(4, 4), compression="gzip")),
    "fixed-array-paged": (line, dict(chunks=(1,))),  # more than one page of 1024
    "extensible-array": (square, dict(chunks=(4, 4), maxshape=(None, 8))),
    "extensible-array-gzip": (square, dict(chunks=(4, 4), maxshape=(None, 8), compression="gzip")),
    "extensible-array-super-blocks": (line[:700], dict(chunks=(1,), maxshape=(None,))),
    "tree": (square, dict(chunks=(4, 4), maxshape=(None, None))),
    "tree-gzip": (square, dict(chunks=(4, 4), maxshape=(None, None), compression="gzip")),
    "tree-deep": (line[:400].reshape(20, 20), dict(chunks=(1, 1), maxshape=(None, None))),
}
for name, (data, options) in datasets.items():
    with new(name + ".h5") as file:
        file.create_dataset("d", data=data, **options)

with new("group.h5", track_order=True) as file:  # links in a heap with two trees
    for i in range(12):
        file.create_group(f"g{i}")

with new("attributes.h5", track_order=True) as file:  # attributes in a heap with two trees, one of them 'huge'
    group = file.create_group("g", track_order=True)
    for i in range(12):
        group.attrs[f"a{i}"] = i
    group.attrs["big"] = np.zeros(70000, "u1")

with new("variable-length.h5") as file:
    file.create_dataset("s", data=["one", "two", "three"], dtype=h5py.string_dtype())
    file.create_dataset("v", (3,), dtype=h5py.vlen_dtype("i4"))[0] = [1, 2, 3]
    file["g"] = h5py.SoftLink("/s")
    file["s"].attrs["r"] = file["v"].ref
    file["s"].attrs["w"] = ["x", "yy"]
    file.create_dataset("e", data=[0, 1], dtype=h5py.enum_dtype({"A": 0, "B": 1}, basetype="i1"))
    file.create_dataset("c", data=np.zeros(3, dtype=[("a", "f4"), ("b", "i2", (2,)), ("t", "S3")]))

with new("free-space.h5", fs_strategy="fsm", fs_persist=True) as file:  # keeps the list of its free space
    for i in range(4):
        file[f"x{i}"] = np.zeros(100 + i * 50)
    del file["x1"], file["x2"]
