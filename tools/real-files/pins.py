#!/usr/bin/env python3
"""What the Python readers make of every microscope file in a folder, for the RealFilesTests of the kit's test targets.

    References/venv/bin/python -I -B tools/real-files/pins.py FOLDER
    FORMATO_REAL_FILES=FOLDER swift test -c release --filter RealFiles

Reads every .dm3, .dm4, .tif, .tiff, .rpl and .bmp under FOLDER and writes FOLDER/real-files-pins.json: per file its reference's
signals (shape, type, SHA-256 of the values little-endian, axes) or the error it raises. RosettaSciIO 0.16.0 is the reference for
DM, TIFF and Ripple, Pillow for BMP. An EELS signal also gets the SHA-256 of its values as float32 with the energy axis last, the
order `DM4EELSSpectrumImage` holds. Of an array over 512 MB three slabs of the first axis are pinned, not the whole.
Neither the files nor the pins belong in the repository. sources.tsv lists public files to try, with their licences:

    python3 -I -B tools/real-files/pins.py --download FOLDER
"""
import hashlib
import json
import logging
import pathlib
import sys
import urllib.request
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor

NAME = "real-files-pins.json"
KINDS = {".dm3": "dm", ".dm4": "dm", ".tif": "tiff", ".tiff": "tiff", ".rpl": "ripple", ".bmp": "bmp"}
LARGE = 512 << 20


def sha(data):
    return hashlib.sha256(data).hexdigest()


def little(a):
    import numpy as np
    a = np.ascontiguousarray(a)
    return a.astype(a.dtype.newbyteorder("<"), copy=False)


def signal(d):
    import numpy as np
    data = d["data"]
    axes = [{"name": str(a.get("name")), "size": int(a["size"]), "scale": float(a["scale"]), "offset": float(a["offset"]),
             "units": a.get("units") if isinstance(a.get("units"), str) else ""} for a in d["axes"]]
    out = {"shape": [int(n) for n in data.shape], "dtype": str(data.dtype.newbyteorder("=")), "axes": axes}
    if data.nbytes > LARGE:
        n = data.shape[0]
        out["slabs"] = {str(i): sha(little(data[i]).tobytes()) for i in (0, n // 2, n - 1)}
        return out
    out["sha256"] = sha(little(data).tobytes())
    energy = [i for i, a in enumerate(axes) if a["units"].lower() == "ev"]
    if len(energy) == 1 and data.dtype.kind in "iuf" and len(axes) == data.ndim:
        out["energy_last_f32_sha256"] = sha(np.moveaxis(data, energy[0], -1).astype("<f4").tobytes())
    return out


def bmp(path):
    import numpy as np
    from PIL import Image
    rgb = np.asarray(Image.open(path).convert("RGB"))
    grey = bool((rgb == rgb[..., :1]).all())
    return [{"shape": list(rgb.shape[:2]), "dtype": "uint8", "axes": [], "sha256": sha(rgb.max(axis=-1).tobytes()), "grey": grey}]


def pin(job):
    root, rel, kind = job
    path = str(root / rel)
    logging.disable(logging.CRITICAL)
    rec = {"path": rel, "kind": kind}
    try:
        if kind == "bmp":
            rec["signals"] = bmp(path)
        else:
            import importlib
            plugin = {"dm": "digitalmicrograph"}.get(kind, kind)
            rec["signals"] = [signal(d) for d in importlib.import_module("rsciio." + plugin).file_reader(path)]
    except Exception as e:  # the reference's refusal, whatever it is, is the pin
        rec["raises"] = f"{type(e).__name__}: {e}"[:300]
    return rec


def download(root):
    rows = [line.split("\t") for line in (pathlib.Path(__file__).parent / "sources.tsv").read_text().splitlines()[1:] if line]

    def get(row):
        name, digest, _, url = row[:4]
        target = root / name
        if not target.exists():
            target.parent.mkdir(parents=True, exist_ok=True)
            data = urllib.request.urlopen(url, timeout=300).read()
            if sha(data) != digest:
                return f"{name}: not the listed file"
            target.write_bytes(data)
        return f"{name}: ok"

    with ThreadPoolExecutor(4) as pool:
        print("\n".join(pool.map(get, rows)))


def main():
    if sys.argv[1] == "--download":
        return download(pathlib.Path(sys.argv[2]))
    import rsciio
    if rsciio.__version__ != "0.16.0":
        sys.exit(f"RosettaSciIO {rsciio.__version__} is not the pinned 0.16.0")
    root = pathlib.Path(sys.argv[1]).resolve()
    jobs = [(root, str(p.relative_to(root)), KINDS[p.suffix.lower()]) for p in sorted(root.rglob("*"))
            if p.suffix.lower() in KINDS and p.is_file()]
    with ProcessPoolExecutor(4) as pool:
        records = list(pool.map(pin, jobs, chunksize=4))
    (root / NAME).write_text(json.dumps(records, indent=1) + "\n")
    raised = [r for r in records if "raises" in r]
    print(f"{len(records)} files, {len(raised)} the reference refuses")
    for r in raised:
        print("  ", r["path"], r["raises"][:140])


if __name__ == "__main__":
    main()
