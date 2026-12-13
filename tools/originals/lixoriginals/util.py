"""Small helpers: messages, questions, PNG/BMP files. Standard library only."""
import struct
import sys
import zlib
from pathlib import Path


class ImportError_(Exception):
    """A problem with one input that should be reported, not crash the run."""


_assume_yes = False


def set_assume_yes(b):
    global _assume_yes
    _assume_yes = b


def say(msg=''):
    print(msg, flush=True)


def warn(msg):
    print('WARNING: ' + msg, flush=True)


def ask(question):
    """Yes/no question, default no. Never blocks without a terminal."""
    if _assume_yes:
        say(question + ' [y/N] y (--yes)')
        return True
    if not sys.stdin or not sys.stdin.isatty():
        say(question + ' [y/N] n (no terminal; use --yes to agree)')
        return False
    try:
        answer = input(question + ' [y/N] ')
    except (EOFError, KeyboardInterrupt):
        say()
        return False
    return answer.strip().lower() in ('y', 'yes')


# --- PNG (RGBA) and BMP (4/8-bit palettised) --------------------------------

CLEAR = (0, 0, 0, 0)


def opaque(c):
    return (c[0], c[1], c[2], 255)


def write_png(path, rows):
    """rows: list of rows of (r, g, b, a). Deterministic output."""
    h, w = len(rows), len(rows[0])
    raw = b''.join(b'\0' + bytes(c for px in r for c in px) for r in rows)

    def chunk(t, b):
        return (struct.pack('>I', len(b)) + t + b
                + struct.pack('>I', zlib.crc32(t + b) & 0xffffffff))
    Path(path).write_bytes(
        b'\x89PNG\r\n\x1a\n'
        + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
        + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))


def read_bmp(path):
    """4- or 8-bit BMP -> (width, height, palette [(r,g,b)], rows [[index]])."""
    d = Path(path).read_bytes()
    if d[:2] != b'BM' or len(d) < 54:
        raise ImportError_('%s: not a BMP file' % path)
    off, hsize = struct.unpack_from('<I', d, 10)[0], struct.unpack_from('<I', d, 14)[0]
    w, h = struct.unpack_from('<ii', d, 18)
    bpp = struct.unpack_from('<H', d, 28)[0]
    ncol = struct.unpack_from('<I', d, 46)[0] or (1 << bpp)
    if bpp not in (4, 8) or not 0 < w <= 4096 or not 0 < abs(h) <= 4096:
        raise ImportError_('%s: unsupported BMP (%d bits, %dx%d)' % (path, bpp, w, h))
    pbase = 14 + hsize
    pal = [tuple(d[pbase + 4 * i:pbase + 4 * i + 3][::-1]) for i in range(ncol)]
    pitch = ((w * bpp + 31) // 32) * 4
    rows = []
    for y in range(abs(h)):
        raw = d[off + y * pitch: off + (y + 1) * pitch]
        if bpp == 8:
            rows.append(list(raw[:w]))
        else:
            rows.append([(raw[x // 2] >> 4) if x % 2 == 0 else (raw[x // 2] & 15)
                         for x in range(w)])
    if h > 0:
        rows.reverse()
    return w, abs(h), pal, rows
