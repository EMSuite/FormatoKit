"""Deflate, PackBits, tiled, grey-ramp and ImageJ-unit TIFF fixtures with tifffile's reading of them, for
FormatoTIFFTests/TIFFLayoutsTests.swift and TIFFImageJUnitTests.swift (FormatoKit#6).

    References/venv/bin/python -I -B tools/tiff-layouts/generate.py

tifffile (imagecodecs' encoders) writes Tests/FormatoTIFFTests/Fixtures/layouts/*.tif; pins.json records how tifffile reads each
back: shape, dtype, the SHA-256 of its little-endian bytes and, for one grey page (what TIFFAppImage reads), of its float32 values.
The image is 37 x 53, so the 16 x 32 tiles run past its right and bottom edges, and no strip height divides it.

`scales` records RosettaSciIO's axes (0.16.0) of the ImageJ files: it takes the scale of any unit and names only "micron".
"""
import hashlib
import json
import pathlib
from importlib.metadata import version

import imagecodecs
import numpy as np
import tifffile

ROOT = pathlib.Path(__file__).resolve().parents[2]
OUT = ROOT / 'Tests/FormatoTIFFTests/Fixtures/layouts'
TILE = dict(tile=(16, 32))


def sha(a):
    a = np.ascontiguousarray(a)
    return hashlib.sha256(a.astype(a.dtype.newbyteorder('<'), copy=False).tobytes()).hexdigest()


def images():
    y, x = np.mgrid[0:37, 0:53]
    ramp = (x * 3 + y * 7).astype(np.float64)
    disc = (x - 26) ** 2 + (y - 18) ** 2 < 12 ** 2
    f32 = (ramp * 0.37 - 20 + 400 * disc).astype(np.float32)
    u16 = (ramp * 300 + 1000 * disc).astype(np.uint16)
    i16 = (ramp * 50 - 9000 * disc).astype(np.int16)
    u8 = (ramp % 256).astype(np.uint8)
    rgb = np.stack([(x * 4) % 256, (y * 6) % 256, ((x + y) * 3) % 256], axis=-1).astype(np.uint8)
    ramp_table = np.tile(np.arange(256, dtype=np.uint16) * 257, (3, 1))
    # Zeiss SmartSEM's table (FormatoKit#234): the ramp but for the 27 colours of its annotations, at 9, 18, ... 243, in the file
    # test_tiff_Zeiss_SEM_512pix.tif of RosettaSciIO; other colours here
    zeiss_table = ramp_table.copy()
    zeiss_table[:, 9:244:9] = np.stack([np.arange(27) * 2400, np.arange(27)[::-1] * 2400, np.full(27, 65535)])
    fire = np.stack([np.arange(256) * 257, np.arange(256) * 128, np.zeros(256)]).astype(np.uint16)
    deflate, old = dict(compression=8), dict(compression=32946)
    pack = dict(compression=32773)
    # name, data, tifffile.imwrite options, one grey page that TIFFAppImage reads too
    return [
        ('deflate-f32', f32, dict(rowsperstrip=8, **deflate), True),
        ('deflate-u16-pred2', u16, dict(rowsperstrip=6, predictor=2, **deflate), True),
        ('deflate-u16-pred2-be', u16, dict(rowsperstrip=6, predictor=2, byteorder='>', **deflate), True),
        ('deflate-i16-pred2', i16, dict(predictor=2, **deflate), True),
        ('deflate-f32-pred3-be', f32, dict(rowsperstrip=8, predictor=3, byteorder='>', **deflate), True),
        ('deflate-f64-pred3', f32.astype(np.float64) * 1.5, dict(predictor=3, **deflate), True),
        ('deflate-old-u8', u8, dict(rowsperstrip=10, **old), True),
        ('deflate-rgb8-pred2', rgb, dict(predictor=2, photometric='rgb', **deflate), False),
        ('packbits-u8', (u8 // 32) * 32, dict(rowsperstrip=10, **pack), True),
        ('packbits-u16-be', u16, dict(rowsperstrip=7, byteorder='>', **pack), True),
        ('tiled-u16', u16, dict(**TILE), True),
        ('tiled-f32-be', f32, dict(byteorder='>', **TILE), True),
        ('tiled-rgb8', rgb, dict(photometric='rgb', **TILE), False),
        ('tiled-lzw-u16-pred2', u16, dict(compression='lzw', predictor=2, **TILE), True),
        ('tiled-deflate-f32-pred3', f32, dict(predictor=3, **deflate, **TILE), True),
        ('tiled-deflate-u16-pred2-be', u16, dict(predictor=2, byteorder='>', **deflate, **TILE), True),
        ('tiled-packbits-u8', u8, dict(**pack, **TILE), True),
        ('tiled-one', u8, dict(tile=(48, 64)), True),
        ('grey-ramp-u8', u8, dict(photometric='palette', colormap=ramp_table), True),
        ('zeiss-table-u8', u8, dict(photometric='palette', colormap=zeiss_table), True),
        ('colour-table-u8', u8, dict(photometric='palette', colormap=fire), False),
        ('stack-deflate', np.stack([u16, u16 // 2, u16 // 3]), dict(predictor=2, **deflate), False),
        ('stack-tiled', np.stack([u16, u16 // 2, u16 // 3]), dict(**TILE), False),
    ]


# ImageJ files: the unit as ImageJ writes it, ResolutionUnit, pixels per unit of the columns and the rows, more lines
IMAGEJ = [
    ('ij-nm', 'nm', 1, (38461538, 1000000), (38461538, 1000000), ''),
    ('ij-micro-escaped', '\\u00B5m', 1, (4530000, 1000000), (4530000, 1000000), ''),
    ('ij-micron', 'micron', 1, (4530000, 1000000), (4530000, 1000000), ''),
    ('ij-reciprocal', '1/nm', 1, (99900, 1000), (50000, 1000), ''),
    ('ij-nm-rows-pm', 'nm', 1, (4, 1), (1, 500), 'yunit=pm\n'),
    # An image editor saved the file again: its 72 pixels per inch stand where the scale was (as in Zenodo 3746967)
    ('ij-nm-resaved-72-dpi', 'nm', 2, (72, 1), (72, 1), ''),
    ('ij-micron-resaved-72-dpi', 'micron', 2, (72, 1), (72, 1), ''),
    ('ij-inch', 'inch', 2, (72, 1), (72, 1), ''),
    ('ij-pixel', 'pixel', 1, (1, 1), (1, 1), ''),
]


def main():
    from rsciio.tiff import file_reader

    OUT.mkdir(parents=True, exist_ok=True)
    pins, scales = {}, {}
    for name, data, options, app in images():
        path = OUT / f'{name}.tif'
        with tifffile.TiffWriter(path, byteorder=options.pop('byteorder', '<')) as w:
            planes = data if name.startswith('stack') else [data]
            for plane in planes:
                # A grey page says so: tifffile would not guess a photometric from the shape alone.
                w.write(plane, metadata=None, **{'photometric': 'minisblack', **options})
        with tifffile.TiffFile(path) as t:
            page, back = t.pages[0], t.asarray()
            assert back.dtype == data.dtype and np.array_equal(back, data), name
            pin = {'shape': list(back.shape), 'dtype': str(back.dtype), 'sha256': sha(back), 'compression': int(page.compression),
                   'predictor': int(page.predictor), 'tiled': bool(page.is_tiled), 'blocks': len(page.dataoffsets)}
        if app:
            pin['appFloat32Sha256'] = sha(back.astype(np.float32))
        pins[name] = pin
    small = np.arange(12, dtype=np.uint16).reshape(3, 4)
    for name, unit, resolution_unit, x, y, more in IMAGEJ:
        path = OUT / f'{name}.tif'
        tifffile.imwrite(path, small, description=f'ImageJ=1.54f\nunit={unit}\n{more}', metadata=None, photometric='minisblack',
                         resolution=(x, y), resolutionunit=resolution_unit)
        axes = file_reader(str(path))[0]['axes']
        scales[name] = {a['name']: {'scale': a['scale'], 'units': str(a['units'] or '')} for a in axes}
    doc = {'tifffile': tifffile.__version__, 'imagecodecs': imagecodecs.__version__, 'rosettasciio': version('rosettasciio'),
           'files': pins, 'scales': scales}
    (OUT / 'pins.json').write_text(json.dumps(doc, indent=1, sort_keys=True, ensure_ascii=False) + '\n')
    print(f'{OUT.relative_to(ROOT)}: {len(pins)} + {len(scales)} files, {sum(f.stat().st_size for f in OUT.iterdir())} bytes')


if __name__ == '__main__':
    main()
