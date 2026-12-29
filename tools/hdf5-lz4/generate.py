"""LZ4 and bitshuffle fixture and pins for FormatoHDF5's LZ4Filters.swift (FormatoKit#95).

    python -I -B tools/hdf5-lz4/generate.py <out dir>        (h5py 3.16.0, hdf5plugin 7.1.0)

hdf5plugin's own filters write lz4.h5 (HDF5 filters 32008, bitshuffle, and 32004, LZ4; the ones DECTRIS detectors use), and
pins.json records how h5py reads each dataset back: shape, type, SHA-256 of its little-endian bytes, and a slab.

The datasets cover what the decoders meet: detector-like counts in 1, 2, 4 and 8 bytes; element counts that leave a short last
block and up to seven elements stored as they are; blocks of a chosen size; bitshuffle without compression; noise, which LZ4
stores uncompressed; and a constant chunk (references that overlap their own output).

short.h5 is damaged on purpose: two frames per chunk, the first chunk a valid one that decodes to a quarter of a frame, once per
filter; and one frame per chunk, the first stored uncompressed and too short. h5py returns memory behind them.

large.h5 holds 120 frames of 256 x 256, 40 to a chunk of 5 MiB: two decoded chunks are more than HDF5 keeps on its own. Frame n is
zero but for its pixel (3, 5), which is n + 1.
"""
import hashlib
import json
import pathlib
import sys

import h5py
import hdf5plugin
import numpy as np

out = pathlib.Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
rng = np.random.default_rng(95)
y, x = np.mgrid[0:61, 0:67]
disc = (y - 30) ** 2 + (x - 33) ** 2 < 100
counts = np.stack([rng.poisson(2 + 300 * disc) for _ in range(3)])
shuffle, lz4 = hdf5plugin.Bitshuffle, hdf5plugin.LZ4
datasets = {
    "shuffled_u8": (np.minimum(counts, 255).astype(np.uint8), shuffle(cname="lz4")),
    "shuffled_u16": (counts.astype(np.uint16), shuffle(cname="lz4")),
    "shuffled_u32": (counts.astype(np.uint32) * 70001, shuffle(cname="lz4")),
    "shuffled_f64": (counts.astype(np.float64) / 7, shuffle(cname="lz4")),
    "shuffled_blocks": (counts.astype(np.uint16), shuffle(nelems=256, cname="lz4")),
    "shuffled_only": (counts.astype(np.uint16), shuffle(cname="none")),
    "shuffled_noise": (rng.integers(0, 1 << 16, (2, 40, 50)).astype(np.uint16), shuffle(cname="lz4")),
    "lz4_u16": (counts.astype(np.uint16), lz4()),
    "lz4_blocks": (counts.astype(np.uint32), lz4(nbytes=1000)),
    "lz4_noise": (rng.integers(0, 256, (2, 64, 64)).astype(np.uint8), lz4()),
    "lz4_constant": (np.full((1, 128, 128), 7, np.uint16), lz4()),
}


def sha(a):
    return hashlib.sha256(np.ascontiguousarray(a.astype(a.dtype.newbyteorder("<"), copy=False)).tobytes()).hexdigest()


with h5py.File(out / "lz4.h5", "w") as f:
    for name, (data, compression) in datasets.items():
        f.create_dataset(name, data=data, chunks=(1,) + data.shape[1:], **compression)
pins = {}
with h5py.File(out / "lz4.h5") as f:
    for name, (data, _) in datasets.items():
        read = f[name][...]
        assert (read == data).all()
        start, count = [0, 5, 7], [1, 20, 30]
        slab = f[name][0:1, 5:25, 7:37]
        pins[name] = {"shape": list(read.shape), "dtype": read.dtype.name, "sha256": sha(read),
                      "slab": {"start": start, "count": count, "sha256": sha(slab)}, "filter": int(f[name].id.get_create_plist().get_filter(0)[0])}
(out / "pins.json").write_text(json.dumps({"h5py": h5py.__version__, "hdf5plugin": hdf5plugin.version, "datasets": pins}, indent=1) + "\n")

frames = np.arange(1024, dtype=np.uint16).reshape(4, 16, 16)
with h5py.File(out / "short.h5", "w") as f, h5py.File("quarter", "w", driver="core", backing_store=False) as quarter:
    for name, compression in {"shuffled": shuffle(cname="lz4"), "lz4": lz4()}.items():
        chunk = quarter.create_dataset(name, data=frames[0, :4], chunks=(4, 16), **compression).id.read_direct_chunk((0, 0))[1]
        pairs = f.create_dataset(name, shape=frames.shape, dtype=frames.dtype, chunks=(2, 16, 16), **compression)
        pairs.id.write_direct_chunk((0, 0, 0), chunk)
        pairs[2:] = frames[2:]
    bare = f.create_dataset("bare", shape=frames.shape, dtype=frames.dtype, chunks=(1, 16, 16), **lz4())
    bare.id.write_direct_chunk((0, 0, 0), frames[0, :4].tobytes(), filter_mask=1)
    bare[1:] = frames[1:]

large = np.zeros((120, 256, 256), np.uint16)
large[:, 3, 5] = np.arange(1, 121)
with h5py.File(out / "large.h5", "w") as f:
    # Blocks of 64 Ki elements keep the file small: LZ4 packs at most 255 to one, and each block starts anew.
    f.create_dataset("shuffled", data=large, chunks=(40, 256, 256), **shuffle(nelems=65536, cname="lz4"))
