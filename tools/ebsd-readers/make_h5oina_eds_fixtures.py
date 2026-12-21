# tools/ebsd-readers/make_h5oina_eds_fixtures.py — writes the EDS H5OINA fixtures of FormatoEBSDTests (FormatoKit#188).
#
#   python -I -B make_h5oina_eds_fixtures.py <out dir>        (h5py 3.16.0, NumPy 2.5)
#
# AZtec saves an EDS acquisition in the slice group of an H5OINA file: /1/EDS/Data holds the spectrum of each pixel (`Spectrum`,
# INT32, (size, channels), LZF-compressed), the element maps by kind (`Window Integral`, `Peak Area`, `Composition`, ...), `Live
# Time` and `Real Time` per pixel and the positions; /1/EDS/Header the common header (cells, steps, beam voltage, tilt) and the
# EDS calibration (`Channel Width` and `Start Channel` in eV, `Number Channels`, the detector angles in radians). The layout is the
# H5OINA specification's (github.com/oinanoanalysis/h5oina, H5OINAFile.md at 09c53a8, format 8.0, "EDS Technique" and "Common
# Header"). No Python reader reads the EDS group (RosettaSciIO has no h5oina plugin; kikuchipy reads the EBSD group only), so
# these files are planted: every float is exact in float32 (dyadic fractions) and every count follows a formula the test states
# again (H5OINAEDSReaderTests). The files are byte-reproducible: no timestamps (track_times off), the earliest file format, fixed
# chunks. Fixtures (each a few KiB, copied flat into the test bundle):
#   h5oina-eds-spectrum.h5oina   an EDS map alone: 4 x 3 pixels, 32 channels of INT32 counts (LZF), Live and Real Time, two
#                                Window Integral maps (Fe with (1,) and (3,) attributes, O with the specification's (1, 1) and
#                                (1, 3)); the full EDS header
#   h5oina-eds-maps.h5oina       an EDS map without spectra: one map of each of the six kinds, Live Time; the Al K Ratio map's
#                                Gamma stored as complex (unreadable: the reader leaves it out and says so)
#   h5oina-eds-ebsd.h5oina       EBSD and EDS in one slice (the EBSD map of make_h5oina_map_fixtures.py's ebsd-oxford-map.h5oina,
#                                without phases' extras) beside a line scan of two detectors, EDS1 and EDS2: 5 points, 16 channels
#   h5oina-eds-wrong-channels.h5oina  a Spectrum of 32 channels whose header says 30: refused
#   h5oina-eds-wrong-size.h5oina      a Spectrum of 10 pixels in a 4 x 3 map: refused
#   h5oina-eds-lam.h5oina             a montaged (LAM) map, its tiles named by LAM Field Index: refused (the tiles are not placed)
import hashlib
import sys
from pathlib import Path

import h5py
import numpy as np

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)


def scalar(group, name, value, dtype, unit=None):
    group.create_dataset(name, data=np.array([value], dtype=dtype), track_times=False)
    if unit:
        group[name].attrs["Unit"] = unit


def text(group, name, value):
    group.create_dataset(name, data=np.array([value.encode()], dtype=h5py.string_dtype("utf-8", len(value.encode()))),
                         track_times=False)


def column(group, name, values, dtype, unit=None):
    group.create_dataset(name, data=np.asarray(values, dtype=dtype).reshape(-1, 1), track_times=False)
    if unit:
        group[name].attrs["Unit"] = unit


def counts(size, channels, seed):
    """counts[p, c] = (p * 7 + c * 3 + seed) % 11, plus 40 + p in channel 5 (a peak): INT32, the test's formula."""
    p = np.arange(size).reshape(-1, 1)
    c = np.arange(channels).reshape(1, -1)
    spectrum = (p * 7 + c * 3 + seed) % 11 + np.where(c == 5, 40 + p, 0)
    return spectrum.astype(np.int32)


def root(f):
    text(f, "Format Version", "8.0")
    text(f, "Manufacturer", "Oxford Instruments")
    text(f, "Software Version", "6.1.8691.1")
    text(f, "Index", "1")


def common_header(header, nx, ny, dx, dy):
    text(header, "Acquisition Date", "2026-12-07T10:20:30")
    text(header, "Project Label", "Project 1")
    text(header, "Specimen Label", "Specimen 1")
    text(header, "Site Label", "Site 1")
    text(header, "Analysis Label", "Map Data 1")
    scalar(header, "Magnification", 2000, np.float32)
    scalar(header, "Beam Voltage", 15, np.float32, "kV")
    scalar(header, "Working Distance", 10.5, np.float32, "mm")
    scalar(header, "Tilt Angle", 0.25, np.float32, "rad")
    scalar(header, "Tilt Axis", 0, np.float32, "rad")
    scalar(header, "X Cells", nx, np.int32, "px")
    scalar(header, "Y Cells", ny, np.int32, "px")
    scalar(header, "X Step", dx, np.float32, "um")
    scalar(header, "Y Step", dy, np.float32, "um")


def eds_header(header, nx, ny, dx, dy, channels, number_channels=None):
    common_header(header, nx, ny, dx, dy)
    scalar(header, "Channel Width", 10, np.float32, "eV")
    scalar(header, "Start Channel", -20.5, np.float32, "eV")
    scalar(header, "Number Channels", channels if number_channels is None else number_channels, np.int32)
    scalar(header, "Process Time", 4, np.int32)
    scalar(header, "Number Frames", 2, np.int32)
    scalar(header, "Energy Range", 20, np.float32, "keV")
    scalar(header, "Detector Elevation", 0.5, np.float32, "rad")
    scalar(header, "Detector Azimuth", 0.75, np.float32, "rad")
    text(header, "Detector Serial Number", "X-123")
    text(header, "Processor Type", "Xmax")
    text(header, "Window Type", "SATW")
    scalar(header, "Strobe FWHM", 45.5, np.float32, "eV")
    scalar(header, "Strobe Area", 1000, np.int32)
    scalar(header, "Binning", 1, np.int32)


def element_map(group, name, values, atomic_number, line=None, spec_shapes=False, unreadable_gamma=False):
    """The map and its attributes: as h5py users write them (scalars as (1,), the colours as (3,)), or, with `spec_shapes`, in the
    specification's own dimensions ((1, 1) and (1, 3)). `unreadable_gamma` stores Gamma as complex, which no reader reads."""
    group.create_dataset(name, data=np.asarray(values, dtype=np.float32).reshape(-1, 1), track_times=False)
    d = group[name]
    one = (1, 1) if spec_shapes else (1,)
    colour = (1, 3) if spec_shapes else (3,)
    d.attrs.create("Atomic Number", np.array([atomic_number], dtype=np.int32).reshape(one))
    if line is not None:
        if spec_shapes:
            d.attrs.create("X-ray Line", np.array([line], dtype=h5py.string_dtype()).reshape(one))
        else:
            d.attrs["X-ray Line"] = line
    d.attrs.create("Lower Value", np.array([0], dtype=np.float32).reshape(one))
    d.attrs.create("Upper Value", np.array([100], dtype=np.float32).reshape(one))
    d.attrs.create("Lower Color", np.array([0, 0, 0], dtype=np.uint8).reshape(colour))
    d.attrs.create("Upper Color", np.array([255, 128, 0], dtype=np.uint8).reshape(colour))
    if unreadable_gamma:
        d.attrs.create("Gamma", np.array([1 + 0j], dtype=np.complex64))
    else:
        d.attrs.create("Gamma", np.array([1], dtype=np.float32).reshape(one))


def eds_data(data, size, channels, seed, spectrum=True, live=True):
    i = np.arange(size, dtype=np.float32)
    if live:
        column(data, "Live Time", 0.5 + 0.03125 * i, np.float32, "s")
        column(data, "Real Time", 0.625 + 0.03125 * i, np.float32, "s")
    if spectrum:
        s = counts(size, channels, seed)
        data.create_dataset("Spectrum", data=s, chunks=(1, channels), compression="lzf", track_times=False)
        return s
    return None


NX, NY, DX, DY, CH = 4, 3, 0.5, 0.25, 32
N = NX * NY
I = np.arange(N, dtype=np.float32)
written = {}


def report(name, spectrum):
    if spectrum is not None:
        written[name] = (hashlib.sha256(spectrum.astype("<i4").tobytes()).hexdigest(), spectrum.sum(axis=0).tolist())


# 1. An EDS map alone, with its spectra.
with h5py.File(out / "h5oina-eds-spectrum.h5oina", "w", libver="earliest", track_order=False) as f:
    root(f)
    eds = f.create_group("1").create_group("EDS")
    data = eds.create_group("Data")
    s = eds_data(data, N, CH, 0)
    column(data, "X", np.tile(np.arange(NX), NY) * DX, np.float32, "um")
    column(data, "Y", np.repeat(np.arange(NY), NX) * DY, np.float32, "um")
    wi = data.create_group("Window Integral")
    element_map(wi, "Fe Ka1", 10 + 0.5 * I, 26, "Ka1")
    element_map(wi, "O Ka1", 3 + 0.25 * I, 8, "Ka1", spec_shapes=True)
    eds_header(eds.create_group("Header"), NX, NY, DX, DY, CH)
    report("h5oina-eds-spectrum.h5oina", s)

# 2. An EDS map without spectra: one map of each kind.
with h5py.File(out / "h5oina-eds-maps.h5oina", "w", libver="earliest", track_order=False) as f:
    root(f)
    eds = f.create_group("1").create_group("EDS")
    data = eds.create_group("Data")
    eds_data(data, N, CH, 0, spectrum=False)
    element_map(data.create_group("Window Integral"), "Si Ka1", 1 + 0.125 * I, 14, "Ka1")
    element_map(data.create_group("Peak Area"), "Si K series", 2 + 0.125 * I, 14, "K series")
    element_map(data.create_group("Composition"), "Si", 30 + 0.5 * I, 14)
    element_map(data.create_group("Composition Sigma"), "Si", 0.5 + 0.0625 * I, 14)
    element_map(data.create_group("Apparent Concentration"), "Si", 28 + 0.5 * I, 14)
    k = data.create_group("K Ratio")
    element_map(k, "Si", 0.25 + 0.015625 * I, 14)
    element_map(k, "Al", 0.125 + 0.015625 * I, 13, unreadable_gamma=True)
    k["Si"][4] = np.nan                                     # a pixel outside the acquired area (the specification's NaN)
    eds_header(eds.create_group("Header"), NX, NY, DX, DY, CH)
    report("h5oina-eds-maps.h5oina", None)

# 3. EBSD and EDS in one slice: an EBSD map and two EDS detectors on a line scan of 5 points.
LN, LCH = 5, 16
with h5py.File(out / "h5oina-eds-ebsd.h5oina", "w", libver="earliest", track_order=False) as f:
    root(f)
    slice_ = f.create_group("1")
    ebsd = slice_.create_group("EBSD")
    edata = ebsd.create_group("Data")
    edata.create_dataset("Phase", data=np.ones(LN, dtype=np.uint8), track_times=False)
    edata.create_dataset("Euler", data=np.zeros((LN, 3), dtype=np.float32), track_times=False)
    eheader = ebsd.create_group("Header")
    common_header(eheader, LN, 1, 0.5, 0)
    phases = eheader.create_group("Phases").create_group("1")
    text(phases, "Phase Name", "Iron")
    scalar(phases, "Laue Group", 11, np.int32)
    for detector, seed in (("EDS1", 1), ("EDS2", 2)):
        eds = slice_.create_group(detector)
        s = eds_data(eds.create_group("Data"), LN, LCH, seed)
        eds_header(eds.create_group("Header"), LN, 1, 0.5, 0, LCH)
        report(f"h5oina-eds-ebsd.h5oina {detector}", s)

# 4. Refusals.
for name, spectrum_shape, number_channels, lam in (
        ("h5oina-eds-wrong-channels.h5oina", (N, CH), 30, False),
        ("h5oina-eds-wrong-size.h5oina", (10, CH), None, False),
        ("h5oina-eds-lam.h5oina", (N, CH), None, True)):
    with h5py.File(out / name, "w", libver="earliest", track_order=False) as f:
        root(f)
        eds = f.create_group("1").create_group("EDS")
        data = eds.create_group("Data")
        eds_data(data, spectrum_shape[0], spectrum_shape[1], 0)
        if lam:
            column(data, "LAM Field Index", np.repeat(np.arange(2), N // 2), np.uint16)
            data["LAM Field Index"].attrs["Folding Type"] = "None"
        eds_header(eds.create_group("Header"), NX, NY, DX, DY, CH, number_channels)

for name, (digest, total) in written.items():
    print(name, "spectrum sha256", digest)
    print("   sum spectrum", total)
for p in sorted(out.glob("h5oina-eds-*.h5oina")):
    print(p.name, p.stat().st_size, hashlib.sha256(p.read_bytes()).hexdigest())
