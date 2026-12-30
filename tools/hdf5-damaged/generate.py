"""Three stacks with one short chunk each, and two virtual ones, for the patched libhdf5 (EMSuite/FormatoKit#214).

    References/venv/bin/python -I -B tools/hdf5-damaged/generate.py

Two files hold four patterns of 16 x 16 uint16 at /entry/data/data, one per chunk, compressed with gzip or with h5py's LZF. Chunk 1 is
replaced by one that decodes to its first 8 rows only, as a damaged file can hold it. libhdf5 2.1.1 as released, and h5py with it, returns
those rows and then whatever its memory held behind them.

`short-edge.h5` is not damaged: one pattern of 24 x 16 in chunks of 16 x 16, whose second chunk holds its 8 rows inside the pattern and not the
8 behind it. A writer that stores its own chunks can leave them away; h5py reads every value right.

`virtual-*.h5` are not damaged either: a virtual dataset of 4 x 6 whose source, in the same file, was planned with that size and holds
3 x 6 (a scan that was stopped) or 4 x 3 values. HDF5 as released puts the values of the second in the wrong places.
"""
import pathlib

import h5py
import numpy as np

OUT = pathlib.Path(__file__).resolve().parents[2] / 'Tests/FormatoHDF5Tests/Fixtures/damaged'
OUT.mkdir(parents=True, exist_ok=True)

data = (np.arange(4 * 16 * 16, dtype=np.uint16) // 9 % 5).reshape(4, 16, 16)
for name in ['gzip', 'lzf']:
    path = OUT / f'short-{name}.h5'
    with h5py.File(path, 'w') as f, h5py.File('half', 'w', driver='core', backing_store=False) as h:
        half = h.create_dataset('d', data=data[1, :8].reshape(1, 8, 16), chunks=(1, 8, 16), compression=name)
        mask, raw = half.id.read_direct_chunk((0, 0, 0))
        whole = f.create_dataset('entry/data/data', data=data, chunks=(1, 16, 16), compression=name)
        whole.id.write_direct_chunk((1, 0, 0), raw, mask)
    print(path.name, path.stat().st_size, 'bytes, chunk 1:', len(raw), 'bytes')

edge = (np.arange(24 * 16, dtype=np.uint16) // 9 % 5).reshape(1, 24, 16)
path = OUT / 'short-edge.h5'
with h5py.File(path, 'w') as f, h5py.File('half', 'w', driver='core', backing_store=False) as h:
    half = h.create_dataset('d', data=edge[:, 16:], chunks=(1, 8, 16), compression='gzip')
    mask, raw = half.id.read_direct_chunk((0, 0, 0))
    whole = f.create_dataset('entry/data/data', data=edge, chunks=(1, 16, 16), compression='gzip')
    whole.id.write_direct_chunk((0, 16, 0), raw, mask)
with h5py.File(path) as f:
    assert (f['entry/data/data'][()] == edge).all()
print(path.name, path.stat().st_size, 'bytes, chunk 1:', len(raw), 'bytes')

for name, held in [('short', (3, 6)), ('narrow', (4, 3))]:
    path = OUT / f'virtual-{name}.h5'
    with h5py.File(path, 'w') as f:
        f['source'] = np.arange(1, held[0] * held[1] + 1, dtype=np.int32).reshape(held)
        layout = h5py.VirtualLayout((4, 6), np.int32)
        layout[...] = h5py.VirtualSource('.', 'source', shape=(4, 6))[...]
        f.create_virtual_dataset('virtual', layout, fillvalue=0)
    print(path.name, path.stat().st_size, 'bytes')
