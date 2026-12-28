#!/usr/bin/env python3
"""Planted DM4 file with image stacks, EELS line scans and lone EELS spectra, and RosettaSciIO's reading of it, for
FormatoDMTests/DMStacksAndLinesTests.swift (Electron-Microscopy-Studio#535, #536; FormatoKit#77).

    References/venv/bin/python -I -B tools/dm-stacks-lines/generate.py

Writes Tests/FormatoDMTests/Fixtures/stacks-lines/planted.dm4 and planted.truth.json. The DM4 tag writer is
tools/eels-reader/make_planted.py's; the truth is `rsciio.digitalmicrograph.file_reader` (0.16.0): shape, axes, and every value as
a double. Value `i` of a block (memory order, fastest dimension first) is `7 i - 20` (uint16: `900 i`), so every element differs.
Two runs write the same bytes. The comparison with real files is tools/real-files/pins.py.
"""
import json
import pathlib
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "eels-reader"))
import make_planted as dm  # noqa: E402

OUT = ROOT / "Tests" / "FormatoDMTests" / "Fixtures" / "stacks-lines"
NM, EV = (1.5, 2.5, "nm"), (-40.0, 0.25, "eV")


def entry(name, dm_type, dims, cal, *, fmt=None, signal=None, label=None, swapped=None, voltage=None):
    """One ImageList entry, dimensions and calibrations fastest first; the block's tags are left out where they are None."""
    etype, code, size = dm.DM_TYPES[dm_type]
    count = 1
    for d in dims:
        count *= d
    values = [900 * i if dm_type == 10 else i % 2 if dm_type == 14 else 7 * i - 20 for i in range(count)]
    payload = b"".join(struct.pack("<" + code, v) for v in values)
    data = dm.group("ImageData", [
        dm.data_tag("Data", [20, etype, count], payload),
        dm.scalar("DataType", 3, dm_type),
        dm.group("Dimensions", [dm.scalar("", 5, d) for d in dims]),
        dm.scalar("PixelDepth", 3, size),
        dm.group("Calibrations", [dm.group("Dimension", [dm.calibration(*c) for c in cal])]),
    ])
    meta = [dm.string(k, v) for k, v in (("Format", fmt), ("Signal", signal)) if v is not None]
    if label is not None:
        meta.append(dm.group("Experiment keywords", [dm.group("", [dm.string("Label", label)])]))
    if swapped is not None:
        meta.append(dm.scalar("Data Order Swapped", 3, swapped))
    tags = [dm.group("Meta Data", meta)] + ([dm.microscope(voltage), dm.conditions(17.5, 33.25)] if voltage else [])
    return dm.group("", [data, dm.group("ImageTags", tags), dm.string("Name", name)])


def objects():
    si = dict(fmt="Spectrum image", signal="EELS")
    return [
        # 1 to 3: stacks of 3 x 2 frames: four of uint16 with a time axis, four of float32 with a dimension of 1 between, two of int32
        entry("In situ series", 10, [3, 2, 4], [NM, (0.0, 3.5, "nm"), (0.0, 0.5, "s")]),
        entry("Focal series", 2, [3, 2, 1, 4], [NM, NM, (0.0, 1.0, ""), (2.0, 10.0, "nm")], fmt="Image"),
        entry("Uncalibrated series", 7, [3, 2, 2], []),
        # 4 to 6: line scans of 4 positions and 5 channels: energy first as GMS writes it, energy last, and with a trailing 1
        entry("Line, energy first", 1, [5, 4], [EV, NM], voltage=80000.0, **si),
        entry("Line, energy last", 2, [4, 5], [NM, EV], voltage=80000.0, **si),
        entry("Line, trailing one", 12, [5, 4, 1], [EV, NM, (0.0, 1.0, "")], **si),
        # 7, 8: a lone spectrum without a signal tag (its axis in eV says what it is), and one of two dimensions
        entry("Copy of a spectrum", 2, [6], [EV], fmt="Spectrum"),
        entry("Spectrum of two dimensions", 2, [6, 1], [EV, NM], fmt="Spectrum", signal="EELS"),
        # 9 to 12: EELS objects whose energy axis cannot be told, or that are no scan
        entry("Both axes in eV", 2, [5, 4], [EV, EV], **si),
        entry("No axis in eV", 2, [5, 4], [NM, NM], **si),
        entry("Camera picture of a spectrum", 2, [5, 4], [EV, (0.0, 1.0, "")], fmt="Image", signal="EELS"),
        entry("Line, order swapped", 2, [5, 4], [EV, NM], swapped=1, **si),
        # 13 to 17: not image stacks, or stacks that are not read
        entry("Spectrum cube", 2, [3, 2, 4], [NM, NM, EV], **si),
        entry("X-ray cube", 2, [3, 2, 4], [NM, NM, (0.0, 0.01, "keV")]),
        entry("Series, order swapped", 2, [3, 2, 4], [NM, NM, (0.0, 1.0, "")], swapped=1),
        entry("Series of masks", 14, [3, 2, 4], [NM, NM, (0.0, 1.0, "")]),
        entry("One picture", 2, [3, 2], [NM, NM]),
        # 18: a line of cathodoluminescence spectra; 19: a line of diffraction patterns
        entry("Cathodoluminescence line", 2, [5, 4], [EV, NM], signal="CL"),
        entry("Line of diffraction patterns", 2, [4, 3, 5], [NM, (0.0, 0.1, "1/nm"), (0.0, 0.1, "1/nm")]),
        # 20, 21: tagged as another signal, though named EELS or in eV; 22: patterns along an axis without a unit; 23: patterns over time
        entry("EELS or not", 2, [6], [EV], signal="CL"),
        entry("Photoluminescence", 2, [6], [EV], signal="PL"),
        entry("Patterns along no unit", 2, [4, 3, 5], [(0.0, 1.0, ""), (0.0, 0.1, "\u00b0"), (0.0, 0.1, "\u00b0")]),
        entry("Patterns over time", 2, [3, 2, 4], [(0.0, 0.1, "1/nm"), (0.0, 0.1, "1/nm"), (0.0, 0.5, "s")]),
        # 24: as 22, the unit in words
        entry("Patterns in degrees", 2, [4, 3, 5], [NM, (0.0, 0.1, "degrees"), (0.0, 0.1, "degrees")]),
    ]


def main():
    from importlib.metadata import version

    from rsciio.digitalmicrograph import file_reader

    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / "planted.dm4"
    path.write_bytes(dm.wrap(objects()))
    truth = []
    for i, signal in enumerate(file_reader(str(path)), 1):
        truth.append({
            "index": i, "title": signal["metadata"]["General"]["title"], "shape": list(signal["data"].shape),
            "axes": [{k: a[k] for k in ("name", "size", "scale", "offset", "units", "navigate")} for a in signal["axes"]],
            "values": [float(v) for v in signal["data"].ravel()],
        })
    assert len(truth) == len(objects())
    doc = {"rosettasciio": version("rosettasciio"), "objects": truth}
    (OUT / "planted.truth.json").write_text(json.dumps(doc, indent=None, sort_keys=True, ensure_ascii=False) + "\n")
    print(f"{path.relative_to(ROOT)}: {path.stat().st_size} bytes, {len(truth)} objects")


if __name__ == "__main__":
    main()
