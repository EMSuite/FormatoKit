# tools/de-movie/make_fixtures.py — writes the Direct Electron movies of DEMovieTests and RosettaSciIO's reading of each (FormatoKit#191).
#
#   python -I -B make_fixtures.py <out dir>        (RosettaSciIO 0.16.0; run it with the two public scans named below in <out dir>)
#
# Planted, 3 x 4 pixels, pixel p of pattern n holding 100 n + p. The settings files hold the lines the reader uses and one it cannot
# parse, spelled as Direct Electron's server software 2.7 writes them:
#   20241021_00001             a raster scan of 3 x 5 with every pixel size stated
#   20241021_00002_0           the region of interest of such a scan, 4 x 2, in uint8; the software numbers the movie, not the settings
#   20241021_00003             6 positions of 4 x 3 in random order
#   20241021_00004             a list of positions, most of them visited twice and one three times
# From RosettaSciIO's public test data (tests/data/mrc, GPL-3.0-or-later), written by that software with its simulated camera:
#   20241021_00405             a raster scan of 4 x 8
#   Custom                     a list of 15 positions visited twice
# `truth.json`: type, shape and SHA-256 of RosettaSciIO's array for each.
import hashlib
import json
import struct
import sys
from pathlib import Path

import numpy as np
from rsciio.mrc import file_reader

out = Path(sys.argv[1])
MODES = {"uint8": 0, "int16": 1, "float32": 2, "uint16": 6}
SETTINGS = {
    "Autosave Movie Sum Count": 1,
    "Camera Model": "DESim",
    "Diffraction Pixel Size X": -1,
    "Diffraction Pixel Size Y": -1,
    "Frames Per Second": 700,
    "Instrument Accelerating Voltage (V)": 300000,
    "Instrument Project Magnification": -1,
    "Planted": "a = b",
    "Scan - Camera Frames Per Point": 1,
    "Scan - Enable": "Enable",
    "Scan - Points Per Camera Frame": 1,
    "Scan - ROI Enable": "Disable",
    "Scan - ROI Size X": 2,
    "Scan - ROI Size Y": 4,
    "Scan - Size X": 5,
    "Scan - Size Y": 3,
    "Scan - Type": "Raster",
    "Specimen Pixel Size X (nanometers)": -1,
    "Specimen Pixel Size Y (nanometers)": -1,
    "Timestamp (seconds since Epoch)": 1729539410,
}


def write(movie, info, patterns, dtype, positions=None, **settings):
    height, width = 3, 4
    values = 100 * np.arange(patterns)[:, None] + np.arange(height * width)[None]
    header = bytearray(1024)
    struct.pack_into("<4I", header, 0, width, height, patterns, MODES[dtype])
    (out / f"{movie}_movie.mrc").write_bytes(bytes(header) + values.astype(dtype).tobytes())
    lines = SETTINGS | {key.replace("__", " - ").replace("_", " "): value for key, value in settings.items()}
    (out / f"{info}_info.txt").write_text("".join(f"{key:<64}= {value}\n" for key, value in lines.items()))
    if positions:
        (out / f"{info}_scan_coordinates.csv").write_text("".join(f"{x},{y}\n" for x, y in positions))


SETTINGS |= {"Specimen Pixel Size X (nanometers)": 0.5, "Specimen Pixel Size Y (nanometers)": 0.25,
             "Diffraction Pixel Size X": 0.1, "Diffraction Pixel Size Y": 0.2}
write("20241021_00001", "20241021_00001", 15, "uint16")
SETTINGS |= {"Specimen Pixel Size X (nanometers)": -1, "Specimen Pixel Size Y (nanometers)": -1,
             "Diffraction Pixel Size X": -1, "Diffraction Pixel Size Y": -1}
write("20241021_00002_0", "20241021_00002", 8, "uint8", Scan__ROI_Enable="Enable")
write("20241021_00003", "20241021_00003", 6, "uint16", [(1, 3), (0, 0), (2, 1), (2, 3), (0, 2), (1, 0)], Scan__Type="Random")
write("20241021_00004", "20241021_00004", 7, "int16", [(0, 0), (1, 0), (1, 2), (0, 0), (1, 0), (1, 2), (1, 0)], Scan__Type="XY File")

truth = {}
for movie in sorted(out.glob("*_movie.mrc")):
    stem = movie.name.removesuffix("_movie.mrc")
    # RosettaSciIO finds the settings by the date and number in the movie's name.
    named = {} if stem != "Custom" else {"metadata_file": str(out / "Custom_info.txt"), "scan_file": str(out / "Custom_scan_coordinates.csv")}
    data = np.ascontiguousarray(file_reader(str(movie), **named)[0]["data"])
    truth[stem] = {"dtype": str(data.dtype), "shape": list(data.shape), "sha256": hashlib.sha256(data.tobytes()).hexdigest()}
(out / "truth.json").write_text(json.dumps(truth, indent=1) + "\n")
