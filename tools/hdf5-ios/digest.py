"""The dataset lines of Tests/FormatoLoaderTests/FileDigestTests.swift, written with h5py (FormatoKit#196).

    python -I -B tools/hdf5-ios/digest.py <file> ... > h5py.txt
"""
import hashlib
import os
import sys

import h5py
import numpy as np

NAMES = {"i1", "i2", "i4", "i8", "u1", "u2", "u4", "u8", "f4", "f8"}
KIND = {"i": "int", "u": "uint", "f": "float"}


def digest(ds, dtype):
    h = hashlib.sha256()
    if ds.shape == ():
        h.update(np.asarray(ds[()], dtype).tobytes())
    elif 0 not in ds.shape:
        step = max(1, (64 << 20) // (int(np.prod(ds.shape[1:], dtype=np.int64)) * dtype.itemsize))
        for i in range(0, ds.shape[0], step):
            h.update(ds[i:i + step].astype(dtype, copy=False).tobytes())
    return h.hexdigest()


def datasets(group, prefix="", seen=None):
    seen = set() if seen is None else seen
    for name in group:
        if not isinstance(group.get(name, getlink=True), h5py.HardLink):
            continue
        item, path = group[name], f"{prefix}/{name}"
        if isinstance(item, h5py.Dataset):
            yield path, item
        elif isinstance(item, h5py.Group) and item.id.__hash__() not in seen:
            seen.add(item.id.__hash__())
            yield from datasets(item, path, seen)


for file in sys.argv[1:]:
    with h5py.File(file, "r") as f:
        for path, ds in datasets(f):
            if h5py.check_enum_dtype(ds.dtype) or ds.dtype.str[1:] not in NAMES:
                continue
            dtype = ds.dtype.newbyteorder("<")
            name = f"{KIND[dtype.kind]}{dtype.itemsize * 8}"
            print("dataset", os.path.basename(file), path, name, list(ds.shape), digest(ds, dtype), sep="\t")
