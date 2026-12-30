# Parity with RosettaSciIO

The coverage table of the kit against RosettaSciIO's public API, rewritten by the 0.9.0 audit (2026-10-21) from source on disk:
the 38 plugins of RosettaSciIO 0.14.0 (`References/python/rsciio`, `rsciio/*/specifications.yaml`, each `file_reader` and `file_writer`
signature, each `tests/test_*.py`). The kit's pins stay at RosettaSciIO `049e7d70` (0.14.1.dev96, `References/rsciio-venv`): it is
a development commit that differs from the 0.14.0 release on disk. For the formats the kit holds the differences are: Velox (049e7d70
reads FFT/DPC stacks frame by frame and adds `EelsSpectrumImage`, which 0.14.0 lacks), EMPAD (049e7d70 takes the scan size from a
`scan_xxx_yxx.raw` file name when `pix_x`/`pix_y` are absent; 0.14.0 takes `scan_parameters/scan_resolution_x/y`; the kit has both, since
0.7.0), TIFF (049e7d70 also accepts the Greek mu U+03BC in units); plus unrelated plugins (Bruker, EDAX, Blockfile, JobinYvon, Quadstar,
Renishaw, TriVista, `hspy`/`zspy`, and test files). The single-spectrum, MSA, DM, MRC and MIB code are identical in both. "Pinned" means a gate compares FormatoKit with RosettaSciIO on that format's files (D17: numerics are
held to the tolerance the Python package's own tests use; readers, I/O, indices and metadata are exact); "read" means a reader exists
without that gate.

**Totals (the 38 plugins; `emd` is one plugin with the Velox variant read and NCEM, prismatic, DE5 missing): 2 present, 16 partial,
20 missing.** Present: MIB, MSA. Partial: DigitalMicrograph, EMD, TIFF, Image (BMP), MRC, EMPAD, HSPY (written and read; ragged, complex and non-uniform signals refused), ZSPY (read), TIA (.ser alone and with its .emi), Bruker, EDAX, JEOL (SEM-EDS, against RosettaSciIO 0.15.0; below), Ripple, Arina and Blockfile (read, against RosettaSciIO 0.16.0; below), NumPy (read, against NumPy 2.5.5; below). By priority of the 20 missing: 0 study, 1 useful, 19 not planned. TVIPS counts as missing: its reader exists but has only met synthetic files.
Beside the 38 the kit has rows with no RosettaSciIO plugin (below): py4DSTEM EMD/BraggVectors, the EMD bundle writers, `HDF5Reader`, PNG
text chunks, the TIFF app image.

Priority: **study** the owner's study path (the TEM study, the two apps' open kit asks); **useful** common in electron-microscopy
work or a 4D-STEM/EDS source; **not planned** other techniques or no consumer (reason in the note). State: **present** = the plugin's
default reader (and writer where it writes) pinned, deviations listed; **partial** = reads with the refusals listed; **missing**.
The tolerance column is the counterpart's own test file and the kind of comparison it uses (NumPy `allclose` defaults are rtol 1e-7,
atol 0; where a test passes its own, "explicit" is stated: calibrations are 1e-5 there). Readers are held exact here, stricter than
every one of these, as D17 prescribes for readers.

## The 38 plugins

| Plugin | Extensions | Writes | Kit symbol | State | RosettaSciIO test and tolerance | Priority | Note |
|---|---|---|---|---|---|---|---|
| DigitalMicrograph | dm3, dm4 | no | `FormatoDM` `DMFile`, `DM4Datacube` | **partial** | test_digitalmicrograph.py: allclose, approx, array_equal, explicit rtol/atol/decimal in places | study | complex, RGB, bool, big-endian refused; metadata mapping partial; scan pixel size of EELS/EDS spectrum images (`xAxis`, `yAxis`, 0.11.0) and of 4D scans pinned to the bit; a rank-3 stack with "Scan shape X/Y" tags reads as 4D (py4DSTEM's reshape, planted, exact); more than four dimensions and a DM3 pixel array declaring length 0 refused by name |
| EMD | emd, de5 | yes | `FormatoEMD` `VeloxImageSignals`, `VeloxSpectrumImageSignals`, `VeloxSpectrumSignals` (0.9.0) | **partial** | test_emd_ncem.py, test_emd_prismatic.py, test_emd_velox.py: allclose, almost_equal, array_equal, deep_almost_equal (allclose), equal, explicit rtol/atol/decimal in places | study | Velox: images, spectrum images (live and real time per detector from the SI group, 0.11.0; `Sample.elements` on every EDS signal), single spectra (with `Sample.elements`), "DevelopersKit" accepted; complex DPC and FFT images as their two float32 parts (FormatoKit#204); `lazy=True` SI, `load_SI_image_stack` not. NCEM/Berkeley EMD, prismatic and DE5: missing (useful) |
| TIFF | tif, tiff | yes (some dims) | `FormatoTIFF` `TIFFSignals`, `TIFFAppImage` | **partial** | test_tiff.py: allclose, deep_almost_equal (allclose), equal, explicit rtol/atol/decimal in places | study | uncompressed, LZW, Deflate and PackBits strips and tiles (Predictor 2 and 3; exact vs tifffile 2026.9.20); FEI, Gatan, ImageJ, plain, tifffile shaped series (0.11.0); Zeiss SEM, TVIPS, JEOL SightX axes under `readWithVendorAxes` (metadata mappings not ported); OME, SubIFD series, generic pyramids, Zeiss SEM, TVIPS, Olympus SIS, JEOL SightX, Hamamatsu, other compressions refused by name |
| MRC | mrc, ali | no | `FormatoMRC` `MRCReader`, `MRCAppImage` | **partial** | test_mrc.py, test_mrcz.py: almost_equal, array_almost_equal, array_equal, deep_almost_equal (allclose), equal, explicit rtol/atol/decimal in places | study | modes 0,1,2,6,12 and 4 refused (complex); Direct Electron movies read by `DEMovieReader` (FormatoKit#191; the scan alone: `virtual_images`, `external_images` missing); `navigation_shape` missing |
| EMPAD | xml | no | `FormatoEMPAD` `EMPADReader` | **partial** | test_empad.py: allclose | study | `remove_nans` default false only; with several `scan_parameters` blocks, `scan_resolution_x/y` come from the `mode="acquire"` block wherever it sits (the app's rule; 049e7d70 does not read them), `series_count` from the last block (049e7d70's XML dictionary keeps the last, measured) |
| QuantumDetector | mib | no | `FormatoMIB` `MIBReader` | **present** | test_quantumdetector.py: allclose | study | R64 raw refused as rsciio does; under `MIBConvention.appScanXY` a header without, or against, its detector width and height reads by the assembly (the app convention; RosettaSciIO refuses it); in the app convention a `.hdr` without ScanX/ScanY takes Frames per Trigger as the row length (RosettaSciIO's inference), and `MIBReader(set:)` reads Merlin's multi-file save (`default1.mib` … beside `default.hdr`) as one scan, as LiberTEM does |
| MSA | msa, ems, mas, emsa | yes (some dims) | `FormatoMSA` `MSAReader`, `MSAWriter` (0.9.0) | **present** | test_msa.py: allclose, deep_almost_equal (allclose) | study | read and write byte-pinned; deviations in the MSA section |
| Arina | h5 | no | `FormatoArina` `ArinaReader` (FormatoKit#95) | **partial** | test_arina.py:  | useful | read, exact against RosettaSciIO 0.16.0 and h5py on three public scans and planted files (the 4D-STEM scans section); no virtual binning or flat field, which RosettaSciIO offers |
| Blockfile | blo | yes (some dims) | `FormatoBlockfile` `BlockfileReader` (FormatoKit#96) | **partial** | test_blockfile.py: allclose, deep_almost_equal (allclose), equal, explicit rtol/atol/decimal in places | useful | read, exact against RosettaSciIO 0.16.0 on a public scan and planted files (the 4D-STEM scans section); the stored virtual image is not read; not written |
| Bruker | bcf, spx | no | `FormatoEDS` `BrukerEDSReader` (FormatoKit#148) | **partial** | test_bruker.py: allclose, array_equal, deep_almost_equal (allclose), explicit rtol/atol/decimal in places | useful | exact against RosettaSciIO 0.15.0 on its public .bcf and .spx files (the SEM-EDS section); the default options only (`select_type`, `index`, `downsample`, `cutoff_at_kV` not offered); counts held sparse |
| Delmic | h5, hdf5 | no | — | **missing** | test_delmic.py: allclose, almost_equal | not planned | cathodoluminescence SEM HDF5 |
| DENS | dens | no | — | **missing** | test_dens.py: allclose | not planned | heating-holder log (DENSsolutions) |
| DigitalSurf | sur, pro | yes | — | **missing** | test_digitalsurf.py: allclose, explicit rtol/atol/decimal in places, isclose | not planned | surface profilometry |
| EDAX | spd, spc | no | `FormatoEDS` `EDAXEDSReader` (FormatoKit#148) | **partial** | test_edax.py: allclose, equal, explicit rtol/atol/decimal in places | useful | `.spd`, `.lsd` and `.spc` exact against RosettaSciIO 0.15.0 (the SEM-EDS section); the default options only (`spc_fname`, `ipr_fname`, `load_all_spc` not offered) |
| Hamamatsu | img | no | — | **missing** | test_hamamatsu.py: allclose, explicit rtol/atol/decimal in places | not planned | streak camera; TIFF branch refused by name |
| HSPY | hspy, hdf5 | yes | `FormatoHSPY` `HSPYWriter`, `HSPYStreamWriter`, `HSPYReader` | **partial** | test_hspy.py: allclose, array_almost_equal, array_equal, deep_almost_equal (allclose), equal | useful | Written (FormatoKit#142) and read (FormatoKit#98). Writing: layout 3.3 pinned attribute by attribute to what HyperSpy 2.5.0 / RosettaSciIO 0.14.0 / exspy 0.3.2 / pyxem 0.21.0 write for 18 planted signals (`tools/hspy-writer`, pin H2: rank 1 to 4; uint8, uint16, int16, uint32, int32, float32, float64; text with Å and µ; lists; HyperSpy's chunk rule): groups, attribute names, HDF5 classes (variable-length UTF-8 text, h5py's bool, float64, int64) and values, data type, shape, chunk shape and bytes exact. Differences: the data is not compressed (HyperSpy: gzip and shuffle); a list of texts is a `_list_<N>_<key>` group of text attributes (names zero-padded past ten items so RosettaSciIO's sorted read keeps the order), where HyperSpy writes a `_list_<key>` dataset; `metadata.General.FileIO.0` is the kit's entry (operation, io_plugin `FormatoHSPY`, software, timestamp); class defaults HyperSpy adds on construction (exspy's EDS detector angles) are not written. HyperSpy's own reading of the kit's files (`hs.load`, also lazy; RosettaSciIO's `file_reader`) is `tools/hspy-writer/check.py`, a Mac and nightly step. The same content by two roads (pin H3, FormatoKit#151): every signal of the committed MSA, DM4 and Velox fixtures is written and read back by the kit with its data type, shape, bytes and axes (scale and offset to the bit) unchanged, on every run (`HSPYTwoRoadsTests`); a DM spectrum image, which RosettaSciIO's `digitalmicrograph` reader gives as stored (energy first, the last two axes the signal's; HyperSpy makes it a spectrum only in `post_process`, `to_signal1D`), is refused as EELS or EDS (one signal axis) and written as generic, and `velox-tiny.emd`, on which RosettaSciIO raises (KeyError 'Displays'), is recorded, not written; RosettaSciIO 0.14.0's reading of each fixture against its reading of the kit's .hspy (data `array_equal`, axes to the bit; also the public DM3, DM4 and Velox files where `References/` is present) is `tools/hspy-writer/check_h3.py`, a Mac and nightly step. Refused by name (`HSPYError`): colour types, rank outside 1 to 4, axes that do not match the shape, an empty dimension, a non-finite scale or offset, no signal axis, a navigation axis after a signal axis, the wrong number of signal axes for the kind (EDS and EELS one, electron diffraction two), a title `.`, `..` or with a NUL, metadata keys that are invalid, reserved or a group of another, text with a NUL, a chunk shape that does not fit; on a stream, a slab of another type, outside the data or of the wrong byte count, and a publish before every value is written. Non-uniform axes, ragged, complex and lazy signals, models and learning results are not written. Reading (pin H4, `tools/hspy-reader`, exact): RosettaSciIO 0.14.0 `rsciio.hspy.file_reader` against `HSPYReader` on the files HyperSpy 2.5.0 itself saves (`file_writer` defaults: gzip and shuffle, HyperSpy's chunks, lists of text as `_list_<key>` datasets): pin H2's 14 small planted signals (rank 1 to 4; uint8, uint16, int16, uint32, int32, float32, float64; text with Å and µ; lists of elements), the EDS map in chunks of (2, 3, 7) with partial edge chunks, int8, int64 and uint64 as three experiments of one file, a signal saved lazily (read: `attributes._lazy` records only how HyperSpy held it), a save marked layout 2.0 (RosettaSciIO's two moves for layouts before 3.0: `tilt_stage` to `Stage.tilt_alpha`, `exposure_time` to `Detector.Camera.exposure`, in RosettaSciIO's key order), and exspy 0.3.2's public `EDS_SEM_TM002` (layout 3.0, no `_type`, copied from exspy's wheel, GPL-3.0); each experiment's group name and order, title, signal type, data (type, shape, bytes), axes (name, size, units, navigate; scale and offset to the bit) and metadata tree (dotted keys in RosettaSciIO's order: a group's attributes by name, then its members by name; text, numbers as float64, h5py's bools, lists of text) equal. Every pin H2 signal the kit writes is read back equal and, written again from what was read, is HyperSpy's layout once more. Left out of the metadata (no `FormatoValue` for them): None (`_None_`), lists that are not all text, tuples, arrays, binary strings, nested signals, the pre-2.0 `_datetime_` keys; `original_metadata`, learning results and models are not read; a uint64 attribute past Int64.max and one-character fixed-length string arrays and texts over 4 MiB are left out; a layout newer than 3.3 is read as RosettaSciIO reads it (it warns and tries). Refused by name (`HSPYError`), per experiment (`HSPYReader.experiments` lists each one's refusal): a ragged signal, complex data, any other non-numeric type, a rank outside 1 to 4, a non-uniform axis (DataAxis, FunctionalDataAxis), an axis missing or without its navigate flag; an experiment whose group the HDF5 library cannot read; per file: a layout older than 1.2, no experiment, an HDF5 file that is not HyperSpy's. `sniff` names .hspy, and .hdf5 or .h5 whose root says HyperSpy, as `.hyperSpy`. A float16 dataset is read widened to float32 (exact) |
| Image | png, bmp, dib, gif, jpeg, jpe, jpg, msp, pcx, ppm, pbm, pgm, xbm, spi | yes (some dims) | `FormatoTIFF` `BMPImage` (BMP) | **partial** | test_image.py: allclose | useful | uncompressed BMP as one grey image, exact against Pillow 12.3.0; `FormatoPNG` writes PNG with text chunks only |
| Impulse | csv | no | — | **missing** | test_impulse.py: allclose, explicit rtol/atol/decimal in places | not planned | in-situ holder CSV (Protochips Impulse) |
| JEOL | asw, img, map, pts, eds | no | `FormatoEDS` `JEOLEDSReader` (FormatoKit#148) | **partial** | test_jeol.py: allclose | useful | exact against RosettaSciIO 0.15.0 with `SI_dtype=uint32, read_em_image=True` (the SEM-EDS section); frames summed, so `sum_frames=False`, `frame_list`, `frame_shifts`, `rebin_energy`, `cutoff_at_kV` and `downsample` are not offered |
| JobinYvon | xml | no | — | **missing** | test_jobinyvon.py: allclose, explicit rtol/atol/decimal in places, isclose | not planned | Raman XML |
| MRCZ | mrc, mrcz | yes (some dims) | — | **missing** | test_mrcz.py: almost_equal, array_almost_equal, deep_almost_equal (allclose), equal | not planned | blosc-compressed MRC; no consumer |
| netCDF | nc | no | — | **missing** | no test file | not planned | netCDF; no consumer |
| NeXus | nxs | yes | — | **missing** | test_nexus.py: allclose, almost_equal, array_equal, isclose | not planned | NeXus; no consumer |
| numpy | npy | yes | `FormatoNPY` `NPYReader` (FormatoKit#194) | **partial** | test_numpy.py: allclose, array_equal | useful | read, exact against NumPy 2.5.5 on six public scans and planted files (the 4D-STEM scans section); not written |
| PantaRhei | prz | yes | — | **missing** | test_pantarhei.py: allclose, almost_equal, deep_almost_equal (allclose) | not planned | PantaRhei; no consumer |
| Phenom | elid | no | — | **missing** | test_phenom.py:  | not planned | Phenom SEM ELID |
| Protochips | csv | no | — | **missing** | test_protochips.py: allclose, equal, explicit rtol/atol/decimal in places | not planned | in-situ holder CSV logs; would be useful with a time-series consumer |
| Quadstar | sac, sbc | no | — | **missing** | test_quadstar.py: allclose, explicit rtol/atol/decimal in places | not planned | mass spectrometry |
| Renishaw | wdf | no | — | **missing** | test_renishaw.py: allclose, explicit rtol/atol/decimal in places, isclose | not planned | Raman WDF |
| Ripple | rpl | yes (some dims) | `FormatoRipple` `RippleReader` (FormatoKit#189) | **partial** | test_ripple.py: allclose, array_equal | useful | read, exact against RosettaSciIO 0.16.0's `file_reader` on six planted pairs (the Ripple section); not written; exact on two real exports, one of INCA and one of 2.1 GB (Real files) |
| Semper | unf | yes (some dims) | — | **missing** | test_semper.py: allclose, equal | not planned | Semper UNF; legacy |
| TIA | ser, emi | no | `FormatoTIA` `TIAReader` (.ser, .emi) | **partial** | test_tia.py: allclose, almost_equal, array_equal, equal, explicit rtol/atol/decimal in places | useful | A .ser read on its own (pin T1, `tools/tia`, exact): RosettaSciIO `ser_reader(objects=None)` against `TIAReader.read` on its 28 public .ser files (old and new TIA versions, 4- and 8-byte offsets; images, stacks, STEM maps of camera frames, point spectra, line scans, spectrum images, series stopped early), with `only_valid_data` true and false: data type, shape, values (sha256), axes (name, size, units, navigate; scale and offset to the bit) and the header facts equal. An .emi with its .ser files (pin T2, `tools/tia/emi-pins.py`, exact; FormatoKit#155): HyperSpy 2.5.0 loading RosettaSciIO's 21 public .emi files against `TIAReader.readEMI`: one signal per `<name>_<digit>.ser`, values, axes to the bit (an image's units from the .emi's mode, so a diffraction pattern is in 1 / nm), General.date and General.time, and every entry of RosettaSciIO's `mapping` as HyperSpy applies it (slugified keys; numbers to the bit); the `<ObjectInfo>` documents read through `GuardedXML`. Kept from RosettaSciIO: metres become nm by the scale only (offsets stay in metres); without the .emi an image is in metres, a diffraction pattern too; units and date come from the .emi's first document for every series, `_0.ser` takes its last; a map stopped early is filled with NaN (floats) or 0. Not read: `original_metadata` (the header and tag fields), a series with no dimension array (RosettaSciIO guesses its axes from stage positions, and that path fails), the `lazy` option (every read is on demand). Departures (.emi, none on a public file): an AcquireDate in another form than TIA's gives no date (RosettaSciIO's `dateutil` reads many); an empty value with a unit, a mapped value of the wrong kind or a document with no ExperimentalDescription Root gives no entry, and an .emi with no .ser beside it is refused (RosettaSciIO stops or returns nothing); the .ser files are found by opening the ten names `<name>_0.ser` to `<name>_9.ser`, not by listing the folder (a sandboxed app granted the .emi alone may not list it; RosettaSciIO globs), and one that is there but cannot be opened refuses the .emi with its name (`TIAError.emi`). Refused by name (`TIAError`): no "II" byte order or series id 0x0197, no valid element, a header, offset array or element past the end of the file, more valid elements than the shape holds, a shape of more elements than the series holds; an .emi with no `<ObjectInfo>`, an unterminated one, one that is not UTF-8 or breaks a `GuardedXML` bound (`TIAError.emi`); complex values (`unsupportedDataType`) |
| Tofwerk | h5 | no | — | **missing** | test_tofwerk.py: allclose, approx, array_equal | not planned | ToF mass spectrometry |
| Topspin | app5 | no | — | **missing** | test_topspin.py:  | not planned | NMR |
| TriVista | tvf | no | — | **missing** | test_trivista.py: allclose, explicit rtol/atol/decimal in places, isclose | not planned | Raman TVF |
| TVIPS | tvips | yes | `FormatoTVIPS` `TVIPSReader` (FormatoKit#97), unproven | **missing** | test_tvips.py: allclose, explicit rtol/atol/decimal in places | useful | a reader exact against RosettaSciIO 0.16.0 on synthetic files; no recording from a camera was available, so the format is not claimed; not written |
| USID | h5, hdf5 | yes | — | **missing** | test_usid.py: allclose | not planned | scanning-probe/PFM HDF5 layout |
| ZSPY | zspy | yes | `FormatoHSPY` `HSPYReader` (FormatoKit#193) | **partial** | test_zspy.py: allclose, array_equal, equal | useful | read, exact against RosettaSciIO 0.16.0 with zarr 2.18.7 on six public scans and planted files (the 4D-STEM scans section); not written |

## Rows with no RosettaSciIO plugin

| Counterpart | Kit | State |
|---|---|---|
| h5py low-level | `HDF5Reader`, `HDF5AppendWriter`, `HDF5SlabReader` | pinned exact to h5py 3.16.0; compound, other enum, array and vlen data, references, external links not supported |
| h5py's boolean attribute (`numpy.bool_`) | `HDF5WriteSession.setBoolAttribute` | write pinned exact to h5py 3.16.0 (`tools/hdf5-bool`, FormatoKit#141): an enumeration over a signed 8-bit integer, FALSE = 0 and TRUE = 1, scalar, on the root, a group and a dataset, true and false, the type read back member by member equal to h5py's own; h5py's reading of the kit-written file as `numpy.bool_` is pinned once `swift-bool.h5` and its `check-result.json` are committed (written on the Mac); `HDF5Reader.attribute` reads it as the integer 0 or 1 |
| h5py's boolean array (NumPy `bool`, orix's and kikuchipy's `is_in_data`) | `HDF5WriteSession.writeBools` | the type of `writeBool` (an enumeration over a signed 8-bit integer, FALSE = 0 and TRUE = 1), one-dimensional, contiguous; read back exact by `HDF5Reader.readBooleans` (`HDF5BoolArrayTests`, FormatoKit#170). orix 0.15.0's own reading of a crystal map written with it is EMSuite/Electron-Microscopy-Studio#184's round trip |
| h5py's chunked dataset written by hyperslab | `HDF5SlabWriter` | a new file with one chunked, unfiltered numeric dataset filled a slab at a time from the caller's memory (no copy kept), published by atomic rename only when every element was written; a cancel, a failure or an abandoned writer leaves no file (FormatoKit#142). Pinned through FormatoHSPY's layout pins (the data's bytes, type, shape and chunk shape exact) and its footprint test (a 256 MiB cube in 1 MiB slabs grows the footprint by a few slabs at most) |
| h5py's LZF filter (`lzf_filter.c`, liblzf 3.6 `lzf_decompress`) | `LZFFilter`, registered by the shared loader (filter 32000) | decode only, pinned exact to h5py 3.16.0 (`Fixtures/lzf`: shuffle, Fletcher-32, edge chunks, an uncompressed chunk) and to RosettaSciIO on `stream-lzf.emd`; liblzf's input checks on |
| py4DSTEM EMD 1.0 4D datacube (py4DSTEM f050d207) | `HDF5Datacube` | pinned for explicit rank-four numeric datasets; a full-length dim vector reads when uniform within rtol 1e-7 of the larger of value and step (`assert_allclose` float64 default; py4DSTEM writes `np.linspace` vectors in full), nonlinear coordinates refused |
| py4DSTEM BraggVectors | `BraggVectorsEMD`, `HDF5WriteSession.writeBraggVectors` | read and write pinned; origin maps and `_v_cal` not written |
| EMD 1.0 bundle writers | `EMDDatacubeWriter`, `writeEMDCalibration`, maps | write pinned |
| PNG with text chunks | `FormatoPNG` | write pinned; no interlacing, palette |
| TIFF app image (named option) | `TIFFAppImage` | pinned to macTEM cb6e164 on 149 cases; a colour TIFF read as its brightest channel (`colour: .brightestChannel`, FormatoKit#93) equals NumPy 2.5.4 `rgb.max(axis=-1)` exactly on 3 tifffile-written files |
| kikuchipy 0.13.1 and orix 0.15.0 (EBSD; RosettaSciIO has no EBSD plugin) | `FormatoEBSD` (FormatoKit#147) | readers pinned exact, the writers by round trip and the consumer's byte bundles; section EBSD below |
| `rsciio.load` (extension guess then plugin check) | `FormatoLoader.sniff/load` (product `Formato`, 0.9.0) | extension plus first bytes (a `.emi` by its extension, as RosettaSciIO; a `.ser` loads alone, as RosettaSciIO reads it); 4D formats named, not loaded |

## MSA (0.9.0)

`MSAReader` is `parse_msa_string`/`file_reader`; `MSAWriter` is `file_writer`. Pinned on RosettaSciIO's 11 public MSA files and 66 planted
texts (keywords with unit suffixes, exponents with spaces, bad numbers, repeated TITLE/COMMENT, `TIME` and `DATE` strptime edges, XY
data, CR/LF/CR-only newlines, Latin-1), read bit for bit (data, axis, mapped metadata in DTBox's tree order, keywords in order); the
writer's bytes equal RosettaSciIO's for the public files and planted texts read and written back (`Y`, `XY`, `format=None`, own
separator, with and without the original keywords) and for 19 synthetic signals (TEM and SEM EDS, EELS, CL, long titles, dates, float32
and integer data, NaN, Latin-1 and non-Latin-1 text, UTF-8). Test tolerance in RosettaSciIO: `assert_allclose` defaults; the kit is exact.
Registered deviations: (1) a numeric keyword that does not convert stays a string in RosettaSciIO and breaks HyperSpy later; the read is
refused when it is `XPERCHAN` or `OFFSET`; (2) the writer checks `format` before opening the file (RosettaSciIO truncates first);
(3) RosettaSciIO's writer rewrites its module-level keyword table for an SEM signal, which changes every later read and write in that
process; the kit does not; (4) metadata numbers print as Python floats (a Python int metadata value would print without `.0`); an
axis scale or offset of exactly 1 or 0 on a spectrum read from a file that has no `XPERCHAN` or `OFFSET` prints as the int RosettaSciIO's
reader defaults to; (5) the header comment names `creator` (default "FormatoKit"), not RosettaSciIO's version; (6) `General.time` is
never written (RosettaSciIO tests `"General.item"`, a typo, as RosettaSciIO does; kept); (7) a file that ends without a keyword line below its data (`#ENDOFDATA`) and with
fewer points than its `NPOINTS` is refused as cut off, and `MSAReader.read(path:)` refuses a file without a single point; RosettaSciIO reads
a shorter spectrum and an empty one (`MSAReader.parse` still gives the empty one).

## Reader options (RosettaSciIO 049e7d70's `file_reader` arguments, for the formats FormatoKit holds)

| Plugin | Argument | FormatoKit |
|---|---|---|
| DigitalMicrograph | `lazy` | always lazy (`FormatoLazySignal`, positioned reads); `load()` is the eager array, registered equal (L1) |
| | `order`, `optimize`, `chunks` | no: C order as stored; dask chunking has no counterpart |
| EMD (Velox) | `lazy` | images lazy per frame (L1); spectrum images eager, as RosettaSciIO's `lazy=False` (its `lazy=True` sparse COO path, whose float counts beyond 2^24 differ, is not ported); the moved spectrum-stream reader decodes eagerly into CSR |
| | `select_type="images"` | `VeloxImageSignals`: stored type and RosettaSciIO's titles (step 3) |
| | `select_type="spectrum_image"`, `first_frame`, `last_frame`, `sum_frames`, `sum_EDS_detectors`, `rebin_energy`, `SI_dtype` | `VeloxSpectrumImageSignals` with `VeloxSpectrumImageOptions` (step 4): all six, RosettaSciIO's defaults, pinned on 10 public, 12 planted and 6 SpectroKit files over ten option sets. The moved `VeloxEMDReader.readSpectrumImage(frames:)` keeps SpectroKit's rules |
| | `select_type="single_spectrum"` | `VeloxSpectrumSignals` (0.9.0): `Data/Spectrum` as RosettaSciIO returns it (Stack and Energy axes, the HyperSpy mapping, date and time under any time zone), pinned on 15 planted files and the public ones; read only from a `Spectrum` or `SpectrumStream` file as RosettaSciIO does |
| | `load_SI_image_stack` | the default only (the first frame of an SI file's images) |
| | `dataset_path`, `stack_group` (NCEM / Berkeley EMD) | no: NCEM EMD is not read |
| TIFF | `lazy` | always lazy (L1) |
| | `force_read_resolution`, `multipage_as_list`, `hamamatsu_streak_axis_type` | no: refused branches, or the default |
| EMPAD | `lazy`, `q_calibration` | memory-mapped on a Mac, read in pieces on an iPad (`FormatoFileStorage`); `EMPADReader(path:qCalibration:)`, XML calibration by default |
| | `remove_nans` | default false only: preserves all stored Float32 bits |
| MSA | `lazy`, `encoding` | `MSAReader.read(path:encoding:)`; lazy is not supported by RosettaSciIO either; `encoding` latin-1 (default) or UTF-8 |
| | writer `format`, `separator`, `encoding` | `MSAWriter.encode/write`, byte-pinned (`Y`, `XY`, own separator, UTF-8) |
| Writers (EMD NCEM, TIFF) | `file_writer` | no writing yet |

## Inside the pinned formats: what is not yet equal

- **DM image stacks (Electron-Microscopy-Studio#536).** `DM4Experiment.imageStack` reads one frame at a time at the stored type; frame `i` is
  RosettaSciIO's `data[i]`, the axes its axes, exact on planted stacks (uint16, float32, int32; `tools/dm-stacks-lines`). A stack is three
  dimensions longer than 1 with no axis in eV or keV and no spectrum format or signal, whose first two axes make a picture: both lengths, both
  of diffraction space, or one or both without a unit, but not when the last two axes alone are of diffraction space (a line of diffraction
  patterns, refused). Refused by name: Data Order Swapped, RGB and complex.
- **DM EELS line scans and lone spectra (Electron-Microscopy-Studio#535).** `DM4Experiment.readEELSSpectrumImage` also reads [energy, x],
  [x, energy] and [energy]: a line is `ny` 1, a spectrum 1 x 1. The energy axis is the one in eV (RosettaSciIO takes the first dimension of a
  "Spectrum" as energy and does not look at units; equal wherever the file names eV, exact on planted files, and on real ones: 3 lone
  spectra and a line of 512 in momentum; no real line scan across a specimen was found). Both axes in eV, none in eV, a
  camera picture, Data Order Swapped and a signal tag that says something else (cathodoluminescence) are refused by name instead of guessed.
- **TIFF LZW (equal since FormatoKit#90).** Compression 5 as TIFF 6.0 §13 defines it (Adobe, 1992; the LZW of Welch, *Computer* 17(6), 1984):
  codes MSB first, 9 to 12 bits, ClearCode and EndOfInformation, the width growing one code early, as libtiff and imagecodecs' `lzw_decode`
  (tifffile's decoder) read it; Predictor 2 (§14, integers, per sample) and 3 (Adobe Photoshop TIFF Technical Note 3, libtiff's `fpAcc`, floats)
  undone row by row. 12 tifffile-written files under `Tests/FormatoTIFFTests/Fixtures/lzw` (`tools/tiff-lzw/generate.py`, `pins.json`): float32
  over several strips (GMS), 8, 16 (both byte orders, signed), 32-bit integers and RGB behind Predictor 2, float32 (both byte orders) and float64
  behind Predictor 3, a noise image whose stream clears the table seven times, a three-page stack; bytes equal to tifffile's. Exact (readers are
  tested exact). Refused by name: the pre-6.0 old-style LZW, a strip that decodes short, any other compression (JPEG, ZSTD, ...).
- **TIFF tiles, Deflate and PackBits (equal, FormatoKit#6).** Tiled pages (TIFF 6.0 §15; edge tiles cut), Deflate (8 and 32946, RFC 1950/1951;
  Predictors 2 and 3; the Adler-32 checked) and PackBits (§9), in strips or tiles and either byte order: bytes equal to tifffile's on the
  files of `tools/tiff-layouts`. A Deflate stream that ends early, fails its checksum, or runs on far past its rows is refused. The kit is more lenient than
  tifffile, which refuses every stream longer than its rows: one that ends within 4096 bytes past them, within their own size again, or
  within the rows of a full strip (a short last strip stored whole; at most 64 MiB of surplus) is read, the surplus dropped after its checksum was compared.
- **TIFF shaped series (equal since 0.11.0).** tifffile's `series_shaped` (the description `{"shape": [...]}` that `imwrite(array)` stores, with
  `axes`, `name`, `truncated` and any user keys, or the old `shape=(...)`), `check_shape`, `reshape_axes`, the contiguous (one IFD, the data
  after it) and appended-series cases, and `pyramidize_series(reduced=True)`: 48 tifffile-written files under `Tests/FormatoTIFFTests/Fixtures/shaped`
  (`tools/shaped-tiff/pins.py`, `shaped-pins.json`), every dtype the layout takes in both byte orders, classic and BigTIFF, 2D to 5D,
  RGB and RGBA, truncated, several series, a pyramid; bytes, shapes, axes, metadata and every refusal equal to RosettaSciIO's. A shaped
  series is not squeezed, so a length-1 dimension stays and an unnamed axis ("Q") is named "None", as RosettaSciIO names it. A description
  tifffile cannot use (not a multiple of the page, bad JSON) falls to the generic rule, as it does; one it raises on (no `shape` list, an axes
  code RosettaSciIO has no name for, data past the end of the file) is refused. Left, refused by name: SubIFD series, OME, a description
  in a second ImageDescription tag (`description1`).
- **TIFF vendor branches not ported:** Zeiss SEM (`sem`), TVIPS, Olympus SIS, JEOL SightX, Hamamatsu streak (11 of the
  public files); `force_read_resolution`; `multipage_as_list`. Each is refused by name by default.
- **TIFF vendor axes (equal, opt-in).** `TIFFVendorBranches.readWithVendorAxes` reads the axes of `_axes_zeiss` (tifffile's
  `read_cz_sem` unnamed value 3 x 1024 / page width, m), `_axes_tvips` (the v2 record's PixelSizeX/Y in nm, on their own axes as since RosettaSciIO 0.16.0, else the
  resolution tags x 1e-2 in m) and `_axes_jeol_sightx` (TEM MAG and DIFF over the resolution tags, the XML through
  `XmlToDict`): bit-equal to the pinned axes on the 7 public files (3 Zeiss SEM incl. the multipage one, TVIPS, 3 JEOL
  SightX; `TIFFVendorAxesTests`), planted files for each branch on CI. Not ported: the vendor metadata mappings
  (`mapping_cz_sem`, `get_tvips_mapping`, `get_jeol_sightx_mapping`, the JEOL date and title), so the default still refuses
  and the option flags the signal; Olympus SIS (the public file is JPEG-compressed) and Hamamatsu streak axes.
- **ImageJ units (a stated difference, opt-in in `TIFFSignals`).** RosettaSciIO's `_add_axes_imagej` translates only "micron" and leaves
  other scales without a unit. `TIFFAppImage`, and `TIFFSignals` with `imageJUnits`, also read nm, pm, µm (also as `\u00B5m`), Å, mm, m and
  their reciprocals from ImageJ's own `unit=` line. Not read: a file whose ResolutionUnit says inch or centimetre and that has no DM tags (an
  editor that re-saved it wrote a print size over the scale), and "inch", "cm", "pixel" and a bare "A". `TIFFSignals`' default is RosettaSciIO's.
- **TIFF layouts:** JPEG and other compressions, planar 2, palettes applied (`TIFFAppImage` reads an 8-bit palette that is the plain grey
  ramp, as SEMs write it, as grey, and so the ramp with Zeiss SmartSEM's colours at every ninth entry, where a pixel is shown as the grey of its number), YCbCr, bit depths other than 8/16/32/64. Refused by name.
- **TIFF tags tifffile drops or reads elsewhere:** unknown types are kept by the walker (tifffile drops them); pointer tags
  keep their stored field (tifffile reads the structure). The Velox XML 34683 and TIA tags are read as stored, not
  interpreted (no RosettaSciIO rule to port).

- **DM types refused by name:** complex64 and complex128 (types 3, 13), packed complex (27, 28, 5), RGB (8, 23), bool (14):
  RosettaSciIO reads them (47 of the public signals). Next DM lane.
- **DM metadata mapping:** step 1 maps the title, the file name, the signal type and the beam energy. RosettaSciIO's mapping
  also covers date and time, stage tilts, magnification, camera length, the EELS and EDS detector fields, exposure, the CL
  fields and the intensity calibration: each to be added with its pins.
- **DM post-processing:** RosettaSciIO's `to_signal1D` for a spectrum image and `squeeze` are HyperSpy's step; FormatoKit
  returns the file reader's dictionary, as RosettaSciIO's `file_reader` does.
- **DM EDS axis names:** RosettaSciIO names an EDS energy axis "x" (its `("EDS", "EDX")` test never matches its own "EDS_TEM");
  FormatoKit does the same on purpose. A fix belongs upstream first.
- **DM big-endian files** are refused by name (a review generated some); none exists in the public set.
- **Malformed DM files RosettaSciIO raises on** and FormatoKit reads with defaults: a calibration without `Units`, no
  `Calibrations`, no `ImageTags`, a `source` group without `Tags at creation`; and more calibration groups than dimensions
  (RosettaSciIO takes the last n, FormatoKit the first n); empty or array-only `spim` / `spim.eels` / `Monarc Spectrometer`
  groups; tag names holding "."; strings over 4 KiB. The moved DM walk does not expose these; a later
  deliberate change of it can.
- **Velox images: stored type and titles (equal since step 3).** Every public, planted and owner image in its stored type
  and with RosettaSciIO's title (`Operations`, `DetectorInformation`, the label maps). Left:
  an `Operations` kind or `Displays/ImageDisplay` stored as one dataset instead of a group is refused (Python iterates
  its JSON in written order); no file seen has one.
- **Velox complex images** (DPC, half FFT; FormatoKit#204) are read as RosettaSciIO's `_read_image` returns them: exactly its three
  compound types of two little-endian float32 (`realFloat` / `imagFloat`, and the pairs ending `HalfEven` and `HalfOdd`), the FFT
  the stored half, not mirrored and not centred. The data model has no complex type, so RosettaSciIO's complex64 array is
  `VeloxEMDReader.readStoredImageFrame` (float32 of shape `[height, width, 2]`, the same bytes) and
  `VeloxImageSignals.signal(_:part:)` (one part, with the image's axes, title and metadata); `signal(_:)` and `FormatoLoader` still
  refuse the image by name. Exact against RosettaSciIO 049e7d70 (`PinsTests`) and 0.16.0 (`VeloxComplexImageTests`) on its four
  public files that hold one and on planted stacks. Its `real + 1j * imag` loses the sign of a zero and makes a real part beside an
  infinite or NaN imaginary part NaN; the kit keeps the stored bits. Its public files hold one frame each (a 2 x 2 crop for DPC),
  so a complex stack is proven on planted files only. Any other compound type is refused; RosettaSciIO returns it as a structured array.
- **Units outside FormatoUnits** (m and s with SI prefixes, their inverses, dimensionless) refuse the image: Pint also
  reads "px", "Å", "nanometre" and more.
- **Velox spectrum images (equal since step 4).** EDS and EELS spectrum images as RosettaSciIO's `select_type="spectrum_image"`
  returns them, every option, the counts wrapping in the stream's type as its jitted loop does.
  Left, deliberate deviations (refused here where RosettaSciIO reads): a first image whose grid differs from ScanSize x
  ScanArea; a stream that is not one uint16 column; a channel at or beyond the bin count (RosettaSciIO writes outside the
  voxel); frames not summed with no frame left or `last_frame` 0; streams of different bin counts read apart; no FrameTime with
  frames not summed; numpy dtype aliases as `StreamEncoding`; EELS in a type outside the ten or with string calibrations. Not
  ported: `lazy=True`, `load_SI_image_stack`; `select_type=None` is `FormatoLoader.load` (spectra, images, spectrum images in RosettaSciIO's order).
- **Velox detector order (equal since 0.0.3):** `VeloxMetadata.detectors` follows the written order of the `Detectors` keys,
  as RosettaSciIO's `json.loads`, so the energy axis and the detector-metadata match take the same entry (since 0.0.3).
  Left: a key written twice in one object reads its first value here and its last in Python (no file seen has one).
- **Velox metadata mapping:** the image path maps the file name and the beam energy; `VeloxSpectrumSignals` (0.9.0) maps every field
  RosettaSciIO's `_get_mapping` maps for a single spectrum. **`Sample.elements` of a single spectrum:** a `FormatoValue.texts` list, as
  HyperSpy 2.4.0 sets it when it applies RosettaSciIO's `_convert_element_list` (`d.keys()[0]` works only on HyperSpy's
  `DictionaryTreeBrowser`, whose `keys()` sorts the slugified keys; the version picks `SharedProperties/EDSSpectrumQuantificationSettings`
  from 11 on, `Operations/ImageQuantificationOperation` before; `atomic_number2name` 1 to 119). Where Python raises (no entry, an entry
  that is not an object, `int()` refusing, an atomic number outside the table, `int(version)` refusing) the read is refused, as HyperSpy's
  `load` raises. The four file-level groups are parsed as `read_file` parses them, so a malformed entry refuses the read. Exact against
  planted files and, when unzipped by `tools/test.sh`, the public ones (`tools/velox-elements/pins.py`). **`Sample.elements` of a spectrum
  image:** the same rule (`VeloxSampleElements`) on every EDS signal of `VeloxSpectrumImageSignals`, summed or one per stream, with
  `select_type="spectrum_image"`; a reader refusal comes first, as HyperSpy maps after the reader returns; no settings entry gives no
  entry; EELS spectrum images carry none. Exact against 8 planted `si-el-*.emd` files, with and without `sum_EDS_detectors`, and the
  7 public RosettaSciIO spectrum-image files (`Test SI 16x16 215 kx.emd`: C, O, Ca, Cu). Left, refused here where Python
  reads (no file has one): two keys of the settings group or of one entry that slugify alike (HyperSpy merges them); an empty entry
  dataset in the four groups (RosettaSciIO logs a warning and keeps what it read); `NaN`/`Infinity` in their JSON (`json.loads` accepts
  them, `JSONSerialization` does not). `_parse_image_display` is not run for a SpectrumStream file's spectra. **Live and real time of a single
  spectrum:** RosettaSciIO maps only `DetectorMetadata.LiveTime`/`.RealTime`, which no public single spectrum holds; Velox 4 to 13 store
  them per segment in `Detectors`. `VeloxEMDReader.spectrumMetadata()` gives each spectrum's metadata and
  `VeloxMetadata.binaryResultSegmentTimes` the segments whose name contains `BinaryResult.Detector` (not disabled), to the bit against
  `float()` of RosettaSciIO's `original_metadata`; not in the signals' metadata. The images and spectrum images keep the narrower
  mapping (camera length, magnification, instrument and stage are in `AcquisitionMetadata.velox`; for a spectrum image
  `AcquisitionMetadata.velox(spectrumImage:)` from `VeloxEMDReader.spectrumImageMetadata()`, 0.11.0, camera length, magnification and beam
  energy to the bit against RosettaSciIO's returned mapping). **Live and real time of a spectrum image (0.11.0):** RosettaSciIO maps none
  (asserted by `tools/velox-times/pins.py`); `VeloxMetadata.segmentTimes` (seconds per enabled X-ray segment) and `commonLiveTimeSeconds`/`commonRealTimeSeconds` (where every enabled segment states the same),
  read from the Metadata of the first `Data/SpectrumImage` group (`VeloxEMDReader.spectrumImageMetadata()`), where they are the totals of the scan (the stream's columns hold one frame); not in the signals' metadata, which stays RosettaSciIO's. Exact
  against planted files, no RosettaSciIO value to compare; unvalidated beyond the one owner file's order of magnitude.
  **Pixel size (0.11.0):** `AcquisitionMetadata.pixelSize` (rows, columns, unit as stored) from `BinaryResult.PixelSize`, `.rosettaSciIO`
  only; equal to RosettaSciIO's axis scales after the conversion they went through.
  **EELS spectrum images:** RosettaSciIO maps nothing for them (its EELS dictionaries hold the title and file name only, asserted by
  `tools/velox-eels/pins.py`), so the EELS signals stay that. `VeloxEMDReader.eelsSpectrumImageMetadata()` reads each
  `Data/EelsSpectrumImage/<id>/Metadata` in the signals' order, and `AcquisitionMetadata.velox(eelsSpectrumImage:)` gives the beam energy
  (exact against RosettaSciIO's mapping for the EDS signal of the same file and pyEELSMODEL eed9f072's E0), the collection semi-angle
  `EnergyFilter.CollectionAngleRange.End` × 1e3 mrad (exact against pyEELSMODEL's `emd_reader` beta) and the convergence semi-angle
  `Optics.BeamConvergence` × 1e3 mrad (no published reader reads it: labelled unvalidated), `.rosettaSciIO` only. A stored angle that is
  not a finite positive number is nil (pyEELSMODEL passes a 0 through as beta). Planted file, plus RosettaSciIO's public EELS file when
  unzipped.
- **Lazy reading:** registered equal to eager for DM (positioned reads) and Velox images (per frame). Not yet
  memory-mapped; no chunked HDF5 reads beyond the moved reader's blocks.
- **Writing:** none for RosettaSciIO's formats. FormatoKit writes only the EMD 1.0 bundle writers (`EMDDatacubeWriter`, calibration, maps), `FormatoPNG`, `BraggVectorsEMD` (py4DSTEM EMD 1.0), `HDF5RootAttributes` (a sidecar's root string
  attributes) and `FormatoFileWrite` (a Foundation file replace helper); see the sections below.

## Merlin conventions

`MIBReader` defaults to RosettaSciIO `file_reader` at 049e7d70: fastest-first `navigationShape`, Python frame slices, singleton squeezing then a flip of the penultimate axis, integer pixels and timestamp/exposure metadata. Malformed/trailing partial frames are refused rather than silently truncated. Timestamp inference accepts UTC timestamps with up to nine fractional digits. No writable mmap, dask chunks or raw unpacking.

`MIBConvention.appScanXY` uses the original reader at c809679c: a required ScanX/ScanY companion, 1x1 / 2x2 / 2x2G assemblies (the frame is the assembly's 256 / 512 / 514 square, as that reader read it: a header without a detector width and height, or with ones that disagree with the assembly, is read the same way; such a header is refused by RosettaSciIO's convention, which needs both; tested on planted copies of the app fixtures, equal to their pinned bytes), unsqueezed scan axes, no flip, and Float32 conversion (including UInt32 rounding). Slicing/explicit navigation are refused in this convention. Merlin's own `.hdr` has no ScanX/ScanY: then the scan is Frames per Trigger columns by Frames in Acquisition / Frames per Trigger rows (RosettaSciIO 049e7d70's `navigation_shape` inference from the header), and the frames on disk must be exactly that many; one frame per trigger, a remainder or a count that disagrees is refused (RosettaSciIO would fall back on timestamps; the app convention never infers a scan from timing). `MerlinSet.containing(_:)` finds Merlin's "save to multiple files" layout by name (`<stem>1.mib` … `<stem>N.mib`, consecutive from 1, beside `<stem>.hdr` and with no `<stem>.mib`; no folder listing, so it works under the App Sandbox's metadata access) and `MIBReader(set:)` reads the parts in order as LiberTEM's `MIBDataSet` does (RosettaSciIO reads one file at a time): every part has the first part's frame layout and starts at the frame number after the previous part's last, so a missing or misordered part is refused. Checked on the public SrTiO3 save (Zenodo 10.5281/zenodo.5113449, 64 parts, 128 x 128 scan; `FormatoKitParityTests` `PublicMerlinSetTests`, skipped without the data folder). Both references refuse raw R64. `tools/mib/generate.py` compiles the pinned app initializer and pixel reader with an identity crop/bin view, records its output bytes, and pins rsciio data, axes and mapped metadata. All fixtures are synthetic, compressed and under 1 MB together.

## Acquisition metadata and file writing (FormatoCore)

`AcquisitionMetadata` / `MetadataReading` carry high tension, magnification, camera length, detector, dwell, exposure,
date, instrument and mode with rules (a) to (g) stated in the source header. They are not a RosettaSciIO structure:
each format reader compares its values with rsciio's metadata (see the DM, MRC, TIFF and Velox rows) and states where
the nil and unit rules differ. `GuardedXML` has no rsciio counterpart (rsciio parses unguarded); `FormatoFileWrite.write`
is a Foundation helper. `formatoDisplayFileName` equals the app's `displayFileName` (test `testDisplayFileNameEqualsTheAppsCopy`).

## Acquisition metadata (round 4, `tools/acq-metadata`)

Every reader below takes a convention. **`.rosettaSciIO`** (default): RosettaSciIO 049e7d70's `mapping` applied the way HyperSpy applies
it, for every field it maps (no positivity rule, its tag choices and mode tests, its unit arithmetic); a field it does not map is read by
the consumer's rule and labelled `AcquisitionMetadata.unvalidatedNote`. **`.app`**: the consumer's reader, compiled unchanged from macTEM
cb6e164 and pinned. Pins: synthetic files written byte by byte (`generate.py`), RosettaSciIO's returned mapping, the consumer's output.

| Format | RosettaSciIO maps | `.rosettaSciIO` differs from `.app` by |
|---|---|---|
| DM (`AcquisitionMetadata.dm`) | beam energy, camera length, magnification, dwell, camera exposure, mode, microscope, date, time | a stack-builder image is read from `source.Tags at creation` instead of the direct tags; zero and negative values are kept; camera length is `STEM Camera Length` in every non-TEM mode (SEM included) and `Indicated Magnification` for TEM diffraction; the mode is STEM / SEM / TEM; the dwell and exposure follow the signal type (EELS: its acquisition time; X-ray: neither; CL: the DigiScan sample time; an image: the DigiScan sample time, else the detector exposure) and the exposure has no second copy; from 0.3.1 also the stage, probe current, operator, specimen and the EELS, X-ray (EDS), CL and SI groups (`signalNumbers`/`signalTexts`, keyed by RosettaSciIO's metadata path; the last parsing date source wins, as the mapping order has it); the instrument is untrimmed. Date and time are joined into one stamp; dateutil's guessing is not ported (the layouts in the source header only). |
| MRC (`.mrc`) | magnification, exposure, stage tilts and position of the 128-byte per-section FEI header (NEXT = 128 KiB) | `.app` reads the FEI1/FEI2 extended-header record by bitmask (HT, camera length, dwell, detector, date, instrument, mode); `.rosettaSciIO` reads neither (RosettaSciIO does not) and ignores the machine stamp. |
| TIFF, FEI SEM INI (`tiff`) | `mapping_fei`: HV, dwell, date, time, system type, stage x/y/z/rotation/tilt, working distance, beam current, user | zero HV and dwell are kept; the date goes through the kit's dateutil port (day-first above 12 as the app); the detector is unmapped and labelled. |
| TIFF, Velox XML (tag 34683) | none (no plugin reads the tag); the same schema's EMD mapping | acceleration voltage and camera length (every mode) are the EMD mapping's `float(x) / 1e3` and `* 1e3`, unguarded; from 0.3.1 the microscope is `Instrument/InstrumentClass` (the model in `instrumentModel`) and the stage is the EMD mapping's; the other values keep the app's rules and are labelled. |
| EMD, Velox (`velox`) | beam energy, camera length (every mode), `StemMagnification` as magnification, `InstrumentClass` as microscope, stage tilts and position | `.rosettaSciIO`: the microscope is `InstrumentClass` (0.3.1; `VeloxMetadata.instrumentClass`), the stored model is `instrumentModel`, labelled; stage tilts (radians to degrees, 3 decimals) and position (6 decimals) as RosettaSciIO rounds them (position needs all three coordinates). Magnification, camera length, exposure and mode are read (the app leaves them `unread`); `.app` reads none of the 0.3.1 fields. |

## Acquisition metadata coverage (0.3.1)

For each format FormatoKit reads: what RosettaSciIO 049e7d70 maps into `metadata` (its `original_metadata` to `metadata` mapping, applied as HyperSpy
applies it) against what `AcquisitionMetadata` (`.rosettaSciIO` convention) or the reader's own signal metadata exposes. **R** = read and pinned to
RosettaSciIO; **N** = RosettaSciIO maps it, the file can carry it, FormatoKit does not read it; **-** = RosettaSciIO maps nothing for this format
(or the file does not carry it); **L** = read by the consumer's rule and labelled `unvalidated`; **P** = RosettaSciIO maps nothing,
read and pinned to another published reader (pyEELSMODEL for the Velox EELS collection angle). MIB has no `AcquisitionMetadata`; its
RosettaSciIO `metadata` is returned whole on the signal, as EMPAD's is (pinned, `docs/parity.md` rows above). `EMPADReader.acquisition` adds the high
tension, nominal camera length and exposure of an EMPAD header (4DSTEM-Studio#585), which RosettaSciIO does not map; the exposure's unit is not in the
file, milliseconds are assumed and its note says so. The 4D HDF5 (py4DSTEM EMD 1.0) reader has no
RosettaSciIO plugin to compare with: its calibrations are the file's (`R/Q_pixel_size`, `probe_semiangle`), not acquisition metadata.

| Field | DM | MRC (FEI 128 B) | TIFF FEI SEM | TIFF Velox | EMD Velox | EMPAD | MIB |
|---|---|---|---|---|---|---|---|
| beam energy | R | - | R | R | R | L | - |
| magnification | R | R | - | L | R | - | - |
| camera length | R | - | - | R | R | L | - |
| convergence angle | R (EELS signal) | - | - | - | L (EELS SI) | - | - |
| collection angle | R (EELS signal) | - | - | - | P (EELS SI) | - | - |
| dwell time | R (image, CL, EELS scan) | - | R | L | L | - | R |
| exposure time | R (image, EELS) | R | - | L | R | L | - |
| microscope | R | - | R | R (`InstrumentClass`) | R (`InstrumentClass`) | - | - |
| detector | L | - | L | L | L | - | - |
| date, time | R | - | R | L | R (time zone: the Mac's) | R | R |
| acquisition mode | R | - | - | L | R (code) | - | - |
| stage tilt alpha, beta | R | R | R (`StageT` as alpha) | R | R | - | - |
| stage x, y, z | R | R | R | R | R | - | - |
| stage rotation | - | - | R | - | - | - | - |
| working distance (SEM) | - | - | R | - | - | - | - |
| beam current | R | - | R | - | - | - | - |
| operator | R | - | R | - | - | - | - |
| specimen description | R | - | - | - | - | - | - |
| probe area | - | - | - | - | - | - | - |
| EELS acquisition time, frame count, aperture, spectrometer | R | - | - | - | - | - | - |
| EDS (TEM) elevation, azimuth, solid angle, live and real time | R (X-ray signal) | - | - | - | per detector in the spectrum-image readers | - | - |
| CL spectrometer, detector, grating, wavelengths, frames, integration time, format; SI mode and drift | R (CL signal) | - | - | - | - | - | - |
| Velox EDS number of frames, detector gain/offset | - | - | - | - | read by the spectrum-image readers (`VeloxSpectrumImageSignals`) | - | - |
| camera pixel pitch (`cameraPixelPitch`, after 0.11.0) | R (CL signal, as `Detector.pixel_size` too); every other signal: the tag as stored. A GMS TIFF's tag 65027: the same rules (RosettaSciIO reads no tag 65027) | - | - | - | not read yet | - | - |

"Probe area" is mapped by none of the RosettaSciIO plugins compared here. Conversions follow RosettaSciIO per format and are named in each reading's
`note` (DM stage position stored value x 1e-3; Velox degrees to 3 decimals and metres to 6; MRC and the FEI INI as stored): RosettaSciIO's own units
are not uniform across formats. Edges: the DM signal-type groups are keyed by RosettaSciIO's spelling of the tag names (spaces, as DM writes them);
array-valued tags (CCD read area, binning pair) are not in the kit's scalar tag maps and are not read. The CCD pixel size pair
(`Acquisition.Device.CCD.Pixel Size (um)`, a struct of two numbers) is read from the image object (after 0.11.0): `AcquisitionMetadata.dm(_:)`
gives it as `cameraPixelPitch` (rows, columns, "um"; columns from the first stored number) under both conventions, and for a CL signal
RosettaSciIO's `Detector.pixel_size` (the first number when the first two are equal, else absent: RosettaSciIO keeps the tuple). Pinned on
RosettaSciIO's public `test-MonoCL_spectrum-ccd.dm4` and `test-MonarcCL_spectrum-ccd.dm4` (20.0, its own tests' value; fetched at 8363d24,
the same bytes and the same mapping line as the pinned 049e7d70) and on `EELS_SI.dm4` (14.0, a US1000 behind a spectrometer; RosettaSciIO maps
nothing there, so `.rosettaSciIO` labels it unvalidated; `.app` reads it as well, an extension of the consumer's rules); `dm(numbers:strings:)`
cannot see it. A GMS-saved TIFF's tag 65027 stream gives the same reading by the same rules (`AcquisitionMetadata.tiff`, after 0.11.0): 14 x 14
on RosettaSciIO's public `test_loading_image_saved_with_DM.tif` (a BM-UltraScan), labelled unvalidated under `.rosettaSciIO`. RosettaSciIO's TIFF
plugin parses no tag 65027 (it reads only the DM scale, unit and intensity tags 65003-65025), so there the pitch is the pitch when the file records
it, as every other value the kit reads from that stream. The binned frame pixel
(`Acquisition.Frame.CCD.Pixel Size (um)`: 2000 x 20 and 364 x 14 on those files) is not read. DM EELS scan dwell is
`seconds x 1e6` in `dwellUS` (the pin divides back; exact for dyadic times). RosettaSciIO's other TIFF vendor mappings (JEOL SightX, Zeiss SEM, TVIPS)
are out of scope: the kit refuses those branches by name. The Velox `.emd` reader reads each stage coordinate alone since 0.3.1.

**Still missing at 0.3.1.** (1) Array-valued DM tags (CCD read area, binning pair): the kit's tag maps are scalar (the pixel size pair is read since, above, from a DM image object and a GMS TIFF's tag 65027 stream:
`dm(numbers:strings:)` still loses it, and an unequal pair on a CL signal has no `Detector.pixel_size`, where RosettaSciIO keeps the tuple). (2) DM signal-group tag names are matched in DM's own spelling, not slug-equivalent; a differently spelled tag is missed (checking needs a real vendor file). (3) RosettaSciIO's other TIFF vendor mappings (JEOL SightX, Zeiss SEM, TVIPS): refused by name. (4) Probe area: mapped by none of the compared plugins. (5) MIB has no `AcquisitionMetadata` (its RosettaSciIO `metadata` is returned on the signal, pinned). (6) 4D HDF5 / EMD 1.0: no RosettaSciIO plugin to compare with.

## Image readers (round 4)

- **MRC** `MRCReader` equals RosettaSciIO's `file_reader` (data bytes, dtype, shape, axes names, sizes, scales and offsets bit for bit) on 17
  synthetic files (`tools/acq-metadata/generate.py`): float32/int16/uint16/uint8 images, a stack, origins, zero cell lengths and samplings, a squeezed
  y axis (the axes shift as RosettaSciIO's do), an FEI header, a non-FEI extended header; mode 3, a big-endian file read as little-endian and a
  truncated file raise in both. Not read: modes 4 and 12 (read by RosettaSciIO; the data model has no complex or float16 type),
  `navigation_shape`. Direct Electron's movies: `DEMovieReader`, under 4D-STEM scans. `MRCAppImage` is the consumer's option.
- **TIFF, Velox pixel size** `TIFFReadOptions.veloxCalibration` (default off): RosettaSciIO reads no calibration from tag 34683, so the default
  axes equal its (uncalibrated) axes on all 11 pinned files; with the option the Velox XML pixel size is read as the consumer reads it
  (unit attributes as stored, cross-checked against tags 65450-65452, FEI SEM tags first, a refused XML falls through). Pinned to macTEM cb6e164.
- **EMD, Velox object rule** `VeloxImageSelection` (consumer option; RosettaSciIO returns every image): `choose` and `axes(of:)` pinned to macTEM
  cb6e164 on 7 synthetic images and 5 subsets. Its axes differ from `VeloxImageSignals`: the y unit is `PixelUnitY` (RosettaSciIO uses `PixelUnitX`)
  and the origin is in pixels.

## HDF5 root attributes (round 4)

`HDF5RootAttributes` has no RosettaSciIO counterpart (RosettaSciIO's HSPY writer is a different layout). It is pinned by h5py 3.16.0
(`tools/hdf5-write/generate.py`): files h5py writes (fixed-length UTF-8 and ASCII scalars, an empty text, 30 000 bytes) read back equal; files h5py
writes that the reader must refuse (variable-length, array, integer, embedded NUL, non-UTF-8, dense storage, not HDF5) are refused by name; and h5py
reads the golden file this writer produced as fixed-length, exactly as long as the text, character set UTF-8, null padding, scalar, no groups.

The golden file `kit-written.h5` is compared with a fresh write by size, the HDF5 signature, the superblock version byte and the attributes read back
(HDF5 stamps times into checksummed headers, so the bytes are not equal); the byte-level layout is pinned through h5py's reading of it
(`kit-written.h5py.json`). To regenerate the golden on purpose (a changed layout), run
`FORMATO_WRITE_GOLDEN=1 swift test --filter HDF5RootAttributesTests` and then `tools/hdf5-write/generate.py` for the h5py pins; the run that regenerates it compares the golden with itself, so
run the suite again without the variable. The regenerated files are committed on their own with the reason.

## EBSD (`FormatoEBSD`, FormatoKit#147)

Moved from Electron Microscopy Studio (sources at 7b09bf5, tests and fixtures at 67d6df4) with every fixture and truth byte-identical
and the m1 reader bundles at equal sha256. RosettaSciIO reads no EBSD file; the references are kikuchipy 0.13.1 (patterns) and orix
0.15.0 (maps), both GPL-3.0-or-later (`NOTICE`). Readers are held exact (D17), stricter than kikuchipy's and orix's own tests
(`assert_allclose` defaults, `np.testing.assert_array_equal` on patterns). The readers return plain FormatoCore data: no rotation, no
symmetry, no colour unless the file states one (orix's HDF5 file); a consumer builds its crystal map from the columns (DiffractoKit's
`CrystalMap(euler:quaternions:phaseIDs:x:y:properties:phaseHeaders:scanUnit:isInData:)`), and the tests recompute orix's derived values
(points in data, shape, steps, the phase list with not indexed -1) from the same columns.

| Format | Reader | Reference | Tolerance | Known limits |
|---|---|---|---|---|
| h5ebsd: kikuchipy, Bruker Esprit, EDAX OIM, Oxford H5OINA (also LZF-compressed) | `EBSDH5Reader.read`, `content`, patterns by `EBSDPatternReader` | kikuchipy `h5ebsd`, `bruker_h5ebsd`, `edax_h5ebsd`, `oxford_h5ebsd` `scan2dict` | exact: header, projection centres (Bruker convention), static background, every pattern (sha256) | hexagonal grids and non-rectangular Bruker regions refused, as kikuchipy; EMsoft's EBSD pattern file refused (not read) |
| Oxford `.ebsp` (versions 0 to 6, uint8 and uint16, missing patterns) | `OxfordBinaryReader` | kikuchipy `oxford_binary` | exact (patterns bit for bit, beam and map positions) | a compressed file is refused, as kikuchipy |
| EDAX `.up1` / `.up2` | `EDAXBinaryReader` | kikuchipy `edax_binary` | exact | version 2 refused, as kikuchipy; a hexagonal grid is one row of patterns |
| NORDIF `Pattern.dat` with its `Setting.txt` | `NORDIFOpening`, `NORDIFSettings`, the calibration patterns and backgrounds | kikuchipy `nordif` | exact | a `Pattern.dat` without its settings is refused by name |
| `.ang` (EDAX TSL, EMsoft, ASTAR, orix) | `ANGReader` | orix `ang.file_reader` | exact (each column's float64 bytes) | the header's grid is stated (`isHexagonal`); points read in file order |
| `.ctf` (Oxford or Bruker, EMsoft, ASTAR, MTEX, headerless orientation table) | `CTFReader` | orix `ctf.file_reader` | 1e-12 on the angles converted from degrees (`sem/oxford/*.ctf.json`), the rest exact | — |
| map-only H5OINA | `EBSDH5Reader.readOxfordMap` | the H5OINA specification (no Python reader reads it); placement as EbsdLib and MTEX | exact on a planted map | — |
| H5OINA EDS group (`EDS`, `EDS1`, ...; FormatoKit#188) | `H5OINAEDSReader.read`, `slices` | the H5OINA specification (H5OINAFile.md at 09c53a8, format 8.0, "EDS Technique" and "Common Header"; RosettaSciIO has no h5oina plugin and kikuchipy reads the EBSD group only) | exact on planted files (`h5oina-eds-*.h5oina`, `tools/ebsd-readers/make_h5oina_eds_fixtures.py`): the LZF-compressed INT32 spectra (every count and their sha256), the sum spectrum (Int64), every map of the six kinds with its attributes, live and real time, the header | a montaged (LAM) map is refused (its tiles are not placed); spectra without `Channel Width` and `Start Channel` are refused; a map's attributes are read in the specification's (1, 1) and (1, 3) dimensions and as h5py writes them, (1,) and (3,) (`HDF5Reader.flatAttribute`), and one that is there but unreadable is left out with a sentence in `notes`; spectra over 4 GiB (`HDF5Reader.defaultMaximumBytes`) are not held whole: the spectrum image is nil with a note, the sum spectrum is summed in blocks of pixels, and the maps and header read; the electron images, layered images and the X and Y positions of the group are not read; checked on planted files only, not yet on an AZtec export |
| orix HDF5, Bruker, EDAX and EMsoft map files without patterns | `EBSDH5Reader.readMap`, `readOrixMap`, `readVendorMap` | orix `hdf5`, `bruker_h5ebsd`, `emsoft_h5ebsd`; EDAX `.h5` as orix reads the `.ang` of the same scan | exact; a lattice to 1e-12 relative of diffpy's recomputed cell | a Bruker scan whose points span one grid cell lays out no map and is refused |
| `.ang` written | `ANGWriter` (an `EBSDMapGrid`) | orix `ang.file_writer` | the consumer's bundles `m8/write-ang-*` (bytes equal orix's, from a `CrystalMap`); here, read back by `ANGReader` within the five written decimals (Euler 2e-5 rad) | phases written in reversed order, as orix |
| `.ctf` written | `CTFWriter` | the consumer's `ctf_writer.py` (orix writes none), read by orix `ctf.file_reader` | the consumer's bundles `m8/write-ctf-*`; here, read back by `CTFReader` within the four written decimals of a degree (3e-6 rad) | — |

Tests: `Tests/FormatoEBSDTests` (fast target), the m1 bundles under `Fixtures/bundles` (`EBSDReaderBundleParityTests`); fixture
generators under `tools/ebsd-readers`. The real-data `.ctf` check runs with `MACEM_REAL_DATA=1`.

## SEM-EDS (`FormatoEDS`, FormatoKit#148)

Moved from Electron Microscopy Studio (`Sources/TEMSEM/EDS` and its tests at f1eaafc), unchanged in what they read: the readers return
FormatoCore's signals (a spectrum image's array is an `EDSSparseSpectrumImage`, its counts sparse by pixel, its dense slabs read on
demand), the metadata RosettaSciIO maps as `FormatoMetadata` entries (`EDSMetadata` reads them back), and refusals as `EDSReadError`.
The reference is RosettaSciIO 0.15.0 (the app's `tools/parity/sem` bundles, `m7/read-*`, moved with equal sha256 under
`Tests/FormatoEDSTests/Fixtures/bundles`), not the 0.14.0 of the table above: its Bruker, EDAX and JEOL plugins are the ones the bundles
were written with. `FormatoLoader` sniffs and loads the files (`.brukerEDS`, `.edaxEDS`, `.jeolEDS`); `Peek` names them unsupported
(a preview would need the whole file read).

| Function | Reference | Test | Tolerance | Notes |
| --- | --- | --- | --- | --- |
| `BrukerEDSReader.read` (`.bcf`: SFS container, header XML, images, hypermap; `.spx`) | `rsciio.bruker.file_reader` with `unbcf_fast` | `EDSReaderBundleParityTests` on every `m7/read-bcf-*` and `m7/read-spx-*` bundle | counts, axes, metadata, image pixels exact | the map's x axis takes the y resolution as upstream does (`DX` unused); counts held as UInt32, the dense slabs in the dtype upstream reports (`estimate_map_depth`: twice the mean of the busiest channel), so a pixel's count past that dtype, which upstream's `unbcf_fast` wraps silently, makes a dense slab that holds it refused (`countAboveType`) while the sparse counts and sums stay exact; a pixel head that states more than the 131 070 bytes a packed pixel can fill is refused before they are read (`.size`, FormatoKit#203), where upstream reads on; a file that is not SFS refused with a sentence where upstream raises |
| `EDAXEDSReader.read` (`.spd` with `.spc` and `.ipr`, `.lsd` with `.csv`, `.spc`) | `rsciio.edax.file_reader` | `m7/read-spd-*`, `m7/read-lsd-line-scan-crop`, `m7/read-spc-single` | exact | elements sorted as upstream; a map takes its µm per pixel from the `.ipr` named after its electron image (the header's `fName`); a missing `.spc`, `.ipr` or `.csv` gives upstream's fallback (scale 1, offset 1, no units), and one that is there but cannot be read (a sandboxed consumer given the picked file only) the same, with a note in `EDSFile.notes`; an unreadable `.spc` refuses the read |
| `JEOLEDSReader.read` (`.pts`, `.eds`, `.img`, `.map`, `.asw`) | `rsciio.jeol.file_reader` with `SI_dtype=uint32, read_em_image=True` | `m7/read-pts-*`, `m7/read-jeol-*`, `m7/read-asw-*` | exact | an incomplete last frame dropped as upstream; frames summed; the sweeps' sorted counts are merged by similar length, so a count is not copied at every sweep (FormatoKit#203; the same exact sums); progress after each sweep and Swift task cancellation between sweeps; an `.asw` whose view files are missing refused naming the file, where upstream raises `FileNotFoundError` |
| `EDSSparseSpectrumImage.sum`, `windowSums`, `read(start:count:)` | numpy sums over the dense cube; the dense cube | `testTheSparseStoreSumsExactly`, `testTheDenseSlabsAreTheSparseCounts`, the summed spectrum of every map bundle | exact (UInt64; slabs bit for bit) | a slab holding a count above its dtype is refused (`countAboveType`) |

## SEM text files (`SEMSidecar`, FormatoKit#190)

A Hitachi or JEOL SEM writes a `.txt` beside each picture with its scale and settings. No published Python reader reads them, so the
rules were checked on the files themselves: the scale each gives against the length of the scale bar drawn in its picture.

| File | Rule | Checked on public files |
| --- | --- | --- |
| Hitachi `[SemImageFile]` | `PixelSize` is in nm | S-3400 at x 200: 248.05 nm, its 200 µm bar 803 pixels long (806 expected); S-4800 at x 50 000: 1.98 nm |
| JEOL, `$$SM_MICRON_BAR` and `$$SM_MICRON_MARKER` | length of the drawn bar over its pixels, good to half a pixel in the bar | 7200F, 7800F, JAMP-9500F |
| JEOL, `$CM_PIXEL_SIZE` (older) | in mm, used only with a magnification | JSM-6490 at x 7000: 14.3 nm, its 2 µm bar 139 to 140 pixels long (140 expected) |

On all of them pixel size x magnification x width is 120 to 128 mm, the photograph a magnification refers to. A scale for which it is
outside 1 cm to 1 m is in another unit and is not given; nor is one for a picture of another width than the file states. Older JEOL files
state no width: for a file without one the picture must be as wide as a JEOL scan (640, 1280, 2560 or 5120) and the product 115 to 135 mm; a
file that fits none of these widths, or states no magnification, gives no pixel size, in its metadata either. `sources.tsv` in
`tools/real-files` lists the files.

## Real files

`tools/real-files/pins.py` and the `RealFilesTests` compare the kit with RosettaSciIO 0.16.0 and Pillow on every file of a folder. On 328
public files (28 Dec 2026; `sources.tsv` lists 31 of them, the ones that show something the others do not): every image, stack, spectrum image, line scan and spectrum of 13 DM files, both Ripple pairs (of the
2.1 GB one the header and 12 MB from its start, middle and end are the real ones) and 3 BMPs equal;
of 310 TIFFs 200 read and 110 refused by name (Zeiss SEM and Olympus SIS, whose axes are opt-in or not ported, 1-bit, YCbCr and
ZSTD pages). Of the 200, two raise in RosettaSciIO, and one kind differs: a preview stored in a SubIFD, a second signal in RosettaSciIO, is left
out (6 files). The two pixel sizes of an FEI or TVIPS file follow 0.16.0 (its issue 556: `PixelWidth` on the width), not the pin
049e7d70, which has them the other way round (FormatoKit#216).

## Ripple (`FormatoRipple`, FormatoKit#189)

`RippleReader.read(url:)` is RosettaSciIO 0.16.0's `ripple.file_reader` (`parse_ripple` with `correct_INCA_format`, `read_raw`): the
`.rpl` decoded as Latin-1 (its default `encoding`), each `key<TAB>value` line typed by `rpl_keys`, the three consistency checks
(`depth` 1 only with `record-by dont-care`, a float of 4 or 8 bytes, one byte only with `byte-order dont-care`), the shape by `record-by`
with every extent of 1 squeezed away, the stored type and byte order (a big-endian file is swapped on read; `dont-care` is little-endian,
the Mac's), the axes (names, `*-scale`, `*-origin`, `*-units`, `*-name`; `ev-per-chan` where no `depth-scale`; `<undefined>` units as
none), the metadata under `Acquisition_instrument.TEM` in RosettaSciIO's order, and the header as `original_metadata` (with `date`,
`time`, `signal` and `title` added empty, as RosettaSciIO adds them). The data stays in the `.raw` and is read by positioned reads.

| Function | Reference | Test | Tolerance | Notes |
| --- | --- | --- | --- | --- |
| `RippleReader.read`, `parseHeader` | `rsciio.ripple.file_reader` 0.16.0 | `RippleReaderTests` on six planted pairs (`tools/ripple/make_fixtures.py`, `ripple-truth.json`): an EDS spectrum image RosettaSciIO wrote, a big-endian float32 EELS one behind an offset, an int32 image stack with CR LF lines, comments and Bruker's `data-Length`, an int64 line scan, a uint8 image, an INCA header | exact (type, shape, sha256 of the data, axes to the bit, metadata and header in order) | Deviations, refused by name where RosettaSciIO reads a broken signal or raises from NumPy: an extent below 1, a negative offset, `record-by dont-care` with a depth above 1, a file of one value, a `.raw` shorter than the header says (checked before any read), a header over 16 MiB. Numbers parse with Swift's `Int` and `Double` (no `_` separators; hexadecimal floats refused). RosettaSciIO's `None` units are FormatoCore's empty units. Not written (RosettaSciIO's `file_writer` is not ported). Not yet checked on a real AZtec or INCA export (FormatoKit#189 stays open for it) |

## 4D-STEM scans (`FormatoArina`, `FormatoBlockfile`, `FormatoTVIPS`, `FormatoNPY`, `.zspy` in `FormatoHSPY`, Direct Electron in `FormatoMRC`; FormatoKit#95, #96, #97, #194, #193, #191)

Every reader returns one lazy signal at its stored type, scan rows first, and reads only the patterns asked for. Tolerance: exact.
The public files are not in the repository; they were read on 2026-12-28 by both sides, and shape, type and a checksum of the data compared.
A slab over 1 TiB is refused: only a damaged header asks for one.

| Function | Reference | Checked on | Deviations and limits |
| --- | --- | --- | --- |
| `ArinaReader` | RosettaSciIO 0.16.0 `arina.file_reader`; h5py 3.16.0 with hdf5plugin 7.1.0 for the decoders | public scans: Zenodo 24289982 `CuTd_m0` (256 x 256 x 192 x 192, uint32, bitshuffle+LZ4; whole scan), 8320619 (SmB6, 1000 x 1000 x 96 x 96, uint16, ten data files; the first 60 scan rows and three slabs, h5py), 24444990 `scan_707` (256 x 256 x 192 x 192, uint32, bitshuffle+LZ4; the first 24 scan rows and three slabs, h5py). All three use filter 32008; files with filter 32004 (LZ4 alone) were planted only. Planted: `ArinaTests` | The scan shape the detector stored is used where RosettaSciIO assumes a square, else the detector's triggers, taken as one per scan line with `nimages` patterns (`ntrigger` and `nimages` both above 1, room for every pattern, and files longer than one series; `scan_707` has it): as many lines as the files state patterns for, because more triggers can have been planned than were used; else a square is assumed. `scanSource` tells the three apart, because the files do not say what the triggers were for. A stopped scan keeps the shape the detector stored, or takes a larger `scanShape` where it stored no other: the rest are zeros and `storedPatterns` says how many patterns were recorded, also where the files state the whole scan's length. It looks for the first missing pattern of each data file and so takes them to be written in order, one per chunk, as in the public scans: after a gap, or with several patterns to a chunk, the number is not exact, the patterns still are; RosettaSciIO opens nine patterns of 4 x 6 as 3 x 3. More patterns than the stored shape has positions are refused with both numbers. A master names every data file that was planned: a scan without its last ones opens when the caller asks for it (`opensWithoutLastFiles`, FormatoKit#215; `missingFiles` names them), never by itself. uint32 counts become uint16, as RosettaSciIO casts them, only when the stored saturation value fits; else they stay uint32. A masked pixel (all bits set) stays at the largest value, as in RosettaSciIO: the detector's mask is not applied; `maskedPixels` names its pixels. Patterns that were never written read as zeros, as in RosettaSciIO. Axes are named y, x, qy, qx. Beam energy and date are read. No binning, flat field or `navigation_shape` guess from metadata; a link to a data file outside the master's folder, or through a second link, is refused. A damaged pattern is an error, but damage to the file's index can hide patterns, which then read as zeros, as in h5py. Patterns stored one per chunk, compressed or not, are checked for their size; any other chunk layout reads through libhdf5, with its limits (the `LZ4Filters` row) |
| `BlockfileReader` | RosettaSciIO 0.16.0 `blockfile.file_reader`; LiberTEM 0.16.0 `blo.py` for 16 bits | public scan: Zenodo 15183021 `NiTi.blo` (431 MB; whole scan, axes and metadata). Planted: `BlockfileTests` | The newer files (signature 0x0103) with 16-bit patterns were checked on a planted file only. Always four dimensions; another signature is refused where RosettaSciIO warns; the date is UTC. The pattern axes are in cm on the camera, as the file states them, not reciprocal |
| `TVIPSReader` | RosettaSciIO 0.16.0 `tvips.file_reader`; LiberTEM 0.16.0 `tvips.py` for version 1 and the scan in the frame headers | **synthetic files only** (`TVIPSTests`) | Not claimed until a real recording has been read (FormatoKit#97). Any part opens the series; a cut-off last frame is left out; no "auto" scan from the rotator index; beam current and defocus are not reported, because the two references name those header fields differently |
| `NPYReader` | NumPy 2.5.5 `numpy.load`, which RosettaSciIO 0.16.0's `numpy.file_reader` returns | public scans: Zenodo 6477629 (WSe2), 18346854 (apoferritin) and 18018666 (carbon), all float32 and four-dimensional, whole; 21951247 (nacre, uint32, the first 15 scan rows), 10892106 (WS2-WSe2, float32 in Fortran order, the first 10 scan rows), 10895800 (a stack of 262144 patterns, the first 3000). Planted: `NPYTests` | Two dimensions or more. The last two are taken as the image or pattern, because the file does not say; a stack of three dimensions takes `scanShape`. A scan or stack in Fortran order is given as its transpose, `numpy.load(path).T`, and `isTransposed` says so: the public one stores its patterns' dimensions first, and this order puts the scan first and keeps each pattern in one piece. RosettaSciIO's lazy reading of such a file returns the values in the wrong places; LiberTEM refuses it. float16 is given as float32 and bool as uint8, both exact; dimensions of length 1 stay, where RosettaSciIO drops them. Refused by name: complex numbers, records, Python objects, times, text, long doubles, one-dimensional and empty arrays, a header over NumPy's own limit of 10,000 bytes. Not read: `.npz` |
| `DEMovieReader` | RosettaSciIO 0.16.0 `mrc.file_reader` with `metadata_file` and `scan_file` | **no real camera's movie**: three scans that Direct Electron's own software wrote with its simulated camera, from RosettaSciIO's public test data (a raster of 4 x 8, a custom scan, a random scan of 29 x 12; whole, two of them in `Fixtures/de-movie`). Planted: `DEMovieTests` (a region of a raster, repeated positions, a stopped raster and a stopped custom scan, positions without a pattern) | The scan's shape comes from `_info.txt`, or for a scan that was no raster from `_scan_coordinates.csv`; positions without a pattern read as zeros and repeated ones become a third scan dimension, as in RosettaSciIO. The pixel sizes are the file's own: RosettaSciIO 0.16.0 sets every stated size to 1 (`axes_scales[axes_scales != -1] = 1`), and a size nobody set (-1) has no unit here. The accelerating voltage is read as well, as the settings state it: it is 300 kV in all three scans, so it can be a preset nobody chose. A region that is unlinked from the whole scan (`Scan - Link ROI Type to Type`) has its own type, which RosettaSciIO does not ask for. These rules about steps and unlinked regions are taken from the settings' names: no such movie was available. A stopped scan keeps its shape, with zeros and `storedPatterns`, where RosettaSciIO raises an error; the patterns are counted in the file, not taken from the MRC header. A scan of one row or column keeps that dimension, which RosettaSciIO drops, and a scan recorded with the microscope in TEM mode is a scan, where RosettaSciIO gives a stack. Refused by name: more patterns than positions, several camera frames for one position that were not added up, a raster that did not record every position (`Scan - Subsampling`, `Scan - ROI Subsampling`, `Scan - ROI Upsampling` or fewer `Scan - Points`), settings that do not state the scan's type, which RosettaSciIO takes for a raster, a raster over 8192 x 8192, a list of positions over 4096 x 4096, a movie without its settings file. Not read: virtual and external images, `.de5` |
| `HSPYReader` on a `.zspy` | RosettaSciIO 0.16.0 `zspy.file_reader` with zarr 2.18.7 | public scans, Zenodo 21790591, all zip archives with Zstandard in Blosc: `pos1-1` (10 x 10 x 512 x 512, int32), `mgo_nano` (105 x 105 x 144 x 144, float32), `data_processed` (75 x 75 x 128 x 128, float32), `sample_with_g` (26 x 25 x 256 x 256, uint16), `SPED-Ag` (64 x 208 x 112 x 112, uint32) and `cuzipProcessed` (75 x 75 x 512 x 512, int16): the first 8 scan rows and a slab across chunks (of `cuzipProcessed` the rows alone), axes, metadata. Planted by RosettaSciIO's writer: `ZSPYTests` (a zip archive, a folder, one with 64-bit records, every number type in both byte orders, every packing below) | The layout, what is left out of the metadata and what is refused are those of `.hspy`, but a text over 4 MiB is kept; a nested signal (`_sig_navigator`) is left out too. A list of texts that Zarr cut into several chunks (many thousand items) is left out. So are compressed lists beyond 16 MB of text in one file. Read: Zarr format 2, chunks in C order, stored as they are or packed by Blosc 1 with Zstandard or LZ4, bytes or bits shuffled or neither; a chunk without a file holds the fill value; float16 is given as float32. Refused, as limits against harmful files: attributes nested deeper than 32, a metadata path of more than 1024 bytes, files of an archive that share bytes. Refused by name: other compressors, BloscLZ, Snappy and zlib inside Blosc, filters, Fortran order, Zarr format 3, an archive that zip compressed again, a fill value that is neither a number nor NaN or an infinity, float16 data with one other than 0, whole numbers with one that they cannot hold (zarr cuts 1.5 to 1), one above 9223372036854775807 or a real one of 2^63 in size |
| `ZstandardDecoder` (inside FormatoHSPY) | the reference library 1.6.0 through zstandard 0.26.0 | `ZSPYTests`: 48 frames that use every kind of block, table and literals; 910 more once, of 1 byte to 1 MB at levels -5 to 19 | RFC 8878, decode only. A frame with a dictionary is refused; a checksum is skipped, not compared |
| `LZ4Filters` (HDF5 filters 32008 and 32004) | hdf5plugin 7.1.0 through h5py 3.16.0 | `LZ4FilterTests` on `Fixtures/lz4`: 1 to 8 byte elements, short last blocks, chosen block sizes, noise, a constant chunk, damaged chunks; filter 32008 also on the ARINA scans above, 32004 on planted files only | decode only; Zstandard inside bitshuffle is refused. A chunk that decodes to another size than the dataset's chunks, or is stored without the filter in another size, is an error in every reader (`short.h5`), and so is LZ4 beside another filter. libhdf5 2.1 does not check this itself: with any other filter a damaged chunk can still return memory behind it (FormatoKit#214). `HDF5SlabReader` has HDF5 keep up to four decoded chunks of a compressed dataset, at most 128 MiB, unless `keepsChunks` is false, so that small reads near each other decode a chunk once (FormatoKit#219): single patterns from two chunks of 100 patterns of 192 x 192 in turn took 1.8 s for 200, now 0.01 s, as in order; larger chunks than 128 MiB are decoded for every read |

## Damaged files

What a file gives that was cut off, emptied, never written, or replaced by another under its name. `FormatoDamagedFilesTests` does all of it to
one file of nearly every format, and `formato-check damage` (`tools/README.md`) to any file. Every error the kit throws has a sentence in
`localizedDescription`. No such file ends the process or keeps it waiting. Where the kit departs from the Python reader or says more:

| Format | A damaged file | The Python reader |
|---|---|---|
| MSA | cut in its data or without data: refused (deviation 7 above) | RosettaSciIO reads what is there |
| MRC, EDAX `.spc` | a header that states no pixels or no channels: refused | RosettaSciIO returns an empty array |
| Channel Text File (`.ctf`) | a header without a point below it: refused (`noPoints`) | orix ends in an `IndexError` |
| JEOL `.pts` | cut in its events, or a map that was stopped early: its complete sweeps, and a sentence in `EDSFile.notes` | RosettaSciIO the same, with a warning in its log when an incomplete sweep is left out |
| NORDIF `.dat` | cut: the patterns that are there, and a note. It has no header, so any bytes are pixels | kikuchipy the same, with a warning |
| Merlin `.mib` | cut between two frames: the frames that are there; refused with `.appScanXY`, which asks the `.hdr` | RosettaSciIO the same as the first |
| TVIPS `.tvips` | cut, or a last file that is missing: the whole frames that are there; a file in the middle that ends inside a frame: refused | RosettaSciIO 0.16.0 stops with a `ValueError` at a cut file, and reads what is there without the last one |
| NanoMEGAS `.blo`, DECTRIS ARINA, Direct Electron's movies | cut, or a scan that was stopped: the scan's shape, zeros for the patterns that are missing, and how many there are in `storedPatterns` | RosettaSciIO pads the `.blo` the same with a warning, reads the ARINA patterns that are there as a square scan if their number allows one and refuses them if not, and refuses the movie |
| EDAX `.up1`, hexagonal `.up2` | cut: the patterns that are there, because the header does not say how many there were | kikuchipy the same |
| `.ang`, `.ctf` | cut at the end of a row, or a map that was stopped early: the points that are there, and a sentence in `notes`; cut inside a row: refused | orix reads the points that are there without a word, and refuses the same |
| `.ang`, `.ctf`, MSA | cut in the digits of the last number, so that every number is there: read with the shorter one | orix and RosettaSciIO the same |

Bytes overwritten in the middle of a file were tried on every fixture of up to 400 KB, 100 places in each, four and eight bytes wide: refused in
words or read, in every way the kit can open it. `FormatoDamagedFilesTests` repeats it on one fixture of nearly every format.

HDF5 files go through libhdf5, and HDF5 2.1.1 as released has faults that a damaged file meets (EMSuite/FormatoKit#214); RosettaSciIO, HyperSpy and
py4DSTEM have them too, through h5py. The kit's libhdf5 is patched (`tools/xcframework/patches`), and the readers throw where the released library

- ends the process: a link whose name is empty or whose target is damaged (its name is freed twice), a header message that ends outside its
  block, a tree node, a table of links or attributes, or a list of shared messages with more entries than it has room for, an attribute that needs
  a heap the file does not have, a heap whose stated table can't exist, an object larger than any the file can hold, when it is deleted, a chunk
  shorter than its own checksum, a reference or a selection of a virtual dataset that states more than is stored of it, and a table of shared
  messages without a list;
- ends the process, or writes over memory of its own, where the index of a dataset, a group or a heap does not fit what it belongs to: a tree of
  another kind (also when two objects name the same one), records or IDs of another size, a chunk with other dimensions than its dataset, a count
  beyond what the index can hold, a list of free space with sections, bins or places that are not there. That goes for reading, changing,
  copying and deleting;
- ends the process when an object can't be closed, in a whole file too: its last write failed because the disk is full, or a filter refused the
  chunk (`tools/hdf5-fuzz/closes.c`: 8 of 14 cases with HDF5 as released, none now; the close still reports the failure);
- never returns, or fills the memory: a text heap with a damaged length, trees that point in a circle, and a copy of a group whose heap states a
  size beyond the file;
- ends the process on a whole file: integers of 128 bits read as floating point numbers (they now come with the right value), a copy of a
  compressed dataset that is open and partly in memory (the last cases of `closes.c`), and a dataset whose chunks are more than 64 bits can count;
- returns other memory as data: a chunk that decodes to fewer bytes than the dataset shows of it, with any filter (one at the edge that lacks only
  what lies outside is read, as h5py reads it, but not copied where the elements are text of any length or references), an attribute whose type
  needs more bytes than it holds, and data packed by the n-bit or the scale-offset filter whose stated sizes don't fit the chunk;
- reads a virtual dataset whose source has rows of another length than stated with its values in the wrong places: it is refused. One whose
  source only has fewer rows reads what is there, and refuses the rows that are missing.

Whole files give the same with both libraries: the kit's HDF5 fixtures in names, types, attributes and values, and scans of 1 GB (`.h5`, gzip
`.hspy`) in every pixel. HDF5's own tests, built from the patched sources, pass (2,705). `tools/hdf5-fuzz` damages files at random, and sets
every byte of 17 small files, one for each kind of index, and of HDF5's own 242 test files under 8 KB to eight other values, which are then read,
changed, copied and emptied. The library as it ships came through those 8.8 million cases without a crash or a hang. Under AddressSanitizer
8.6 million of them ran with a state shortly before the last mends, and the ones that failed there once more with the final one.
What that does not show: faults nobody has met yet, and damage that leaves a valid file with other numbers in it. HDF5 has checksums only in its newer
file layouts and, for the data, only with the Fletcher-32 filter.

## Peek (0.10.0)

`Peek` has no RosettaSciIO counterpart. Its dimensions, axes, data types and acquisition fields are the readers' own (compared with them, exact); a TIFF with the tags of a vendor branch is shown with that branch's axes where the kit reads them (`readWithVendorAxes`), not refused as by the readers' default; its pixels are the file's, point sampled at `stride = ceil(longer side / maxPixels)` (pixel (i, j) = source (i * stride, j * stride)), so there is no tolerance: a planted gradient (1000 * row + column) pins the closed form at stride 1 and 4, and every format is compared with the same file read whole by its own reader and cut at the same stride (`Tests/FormatoPeekTests`). A stack or cube is entered at the centre of its leading axes; a spectrum is binned to the largest value per bin. Budget: the 1.66 GB Velox spectrum image peeks in 0.36 s with 22 MB resident.

## Known limits and decisions

Open work is in the [issues](https://github.com/EMSuite/FormatoKit/issues), including the ones closed as *not planned* and
parked for later (read speed #4, GMS EDS geometry #5, more formats #11). Speed against RosettaSciIO is in `docs/benchmarks.md`.

- **Read speed.** DM4 2048² f32, TIFF 4096² u16 and DM4 4D 32² x 128² read about 2x slower than RosettaSciIO. The shared lazy
  file array zero-fills a `Data` and then `pread`s into it (one extra pass); uninitialised storage was slower and was
  reverted. Velox 2048² x5, MRC 1024² x10 and the small DM rows are within the run-to-run spread. Large rows are nightly
  (`bench.py run --large`).
- **GMS EDS geometry** (stage tilt, multi-segment list) is not read, so GMS absorption is refused; it needs a GMS EDS `.dm4`
  with a spectrum image. Velox live and real times of `/Data/SpectrumImage` are read since 0.11.0; an SI group with several
  streams or a disabled segment is covered only by planted files.
- **FEI2 extended MRC header** is not read. `_parse_image_display` is not run on the single-spectrum path of a SpectrumStream
  file.
