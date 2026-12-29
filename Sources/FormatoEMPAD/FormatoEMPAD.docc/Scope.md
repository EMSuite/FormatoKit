# Scope

The EMPAD reader follows RosettaSciIO 049e7d70's `empad.file_reader`: little-endian Float32 frames,
130 rows by 128 columns, with the two footer rows omitted. The scan uses XML `pix_x/pix_y`, falling back
to `scan_xN_yN.raw`; `scan_parameters.series_count` describes an image series. Singleton axes are squeezed.

Both legacy `optics.get_full_scan_field_of_view` (a numeric pair) and modern `full_scan_field_of_view.x`
with `scale_factor` calibrate navigation. Diffraction uses `calibrated_pixelsize * 1e9` in 1/nm or an explicit
`qCalibration` override. Uncalibrated diffraction uses scale 1, offset -64 and empty units (RosettaSciIO's `None`).
Title, original filename, signal type and timestamp date/time carry provenance in FormatoCore metadata.
`EMPADReader.acquisition` gives the high tension, nominal camera length, exposure and date of a header that has them. The file
states no unit for the exposure: milliseconds are assumed, and the value's note says so.
Raw XML metadata is not exposed as a separate tree.

Slabs copy only the requested pixels, on a Mac from a read-only mapping and on an iPad from the file (`storage:` chooses
otherwise); the file stays held as long as its signal is retained. Files must remain unchanged during use, unless they were
read into memory. Length is checked at open and again before each read, but concurrent external mutation of a mapped file
is unsupported. Missing companions, malformed XML, nonpositive or overflowing
shapes, invalid numeric calibrations and incorrect raw lengths throw `EMPADError`. Unlike RosettaSciIO's eager
reader, trailing raw bytes are refused. Arbitrary Python literal expressions in XML are refused. Repeated XML scalar paths retain their last value.

The committed synthetic pair and complete byte/axis/metadata pins are produced by `tools/empad/generate.py`
under the pinned FormatoKit venv and a memory cap. Tests inflate the small gzip fixtures in a temporary directory;
no Python dependency is needed to run them. NaN, infinity and signed-zero bits are preserved; `remove_nans` is not ported.
4D HDF5 reading remains future work.
