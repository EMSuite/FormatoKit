# The bundled HDF5 library

FormatoKit ships HDF5 2.1.1 with its compression libraries, libsz and libaec. The arm64 libraries are dynamic-framework XCFrameworks, binary targets of the package (`FormatoLibHDF5`, `FormatoLibSZ`, `FormatoLibAEC`), so a package that depends on FormatoKit reads HDF5 files with nothing installed and no variable set. An app that embeds them has Xcode embed and sign them with the app's own identity at archive time, so they pass Hardened Runtime and notarisation.

`FormatoLibHDF5` holds a slice each for the Mac, the iPad and the iPad Simulator on Apple silicon, all built from the same source. On the Mac it loads `FormatoLibSZ` and `FormatoLibAEC` beside it; on iPadOS both are inside it. HDF5's high-level library is not in it.

## What is changed in it

HDF5 2.1.1 as the HDF Group released it can crash, hang, or return other memory as data when a file is damaged. The copy that ships with FormatoKit carries patches (`tools/xcframework/patches`) that refuse such a file instead, so a reader throws an error. Whole files read as before, except a few that crash HDF5 as released or that it reads wrongly, such as a virtual dataset whose source has rows of another length, which is refused. The file format is the same. A copy from elsewhere, loaded through `FORMATO_HDF5_PATH` or the host's own, does not have them; a patched library has the function `H5_formatokit_patches`.

The readers open the library at run time. They never link it, so the copy they use can be replaced without rebuilding them.

The library reads gzip (deflate), szip, shuffle and Fletcher-32 itself. FormatoKit adds three filters when it loads the library, decode only: h5py's LZF (filter 32000), which AZtec uses for an `.h5oina`'s patterns, and the two of DECTRIS detectors, bitshuffle with LZ4 (32008) and LZ4 alone (32004). Datasets compressed with any other filter, such as Blosc or bitshuffle with Zstandard, fail to read.

## Where the library is found

The Velox reader looks for libhdf5 in this order, and uses the first copy it can load:

1. The path in the `FORMATO_HDF5_PATH` environment variable, when it is set.
2. The host's own `libhdf5.dylib` in its private frameworks folder.
3. A `libhdf5.dylib` in the `Frameworks` folder beside the executable.
4. The copy that ships with FormatoKit, given by ``FormatoHDF5Library/bundledLibraryPath``: the `FormatoLibHDF5` framework the process has loaded, or one in the host's `Frameworks` folder or beside the executable.
5. The loader's own search path, in debug builds only. A release build loads only a library at a path the host or FormatoKit placed.

The library it loads must also be libhdf5 2.1.x, the version the readers' structure layouts were measured on. Any other version is refused with a message that names it. A library that lacks one of the functions the readers call is closed again and refused before any of its code runs.

The libraries are arm64 only: macOS 15 or later, and iPadOS 18 or later with its Simulator. Set `FORMATO_HDF5_PATH` in the process environment before the process starts reading files. A host that embeds its own copy and leaves out the framework gets nil from ``FormatoHDF5Library/bundledLibraryPath``, not a crash, and the search goes on to the next candidate.

```swift
import FormatoHDF5

if let path = FormatoHDF5Library.bundledLibraryPath {
    print("Shipped libhdf5 at \(path)")
}
```

## Calls under one lock

Every call into libhdf5 runs under the lock of ``HDF5Serial``. The lock lets one thread at a time make a call, so every call is made inside ``HDF5Serial/run(_:)``. The lock is recursive: a call that runs inside another on the same thread does not wait for itself.

```swift
import FormatoHDF5

HDF5Serial.run {
    // Every libhdf5 call goes here, for example H5Fopen and H5Dread.
}
```

## Quitting while a read is in progress

A process that calls `exit` runs the library's own teardown, and that teardown must not race a call still in progress. A loader calls ``HDF5Serial/installExitBarrier()`` right after its first successful `H5open`, and never before. The barrier makes the exit wait for the call in flight, for at most ``HDF5Serial/exitBarrierBound`` (10 seconds). After that the process exits without the teardown, so a thread stuck inside the library cannot hold the quit forever.
