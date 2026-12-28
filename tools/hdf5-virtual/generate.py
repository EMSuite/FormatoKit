"""A virtual dataset of 120 mappings and h5py's reading of it, for FormatoHDF5 (FormatoKit#196).

    References/venv/bin/python -I -B tools/hdf5-virtual/generate.py

From 50 mappings on, HDF5 sorts them into a tree with the C library's qsort_r, whose arguments Darwin orders differently from GNU. A
libhdf5 configured without its Darwin flag, as CMake's system name for iPadOS leads to, crashes there or reads the wrong tile. The
mappings are written in a shuffled order, so the sort has work to do. The tiles sit in the same file, which needs no second one.
"""
import hashlib
import json
import pathlib

import h5py
import numpy as np

OUT = pathlib.Path(__file__).resolve().parents[2] / 'Tests/FormatoHDF5Tests/Fixtures/virtual'
OUT.mkdir(parents=True, exist_ok=True)
ROWS, COLUMNS, SIDE = 10, 12, 4


def sha(a):
    return hashlib.sha256(np.ascontiguousarray(a.astype('<u2')).tobytes()).hexdigest()


def main():
    path = OUT / 'virtual-120.h5'
    y, x = np.mgrid[0:ROWS * SIDE, 0:COLUMNS * SIDE]
    image = (100 * y + x).astype(np.uint16)
    layout = h5py.VirtualLayout(shape=image.shape, dtype=np.uint16)
    with h5py.File(path, 'w', libver='latest') as f:
        for k in np.random.default_rng(196).permutation(ROWS * COLUMNS):
            r, c = divmod(int(k), COLUMNS)
            tile = np.s_[r * SIDE:(r + 1) * SIDE, c * SIDE:(c + 1) * SIDE]
            layout[tile] = h5py.VirtualSource(f.create_dataset(f'tiles/{k:03d}', data=image[tile]))
        f.create_virtual_dataset('image', layout, fillvalue=0)
    with h5py.File(path, 'r') as f:
        read = f['image'][...]
        assert np.array_equal(read, image)
        pins = {'h5py': h5py.__version__, 'path': '/image', 'shape': list(read.shape), 'dtype': str(read.dtype),
                'mappings': len(f['image'].virtual_sources()), 'sha256': sha(read),
                'slab': {'start': [6, 5], 'count': [9, 30], 'sha256': sha(f['image'][6:15, 5:35])}}
    (OUT / 'pins.json').write_text(json.dumps(pins, indent=1) + '\n')
    print(pins, path.stat().st_size, 'bytes')


main()
