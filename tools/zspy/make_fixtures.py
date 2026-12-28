# tools/zspy/make_fixtures.py: writes the .zspy files of FormatoHSPYTests, RosettaSciIO's reading of each, and Zstandard frames
# (FormatoKit#193).
#
#   python -I -B make_fixtures.py <out dir>     (replaces the folder; RosettaSciIO 0.16.0, zarr 2.18.7, numcodecs 0.15.2, zstandard 0.26.0, NumPy 2.5.5)
#
#   map.zspy        a zip archive as `file_writer(store_type="zip")` writes it: an EDS map in chunks of 2 x 3 x 7, with partial ones at
#                   the edges; metadata of every kind (lists of texts, flags, NaN and the infinities, nothing, lists of numbers)
#   scan.zspy       a folder, the default: 3 x 4 patterns of 16 x 16, two chunks without a file (they hold the fill value 7)
#   large.zspy      the same folder in an archive with the 64-bit records of one over 4 GB, and a comment behind them
#   packed.zspy     the same folder in an archive that zip compressed
#   codecs.zspy     a signal of every number type, big-endian ones too, and of every way Blosc packs a chunk that is read here
#   refusals.zspy   what is refused, an experiment each
#   texts.zspy      two lists of one text of 9 MB each, which pack into 7 KB
#   v3.zspy         the root of a store of Zarr format 3
#   frames.bin      Zstandard frames of the reference library: for each the lengths of the frame and of its content (UInt32), the
#                   content's SHA-256, the frame
# truth.json has the layout of Fixtures/reader/reader-truth.json.
import hashlib
import json
import logging
import shutil
import struct
import sys
import time
import warnings
import zipfile
from pathlib import Path

import numcodecs
import numpy as np
import rsciio
import zarr
import zstandard
from numcodecs import Blosc
from rsciio.zspy import file_reader, file_writer
from rsciio.zspy._api import ZspyWriter

warnings.simplefilter("ignore")
logging.disable(logging.CRITICAL)
fixed = time.gmtime(1798416000)
time.localtime = lambda *_: fixed  # zarr stamps every entry of an archive with the time
numcodecs.blosc.use_threads = False  # threads write a chunk's blocks in the order they finish

out = Path(sys.argv[1])
shutil.rmtree(out, ignore_errors=True)
out.mkdir(parents=True)
rng = np.random.default_rng(193)


def axis(name, size, scale, offset, units, navigate):
    return {"_type": "UniformDataAxis", "name": name, "size": size, "scale": scale, "offset": offset, "units": units, "navigate": navigate,
            "is_binned": False}


def signal(title, data, navigation=None, signal_type="", metadata=None):
    navigation = data.ndim - 2 if navigation is None else navigation
    names = ["y", "x"][-navigation:] if navigation else []
    axes = [axis(name, data.shape[n], 0.1 * (n + 1), -0.3 * n, "nm", True) for n, name in enumerate(names)]
    axes += [axis(None, size, 1 / 3, 0.0, None, False) for size in data.shape[navigation:]]
    return {"data": data, "axes": axes, "original_metadata": {}, "learning_results": {}, "models": {},
            "attributes": {"_lazy": False, "ragged": data.dtype == object}, "package_info": {"package": "", "package_version": ""},
            "metadata": {"General": {"title": title}, "Signal": {"signal_type": signal_type}, **(metadata or {})}}


def flatten(tree, prefix=""):  # as tools/hspy-reader/generate.py
    for key, value in tree.items():
        path = prefix + key
        if isinstance(value, dict):
            yield from flatten(value, path + ".")
        elif isinstance(value, str):
            yield {"key": path, "type": "text", "value": value}
        elif isinstance(value, bool):
            yield {"key": path, "type": "flag", "value": value}
        elif isinstance(value, (int, float)):
            yield {"key": path, "type": "number", "value": float(value).hex()}
        elif isinstance(value, list) and all(isinstance(v, str) for v in value):
            yield {"key": path, "type": "texts", "value": value}


def little(data):
    data = np.ascontiguousarray(data)
    return data.astype(np.float32 if data.dtype.kind == "f" and data.itemsize == 2 else data.dtype.newbyteorder("<"))


def reading(path):
    names = sorted(zarr.open(zarr.storage.ZipStore(path, mode="r") if path.is_file() else str(path), mode="r")["Experiments"])
    for name, read in zip(names, file_reader(str(path)), strict=True):
        data, metadata = little(read["data"]), read["metadata"]
        axes = [{"name": a["name"], "size": a["size"], "scale": float(a["scale"]).hex(), "offset": float(a["offset"]).hex(),
                 "units": a["units"] or "", "navigate": a["navigate"]} for a in read["axes"]]
        yield {"name": name, "title": metadata["General"]["title"], "signal_type": metadata["Signal"]["signal_type"],
               "dtype": data.dtype.name, "shape": list(data.shape), "data_sha256": hashlib.sha256(data.tobytes()).hexdigest(),
               "axes": axes, "metadata": list(flatten(metadata))}


files = []


def record(name, refusals=None):
    path = out / name
    entry = {"file": name, "sha256": hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else ""}
    files.append(entry | ({"refusals": refusals} if refusals else {"experiments": list(reading(path))}))


def many(name, signals):
    """One archive with several experiments, each written by RosettaSciIO's writer with its own options."""
    store = zarr.storage.ZipStore(out / name, mode="w")
    root = zarr.open_group(store=store, mode="w")
    root.attrs["file_format"] = "ZSpy"
    root.attrs["file_format_version"] = "3.3"
    for one, options in signals:
        group = root.require_group("Experiments").require_group(one["metadata"]["General"]["title"])
        ZspyWriter(root, one, group, **options).write()
    store.close()


# The files RosettaSciIO's own `file_writer` makes.
counts = rng.poisson(3, (3, 4, 20)).astype(np.uint16)
file_writer(str(out / "map.zspy"), signal("Karte µ/Å", counts, 2, "EDS_TEM", {
    "Acquisition_instrument": {"TEM": {"beam_energy": 200.0, "Stage": {"tilt_alpha": -12.25, "z": 1e-300}, "live": True}},
    "Sample": {"elements": ["Al", "Ünobtainium", ""], "xray_lines": ["Al_Ka"], "thickness": None, "none": [], "description": "Å\n\"µ\" 😀"},
    "Odd": {"nan": float("nan"), "most": float("inf"), "least": float("-inf"), "large": 2**53 + 2, "third": 1 / 3, "numbers": [1, 2, 3],
            "pair": ("a", "b"), "nested": [["a"], ["b"]]},
}), chunks=(2, 3, 7), store_type="zip")
record("map.zspy")
scan = rng.poisson(0.2, (3, 4, 16, 16)).astype(np.uint16)
scan[0:2, 2:4] = scan[2, 0:2] = 7
file_writer(str(out / "scan.zspy"), signal("scan", scan, signal_type="electron_diffraction"), chunks=(2, 2, 16, 16), fill_value=7)
shutil.rmtree(out / "scan.zspy/Experiments/scan/data/0/1")
(out / "scan.zspy/Experiments/scan/data/1/0/0/0").unlink()
assert np.array_equal(file_reader(str(out / "scan.zspy"))[0]["data"], scan)
record("scan.zspy")
limit, zipfile.ZIP64_LIMIT = zipfile.ZIP64_LIMIT, 100
with zipfile.ZipFile(out / "large.zspy", "w") as large, zipfile.ZipFile(out / "packed.zspy", "w", zipfile.ZIP_DEFLATED) as packed:
    for path in sorted((out / "scan.zspy").rglob("*")):
        if path.is_file():
            entry = zipfile.ZipInfo(str(path.relative_to(out / "scan.zspy")), fixed[:6])
            large.writestr(entry, path.read_bytes())
            packed.writestr(zipfile.ZipInfo(entry.filename, fixed[:6]), path.read_bytes(), zipfile.ZIP_DEFLATED)
    large.comment = b"from tools/zspy"
zipfile.ZIP64_LIMIT = limit
data = bytearray((out / "large.zspy").read_bytes())  # zipfile repeats the numbers in the old end record, where they would not fit
end = data.rfind(b"PK\5\6")
data[end + 8 : end + 20] = b"\xff" * 12
(out / "large.zspy").write_bytes(data)
record("large.zspy")

# Every type, then every packing.
smooth = np.add.outer(np.arange(2 * 3 * 12), np.arange(40)).reshape(2, 3, 12, 40)
types = {}
for name in ["|i1", "|u1", "<i2", "<u2", "<i4", "<u4", "<i8", "<u8", "<f2", "<f4", "<f8", ">i2", ">u2", ">i4", ">u8", ">f2", ">f4", ">f8"]:
    data = smooth * (0.37 if name[1] == "f" else 1)
    if name[1] == "i":
        data = data - 40
    data = data.astype(name)
    if name[1:] in ["i8", "u8"]:
        data[0, 0, 0, :2] = np.iinfo(name).max, np.iinfo(name).min
    if name[1] == "f":
        data[0, 0, 0, :5] = np.nan, np.inf, -np.inf, -0.0, np.finfo(name).tiny / 4
    types[name.replace("<", "little ").replace(">", "big ").replace("|", "byte ")] = data
default = {"compressor": Blosc("zstd", 1, Blosc.SHUFFLE)}
noise = rng.integers(0, 65536, (2, 3, 12, 40), dtype=np.uint16)
tall = rng.poisson(4, (3, 400)).astype(np.uint32)
packings = [
    ("lz4", tall, {"compressor": Blosc("lz4", 5, Blosc.SHUFFLE)}),  # one stream for each byte of an element
    ("lz4 blocks", rng.poisson(0.05, (5, 4000)).astype(np.uint32), {"compressor": Blosc("lz4", 5, Blosc.SHUFFLE, blocksize=1024), "chunks": (5, 4000)}),
    ("lz4hc bits", tall, {"compressor": Blosc("lz4hc", 9, Blosc.BITSHUFFLE)}),
    ("zstd bits", tall, {"compressor": Blosc("zstd", 3, Blosc.BITSHUFFLE), "chunks": (1, 400)}),
    ("zstd bits odd", tall[:, :43], {"compressor": Blosc("zstd", 3, Blosc.BITSHUFFLE), "chunks": (1, 43)}),  # not in whole bytes of bits
    ("zstd blocks", tall, {"compressor": Blosc("zstd", 9, Blosc.SHUFFLE, blocksize=1024), "chunks": (2, 300)}),
    ("zstd plain", tall, {"compressor": Blosc("zstd", 9, Blosc.NOSHUFFLE)}),
    ("stored", tall, {"compressor": Blosc("zstd", 0)}),
    ("noise", noise, default),  # does not shrink
    ("raw", tall, {"compressor": None, "chunks": (2, 300)}),
    ("line", tall[0], default | {"chunks": (150,)}),
    ("slashes", tall, default | {"chunks": (2, 300), "dimension_separator": "/"}),
]
many("codecs.zspy", [(signal(name, data), default) for name, data in types.items()] + [
    (signal(name, data, max(0, data.ndim - 2)), options) for name, data, options in packings])
record("codecs.zspy")

small = np.arange(24, dtype=np.uint16).reshape(4, 6)
ragged = np.empty(2, object)
ragged[0], ragged[1] = np.arange(3), np.arange(5)
bent = signal("bent", small)
bent["axes"][0] = {"_type": "DataAxis", "name": "E", "axis": np.arange(4.0) ** 2, "units": "eV", "navigate": False, "is_binned": False}
refused = [
    (bent, default, "nonUniformAxis"),
    (signal("bool", small > 4), default, "unsupportedStoredType"),
    (signal("complex", small.astype(np.complex64)), default, "complexData"),
    (signal("delta", small), default | {"filters": [numcodecs.Delta("<u2")]}, "unreadable"),
    (signal("fortran", small), default | {"order": "F"}, "unreadable"),
    (signal("ragged", ragged, 1), default, "raggedSignal"),
    (signal("zlib", small), {"compressor": numcodecs.Zlib()}, "unreadable"),
    # Inside Blosc: told only by the first chunk.
    (signal("blosclz", tall), {"compressor": Blosc("blosclz", 9)}, "read"),
    (signal("inner zlib", tall), {"compressor": Blosc("zlib", 9)}, "read"),
]
many("refusals.zspy", [(one, options) for one, options, _ in refused])
record("refusals.zspy", {one["metadata"]["General"]["title"]: case for one, _, case in refused})
many("texts.zspy", [(signal("texts", small, metadata={"Long": {"a": ["a" * 9_000_000], "b": ["b" * 9_000_000]}}), default)])
(out / "v3.zspy").mkdir()
(out / "v3.zspy/zarr.json").write_text('{"zarr_format": 3, "node_type": "group", "attributes": {"file_format": "ZSpy"}}\n')


# Frames: every kind of block, table and literals the library writes.
def words(n):
    return b"".join([b"the ", b"quick ", b"brown fox ", b"jumps", b" over\n"][k] for k in rng.integers(0, 5, n // 4 + 1))[:n]


def rare(n, rate=0.03):
    return rng.poisson(rate, n).astype(np.uint8).tobytes()


def frame(data, level=3, **options):
    return zstandard.ZstdCompressor(level=level, **options).compress(data)


def flushed(parts, level=3):
    stream = zstandard.ZstdCompressor(level=level).compressobj()
    return b"".join(stream.compress(part) + stream.flush(zstandard.COMPRESSOBJ_FLUSH_BLOCK) for part in parts) + stream.flush()


frames = []
for n in [1, 5, 63, 255, 256, 1000, 20000, 131072, 131073, 300000]:
    frames += [(frame(d, level), d) for d, level in [(words(n), 19), (rare(n), 1), (bytes([7]) * n, 3)]]
for d, level in [(rng.bytes(300), 3), (rng.bytes(300), -5), (rng.poisson(20, 3000).astype("<u2").tobytes(), 1),
                 (rng.poisson(3, 4000).astype(np.uint8).tobytes(), 9), (rng.integers(0, 2, 3000, np.uint8).tobytes(), 3),
                 (rng.integers(100, 250, 900, np.uint8).tobytes(), 3), (rng.normal(size=1500).cumsum().astype("<f4").tobytes(), 5),
                 (rng.integers(0, 16, 20000, np.uint8).tobytes(), 1),  # more than 16383 literals
                 (rng.bytes(40) * 100, 3), (rng.bytes(5) * 900, 3), (rng.bytes(3000) * 3, 3)]:
    frames.append((frame(d, level), d))
d = rng.bytes(100)
d += d[:50] + d[51:]  # a match right after a match, one byte nearer
frames.append((frame(d, 13), d))
d = words(5000)
frames.append((frame(d, write_checksum=True), d))
frames.append((frame(d, write_content_size=False), d))
frames.append((frame(d[:3000]) + struct.pack("<II", 0x184D2A53, 5) + b"hello" + frame(d[3000:]), d))
for level in [1, 3, 12]:  # small blocks that use the tables of the ones before
    parts = [words(1500) if k % 3 else rng.poisson(2, 1500).astype(np.uint8).tobytes() for k in range(12)]
    frames.append((flushed(parts, level), b"".join(parts)))
with open(out / "frames.bin", "wb") as f:
    for packed, data in frames:
        assert zstandard.ZstdDecompressor().decompressobj(read_across_frames=True).decompress(packed) == data
        f.write(struct.pack("<II", len(packed), len(data)) + hashlib.sha256(data).digest() + packed)

versions = {"rosettasciio": rsciio.__version__, "zarr": zarr.__version__, "numcodecs": numcodecs.__version__,
            "zstandard": zstandard.__version__, "zstd": ".".join(map(str, zstandard.ZSTD_VERSION)), "numpy": np.__version__}
(out / "truth.json").write_text(json.dumps({"versions": versions, "files": files, "frames": len(frames)}, indent=1, ensure_ascii=False) + "\n")
