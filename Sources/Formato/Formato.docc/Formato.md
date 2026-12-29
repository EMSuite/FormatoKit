# ``Formato``

One entry point for every format FormatoKit reads: find out what a file is, then load its signals.

## Overview

``FormatoLoader/sniff(path:)`` names a file's format from its extension, confirmed by its first bytes (the TIFF and HDF5
signatures, DM's version word, Velox's `Version` dataset, a DECTRIS master file's groups, a TIA series header, a Bruker `.bcf`'s SFS signature, a JEOL file's first
word, the header of a blockfile or a TVIPS stream, NumPy's signature; an `.emi`, `.spx`, EDAX `.spd`, `.lsd` and `.spc` and JEOL `.eds` by their extension); a file whose extension and bytes disagree is
``FormatoFileKind/unknown``. ``FormatoLoader/load(path:)`` returns the signals of a DM, Velox, TIFF, MRC, MSA, NumPy
(`.npy`, one signal), HyperSpy (`.hspy`, `.zspy`), TIA (`.ser` alone, or an `.emi` with every series beside it) or SEM-EDS (Bruker, EDAX and JEOL, through
`FormatoEDS`'s `EDSReader`; a spectrum image's array is an `EDSSparseSpectrumImage`) file the way that format's own module returns them, one result per object (per experiment for HyperSpy), so one
unreadable object does not hide the others.

```swift
import Formato

for result in try FormatoLoader.load(path: "image.dm4") {
    switch result {
    case .success(let lazy): print(lazy.title, lazy.array.shape)
    case .failure(let error): print("refused:", error)
    }
}
```

Formats whose data are 4D datacubes rather than signals (EMPAD, Merlin MIB, py4DSTEM HDF5, DECTRIS ARINA, NanoMEGAS
blockfiles, TVIPS streams) are named, not loaded:
``FormatoLoadError/useDedicatedReader(_:_:)`` points to the reader with its own options (`EMPADReader`, `MIBReader`,
`HDF5Datacube`, `ArinaReader`, `BlockfileReader`, `TVIPSReader`).

## Topics

### Loading

- ``FormatoLoader``
- ``FormatoFileKind``
- ``FormatoLoadError``
