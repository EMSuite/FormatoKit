# tools

Scripts that generate and pin the test fixtures, check the public API from outside the package, build libhdf5 and time
the kit against the Python packages. Run every command from the repository root. The tests never run Python: they read
the committed fixtures (`Tests/*/Fixtures`), so `swift test` needs none of this.

## Python environment

One environment, `tools/requirements.txt`: RosettaSciIO `049e7d70`, py4DSTEM `f050d207`, tifffile 2026.9.20, NumPy 2.5.4,
h5py 3.16.0, Pint 0.26.1 and every dependency, at exact versions (the file says how to build it). The generators run
with its interpreter, isolated (`References/venv/bin/python -I -B tools/...`), and stop if the reference they import is
not the pinned one.

One path convention: everything a generator reads outside the repository is under `References/` at the repository root
(not tracked; in a worktree, a link to the main checkout's):

| Path | What |
|---|---|
| `References/venv` | the environment of `tools/requirements.txt` |
| `References/hspy-venv` | the HyperSpy environment of `tools/hspy-writer/requirements.txt` (HyperSpy 2.5.0, RosettaSciIO 0.14.0, exspy 0.3.2, pyxem 0.21.0) |
| `References/rosettasciio-049e7d70` | the pinned RosettaSciIO clone (its public test data and `registry.txt`) |
| `References/py4DSTEM-f050d207` | the pinned py4DSTEM clone |

Some scripts also read a pinned clone of a consumer app (located by `MACEM_SUITE`, the folder holding the app
checkouts) or of pyEELSMODEL by commit; they say which.

The committed fixtures were written before the one environment, in two (RosettaSciIO's, Python 3.14; py4DSTEM's,
Python 3.12, with pillow 13.0.0, tifffile 2026.10.15, and h5py 3.11.0, NumPy 2.5.0 and emdfile 0.0.15, the versions its
fixtures record). The scripts only
changed where they look; a fixture is regenerated in `References/venv` when its generator next runs, and one that
changes is its own commit. The py4DSTEM-side fixtures (`4d/`, `bragg/` and the two `check-result.json`) were
regenerated in `References/venv` on 2026-10-31 and now record h5py 3.16.0, NumPy 2.5.4 and emdfile 0.0.16.

Two sources of run-to-run change are pinned: the emdfile writers (`hdf5-4d`, `bragg-writer`) replace the random root `UUID` with one
derived from the fixture path, and `velox-spectrum/pins.py` names the time zones on a fixed summer day.

## Fixture generators

Each writes or pins files under `Tests/*/Fixtures/`; `Tests/Fixtures/README.md` lists every fixture and the script that
names it. A regenerated fixture that changes is its own commit, with the reason and a CHANGELOG line.

| Folder | Scripts | What it writes or pins |
|---|---|---|
| `acq-metadata` | `generate.py`, `no_unit.py`, `rsciio_oracle.py`, `harness.swift` | acquisition metadata of DM4, MRC, TIFF and Velox files: RosettaSciIO's mapping and the first consumer's readers |
| `bmp` | `generate.py` | Windows bitmaps of every layout read, and Pillow's pixels of each |
| `bragg-writer` | `generate.py`, `check.py`, `structure.py` | py4DSTEM BraggVectors (EMD 1.0) files and the check of the Swift-written ones |
| `dm-scan` | `pins.py` | RosettaSciIO's scan axes of the committed DM fixtures |
| `dm-stacks-lines` | `generate.py` | image stacks, EELS line scans and lone spectra in one planted DM4 file, and RosettaSciIO 0.16.0's reading of each |
| `dm-velox-pins` | `pins.py`, `owner-check.sh` | RosettaSciIO's reading of every public DM and Velox test file (`dm-velox-pins.json`) and its unit conversions (`units-pins.json`); see its README |
| `dm4-gather` | `generate.py`, `make_dm3.py` | synthetic 4D DM4 and DM3 files and their byte and axis pins |
| `eels-reader` | `make_planted.py`, `truth.py` | the planted and refused EELS DM4 files and RosettaSciIO's truth for them (from SpectroKit 0.3.0) |
| `emd-bundle` | `check.py`, `oracle/` | the check of the Swift-written EMD bundles against the first consumer's writers, h5py and py4DSTEM |
| `empad` | `generate.py` | EMPAD fixtures |
| `fixture-index` | `index.py` | `Tests/Fixtures/README.md`, the index of every fixture (standard library; `--check` in CI) |
| `hdf5-4d` | `generate.py` | py4DSTEM EMD 1.0 4D datacubes |
| `hdf5-append` | `generate.py` | fixtures and h5py pins for `HDF5Reader` and `HDF5AppendWriter` |
| `hdf5-bool` | `generate.py` | h5py's boolean attribute (`h5py-bool.h5`, its facts) and h5py's reading of the kit-written one (`setBoolAttribute`) |
| `hspy-writer` | `generate.py`, `check.py`, `check_h3.py`, `requirements.txt` | pin H2: the layout HyperSpy 2.5.0 writes for 18 planted signals (`hyperspy-layout.json`), and HyperSpy's and RosettaSciIO's reading of the kit-written files (`check.py <folder>`, after `FORMATO_HSPY_OUT=<folder> swift test -c release --filter HSPYWriterTests`; a Mac and nightly step). Pin H3: RosettaSciIO 0.14.0's reading of each committed MSA, DM4 and Velox fixture (and the public DM and Velox files where `References/` is present) equals its reading of the .hspy the kit writes from it, data `array_equal` and axes to the bit (`check_h3.py <folder>`, after `FORMATO_HSPY_OUT=<folder> swift test -c release --filter HSPYTwoRoadsTests`; a Mac and nightly step). Its own environment, `References/hspy-venv` from `tools/hspy-writer/requirements.txt` (HyperSpy, exspy and pyxem are not in the main one) |
| `hspy-reader` | `generate.py` | pin H4: the .hspy files HyperSpy 2.5.0 saves (pin H2's small signals, small chunks, three types as three experiments, a lazy save, exspy's `EDS_SEM_TM002`, the refusals) and RosettaSciIO 0.14.0's reading of them (`Fixtures/reader/reader-truth.json`). The environment of `hspy-writer` |
| `hdf5-virtual` | `generate.py` | a virtual dataset of 120 mappings and h5py's reading of it |
| `hdf5-write` | `generate.py` | HDF5 root-attribute fixtures and h5py pins |
| `mib` | `generate.py`, `app-scaffold.swift` | Quantum Detectors MIB frames and refusals |
| `msa` | `pins.py` | RosettaSciIO's MSA reading of its public test files |
| `arina` | `make_fixtures.py` | planted DECTRIS ARINA scans (master and data files, bitshuffle+LZ4) and RosettaSciIO 0.16.0's reading of each (`truth.json`; `pip install rosettasciio==0.16.0 h5py hdf5plugin`) |
| `blockfile` | `make_fixtures.py` | planted NanoMEGAS blockfiles and RosettaSciIO 0.16.0's reading of each (`truth.json`; `pip install rosettasciio==0.16.0`) |
| `tvips` | `make_fixtures.py` | planted TVIPS streams and RosettaSciIO 0.16.0's reading of each (`truth.json`; `pip install rosettasciio==0.16.0`) |
| `de-movie` | `make_fixtures.py` | planted Direct Electron movies and RosettaSciIO 0.16.0's reading of each, and of its two public ones (`truth.json`; `pip install rosettasciio==0.16.0`) |
| `npy` | `make_fixtures.py` | planted NumPy files and NumPy 2.5.5's reading of each (`truth.json`; `pip install numpy==2.5.5 rosettasciio==0.16.0`) |
| `zspy` | `make_fixtures.py` | planted .zspy stores and RosettaSciIO 0.16.0's reading of each (`truth.json`), Zstandard frames of the reference library (`frames.bin`; `pip install rosettasciio[zspy]==0.16.0 zarr==2.18.7 numcodecs==0.15.2 zstandard==0.26.0 numpy==2.5.5`) |
| `hdf5-lz4` | `generate.py` | datasets compressed with DECTRIS' bitshuffle+LZ4 and LZ4 filters by hdf5plugin, and h5py's reading (`pins.json`; `pip install h5py hdf5plugin`) |
| `ripple` | `make_fixtures.py` | the planted Ripple `.rpl`/`.raw` pairs and RosettaSciIO 0.16.0's reading of each (`ripple-truth.json`; `pip install rosettasciio==0.16.0`) |
| `tia` | `pins.py`, `emi-pins.py` | RosettaSciIO's reading of its public TIA .ser test files (`pins.py` copies them and the .emi files; `RSCIIO_CLONE` names another clone); HyperSpy 2.5.0 loading the .emi files (`emi-pins.py`, run with `References/hspy-venv`) |
| `png` | `generate.py`, `check.py`, `oracle.sh` | the PNG input, the check of the Swift-written PNGs, the first consumer's text-chunk insertion |
| `shaped-tiff` | `pins.py` | tifffile-written TIFFs with the shaped description and RosettaSciIO's reading |
| `tiff-layouts` | `generate.py` | tiled, Deflate and PackBits TIFFs with tifffile's pixels, and ImageJ scale lines with RosettaSciIO's axes |
| `tiff-pins` | `make_planted.py`, `pins.py`, `owner-check.sh` | the planted TIFFs and RosettaSciIO's and tifffile's reading of every public and planted TIFF (`tiff-pins.json`); see its README |
| `units` | `pint_factors.py` | `Sources/FormatoCore/FormatoUnitsFactors.swift`, Pint's SI-prefix factors |
| `velox-axis-order` | `pin_axis_order.py` | RosettaSciIO's energy axis for the planted axis-order stream file |
| `velox-complex` | `make_fixtures.py` | the planted complex Velox images (DPC, half FFT) and RosettaSciIO 0.16.0's reading of them and of its four public files that hold one (`pip install rosettasciio==0.16.0`) |
| `velox-eels` | `pins.py` | a planted Velox EELS spectrum image, read by RosettaSciIO and pyEELSMODEL |
| `velox-elements` | `pins.py` | Velox `Sample.elements`, the file-level metadata groups and segment times |
| `velox-flags` | `make_velox_flags.py` | `velox-flags-planted.emd`, the two public stream flags |
| `velox-policy` | `make_policy_fixtures.py` | `policy/si-units-px.emd`, the unconverted-unit policy file |
| `velox-spectrum` | `pins.py` | planted Velox single-spectrum files and RosettaSciIO's reading |
| `velox-spectrum-image` | `make_velox_si.py`, `pins.py`, `refuter_pins.py`, `owner-check.sh` | the planted spectrum images and RosettaSciIO's spectrum-image reading of them and of the public files, and of the review files |
| `velox-times` | `pins.py` | planted Velox spectrum images with live and real times |
| `velox-tiny` | `make-tiny-fixture.py` | the tiny Velox files `VeloxEMDReaderTests` embeds (from mac4DSTEM) |
| `velox-titles` | `make_velox_titles.py`, `pins.py`, `refuter_pins.py` | the planted Velox title files, RosettaSciIO's reading of them and of the title review files |

`real-files/pins.py` pins what RosettaSciIO 0.16.0 and Pillow make of every DM, TIFF, Ripple and BMP file in a folder outside the
repository; `FORMATO_REAL_FILES=<folder> swift test -c release --filter RealFiles` compares the kit with it. `sources.tsv` lists 31
public files with their licences (`pins.py --download <folder>`).
`owner-check.sh` scripts read the owner's own data from `$MACEM_DATA` into `.build/`, never into the repository.

### Former names

Fixtures written before 2026-10-31 name their generator by its old folder in their `generator` field until they are
regenerated: `tools/step-1` is `dm-velox-pins` (and `units` for `pint_factors.py`), `tools/step-2` is `tiff-pins`,
`tools/step-3` is `velox-titles`, `tools/step-4` is `velox-spectrum-image`. The `set` labels inside those pins
(`step-3-planted`, `step-4`, ...) are kept as written.

## Package checks

```sh
tools/test.sh                   # the gate: swift test -c release, warning-checked
tools/consumer-check/run.sh     # separate packages that compile and run against the public API only
tools/ipad-build.sh             # every library for the iPad Simulator (built, not run; needs Xcode's iOS platform)
tools/build-docs.sh             # the DocC site
tools/xcframework/build-hdf5.sh # Frameworks/FormatoLibHDF5.xcframework, the patched libhdf5 for Mac, iPad and Simulator (from source; needs CMake)
tools/xcframework/build.sh      # the two compression libraries the Mac's libhdf5 loads (from the vendored dylibs)
tools/hdf5-ios/digest.py        # h5py's side of FileDigestTests: one file's values on the Mac, on the iPad and in h5py
```

## Damaged and very large files

```sh
swift build -c release --product formato-check
.build/release/formato-check read <file>...                                 # every way the kit can open it: read, or refused with its words
.build/release/formato-check damage 100 0 <file> [<name of a file beside it>...]   # cut, empty, wrong, and 100 places with bytes overwritten
.build/release/formato-check scan <file>...                                 # every pixel of a generated scan against its formula
```

`tools/file-check` holds the code, which `FormatoDamagedFilesTests` runs on one fixture of nearly every format. `damage` names each case before it
runs it: after a crash, the number of the last one instead of the 0 goes on behind it. `scan` reads a scan of any size in the memory of
one block; the formula is at the top of `ScanCheck.swift`.

```sh
tools/hdf5-fuzz/run.sh 900       # Linux, many hours: libhdf5 under AddressSanitizer on damaged files, and closes that fail
```

The kit's libhdf5 is HDF5 2.1.1 with `tools/xcframework/patches/hdf5-2.1.1-damaged-files.patch` (EMSuite/FormatoKit#214); `docs/parity.md`, "Damaged
files", says what it mends. Run `hdf5-fuzz` for every new HDF5 version and every change of the patch, before the library is built, and
raise the number `H5_formatokit_patches` returns (`HDF5PatchesTests` checks it). The workflow `libhdf5` builds the
framework on GitHub's Mac when the script or a patch changes, keeps it as the run's artifact, and compares it with the one in `Frameworks/`.

## Benchmarks

`tools/benchmarks/bench.py` (with `References/venv`) and `docs/benchmarks.md`.
