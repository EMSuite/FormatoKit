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
#   strong   2 x 2 scan, uint32 with a saturation value above 65535, counts to match and a masked pixel: RosettaSciIO wraps them, the
#            kit keeps them
#   lines    the patterns of `wide` recorded with two triggers of six images each, no scan shape stored: 2 x 6
#   halted   the nine patterns of `square` as the start of a million triggers of six images: 2 x 6, stopped in its second line
#   series   the same nine as the first of ten triggers of nine images: no line is named, a square
#   beyond   the same nine with two triggers of three images stated: more patterns than the triggers account for, a square
#   stopped  3 x 3 scan of which 5 patterns were written, one of them uncompressed (its filter mask set): the rest read as zeros
#   plain    2 x 2 scan, uint32 without compression, narrowed to uint16: a data file without chunks, and one with a chunk per pattern
#   odd      5 patterns without a scan shape: refused until one is given
#   zstd     bitshuffle with Zstandard: refused
#   short    2 x 2 scan: a pattern, one that decodes to half its size, an uncompressed one, and one never written
#   cut      2 x 2 scan: a pattern, and one stored uncompressed in half its size
#   partial  a scan stated as 4 x 6 whose files hold nine patterns (those of `square`): RosettaSciIO opens it as 3 x 3
#   crowded  a scan stated as 2 x 2 whose files hold five patterns (those of `odd`): refused until a shape is given
#   relay    a soft link in the master that leads to an external link: refused
#   many     the master of a scan in 40 files, more than the reader keeps open (the test writes the files)
#   outside  a link out of the scan's folder: refused
# and three files of a few kilobytes that state sizes no memory holds:
#   sum      two links to 2^62 patterns each; `most` 2^63 - 1 patterns; `tera` 2^20 patterns of 1024 x 1024 pixels, a scan shape
#            of 2^40 numbers and a mask of 2^40 pixels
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


def write_master(name, links, saturation, patterns, scan=None, mask=None, images=None):
    with h5py.File(out / f"{name}_master.h5", "w") as f:
        f["entry/definition"] = b"NXmx"
        detector = f.create_group("entry/instrument/detector")
        detector["description"] = b"Dectris ARINA Si"
        detector["saturation_value"] = np.int64(saturation)
        detector["detectorSpecific/photon_energy"] = 200000.0
        detector["detectorSpecific/data_collection_date"] = b"2026-02-03T14:50:52.341+01:00"
        detector["detectorSpecific/ntrigger"] = np.uint64(patterns // (images or 1))
        if images:
            detector["detectorSpecific/nimages"] = np.uint64(images)
        if mask is not None:
            detector["detectorSpecific/pixel_mask"] = mask
        if scan:
            f["entry/instrument/scanning/n_slow"], f["entry/instrument/scanning/n_fast"] = scan
        group = f.create_group("entry/data")
        for i, link in enumerate(links):
            group[f"data_{i + 1:06d}"] = h5py.ExternalLink(link, "/entry/data/data")


def write(name, data, split, compression, saturation, scan=None, mask=None):
    links = [f"{name}_data_{i + 1:06d}.h5" for i in range(len(split) - 1)]
    write_master(name, links, saturation, len(data), scan, mask)
    for i, link in enumerate(links):
        part = data[split[i]:split[i + 1]]
        with h5py.File(out / link, "w") as d:
            layout = {} if compression is None else {"chunks": (1,) + part.shape[1:], **compression}
            d.create_dataset("entry/data/data", data=part, **layout)


def write_empty(name, shape, dtype, compression):
    write_master(name, [f"{name}_data_000001.h5"], 930, min(shape[0], 1 << 62))
    with h5py.File(out / f"{name}_data_000001.h5", "w") as d:
        return d.create_dataset("entry/data/data", shape=shape, dtype=dtype, chunks=(1,) + shape[1:], **compression) and None


def pin(array):
    return {"dtype": array.dtype.name, "shape": list(array.shape), "sha256": hashlib.sha256(array.tobytes()).hexdigest()}


bitshuffle, lz4 = hdf5plugin.Bitshuffle(cname="lz4"), hdf5plugin.LZ4()
wide = patterns(12, 24, 40, 9000, np.uint32)
wide[:, 3, 5] = 0xFFFFFFFF
mask = np.zeros((24, 40), np.uint32)
mask[3, 5], mask[23, 39] = 20, 2
write("wide", wide, [0, 7, 12], bitshuffle, 16656, scan=(3, 4), mask=mask)
square = patterns(9, 16, 16, 900, np.uint16)
write("square", square, [0, 9], lz4, 930)
with h5py.File(out / "square.h5", "w") as f:
    f.create_group("STEM Metadata").attrs["Pixel Size"] = np.array([0.125])
strong = patterns(4, 16, 16, 100000, np.uint32)
strong[:, 5, 6] = 0xFFFFFFFF
write("strong", strong, [0, 4], bitshuffle, 1 << 20, mask=(strong[0] == 0xFFFFFFFF).astype(np.uint32))
write_master("lines", ["wide_data_000001.h5", "wide_data_000002.h5"], 16656, 12, images=6)
write_master("halted", ["square_data_000001.h5"], 930, 6_000_000, images=6)
write_master("series", ["square_data_000001.h5"], 930, 90, images=9)
write_master("beyond", ["square_data_000001.h5"], 930, 6, images=3)
write("odd", patterns(5, 8, 8, 100, np.uint16), [0, 5], bitshuffle, 930)
write("zstd", patterns(4, 16, 16, 900, np.uint16), [0, 4], hdf5plugin.Bitshuffle(cname="zstd"), 930)
plain = patterns(4, 16, 16, 900, np.uint32)
write("plain", plain, [0, 2, 4], None, 930)
with h5py.File(out / "plain_data_000002.h5", "w") as f:
    f.create_dataset("entry/data/data", data=plain[2:], chunks=(1, 16, 16))
write_empty("stopped", (9, 16, 16), np.uint16, bitshuffle)
with h5py.File(out / "stopped_data_000001.h5", "r+") as f:
    stack, planted = f["entry/data/data"], patterns(5, 16, 16, 900, np.uint16)
    for i in range(4):
        stack[i] = planted[i]
    stack.id.write_direct_chunk((4, 0, 0), planted[4].tobytes(), filter_mask=1)
write_empty("short", (4, 16, 16), np.uint16, bitshuffle)
with h5py.File(out / "short_data_000001.h5", "r+") as f, h5py.File("half", "w", driver="core", backing_store=False) as half:
    stack = f["entry/data/data"]
    stack[0] = planted[0]
    chunk = half.create_dataset("half", data=planted[1][:8], chunks=(8, 16), **bitshuffle).id.read_direct_chunk((0, 0))[1]
    stack.id.write_direct_chunk((1, 0, 0), chunk)
    stack.id.write_direct_chunk((2, 0, 0), planted[2].tobytes(), filter_mask=1)
write_empty("cut", (4, 16, 16), np.uint16, bitshuffle)
with h5py.File(out / "cut_data_000001.h5", "r+") as f:
    f["entry/data/data"][0] = planted[0]
    f["entry/data/data"].id.write_direct_chunk((1, 0, 0), planted[1][:8].tobytes(), filter_mask=1)
write_master("partial", ["square_data_000001.h5"], 930, 24, scan=(4, 6))
write_master("crowded", ["odd_data_000001.h5"], 930, 4, scan=(2, 2))
write_master("relay", [], 930, 9)
with h5py.File(out / "relay_master.h5", "r+") as f:
    f["relay"] = h5py.ExternalLink("square_data_000001.h5", "/entry/data/data")
    f["entry/data/data_000001"] = h5py.SoftLink("/relay")
write_master("many", [f"many_data_{i + 1:06d}.h5" for i in range(40)], 930, 240)
write_master("outside", ["../square_data_000001.h5"], 930, 9)
write_empty("most", (2**63 - 1, 1, 1), np.uint8, {})
write_empty("tera", (2**20, 2**10, 2**10), np.uint16, bitshuffle)
with h5py.File(out / "tera_master.h5", "r+") as f:
    for name in ["n_slow", "n_fast"]:
        f.create_dataset(f"entry/instrument/scanning/{name}", shape=(2**40,), dtype=np.uint32, chunks=(2**20,))
    f.create_dataset("entry/instrument/detector/detectorSpecific/pixel_mask", shape=(2**20, 2**20), dtype=np.uint32, chunks=(1024, 1024))
write_empty("sum", (2**62, 1, 1), np.uint8, {})
write_master("sum", ["sum_data_000001.h5"] * 2, 930, 9)

read = file_reader(str(out / "square_master.h5"))[0]
files = {
    "square": pin(read["data"]) | {"step": float(read["axes"][0]["scale"]), "units": read["axes"][0]["units"]},
    "wide": pin(wide.astype(np.uint16).reshape(3, 4, 24, 40)),
}
for name in ["stopped", "plain"]:
    files[name] = pin(file_reader(str(out / f"{name}_master.h5"))[0]["data"])
files["strong"] = pin(strong.reshape(2, 2, 16, 16))
(out / "truth.json").write_text(json.dumps({"rosettasciio": rsciio.__version__, "files": files}, indent=1) + "\n")
