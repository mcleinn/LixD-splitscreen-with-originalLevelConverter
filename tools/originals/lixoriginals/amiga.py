"""Amiga side: disk images and file formats of the original games.

- IPF (SPS/CAPS) images of the DMA Design custom-format disks (Lemmings,
  Oh No! More Lemmings): records, the data stream of each track, MFM
  decoding, the disk directory.
- ADF images: either sector dumps of those custom disks (a directory at
  $400, file data from $1600, as on cracked copies), or plain AmigaDOS
  (OFS) disks as used by the Christmas Lemmings demos.
- The games' packer (a ByteKiller-style LZ with a trailer).
- IFF ILBM pictures and IFF 8SVX samples.

Standard library only. All of this is format knowledge; no game data.
"""
import struct

from .util import ImportError_

ADF_SIZE = 901120


# --- IPF ---------------------------------------------------------------------

def _be32(b, o):
    return struct.unpack_from('>I', b, o)[0]


def _ipf_records(data):
    pos = 0
    while pos + 12 <= len(data):
        typ = data[pos:pos + 4]
        ln = _be32(data, pos + 4)
        if ln < 12 or pos + ln > len(data):
            raise ImportError_('IPF record %r at %d is broken' % (typ, pos))
        body = data[pos + 12:pos + ln]
        nxt = pos + ln
        extra = b''
        if typ == b'DATA':
            dlen = _be32(body, 0)
            extra = data[nxt:nxt + dlen]
            nxt += dlen
        yield typ, body, extra
        pos = nxt


def _ipf_stream(extra, off):
    """Elements (type, payload) of an IPF block stream, byte-sized."""
    out = []
    while off < len(extra):
        head = extra[off]
        off += 1
        typ = head & 0x1f
        if typ == 0:
            break
        szw = head >> 5
        size = int.from_bytes(extra[off:off + szw], 'big')
        off += szw
        payload = b''
        if typ in (1, 2, 3, 4):
            payload = extra[off:off + size]
            off += size
        out.append((typ, payload))
    return out


_SPREAD = []
for _v in range(256):
    _r = 0
    for _i in range(8):
        if _v & (1 << _i):
            _r |= 1 << (2 * _i)
    _SPREAD.append(_r)


def _mfm_words(raw):
    """DMA disks: each word from two raw bytes, odd bits then even bits."""
    out = bytearray()
    for i in range(0, len(raw) - 1, 2):
        out += struct.pack('>H', (_SPREAD[raw[i]] << 1) | _SPREAD[raw[i + 1]])
    return bytes(out)


def dma_blocks_from_ipf(data):
    """Logical 1 KB blocks of a DMA custom-format disk: {number: (bytes, ok)}."""
    if data[:4] != b'CAPS':
        raise ImportError_('not an IPF image')
    imges, datas = {}, {}
    for typ, body, extra in _ipf_records(data):
        if typ == b'IMGE':
            f = struct.unpack_from('>14I', body)
            imges[f[13]] = dict(cyl=f[0], head=f[1], blocks=f[10])
        elif typ == b'DATA':
            datas[_be32(body, 12)] = extra
    blocks = {}
    for key, im in imges.items():
        if im['blocks'] != 1 or key not in datas:
            continue
        extra = datas[key]
        desc = struct.unpack_from('>8I', extra, 0)
        payloads = [p for t, p in _ipf_stream(extra, desc[7]) if t == 2]
        if not payloads or len(payloads[0]) < 2 + 6 * 0x402:
            continue
        p = payloads[0]
        for b in range(6):
            dec = _mfm_words(p[2 + b * 0x402: 2 + (b + 1) * 0x402])
            ck = struct.unpack('>H', dec[:2])[0]
            body = dec[2:]
            ok = sum(struct.unpack('>512H', body)) & 0xffff == ck
            blocks[im['cyl'] * 12 + im['head'] * 6 + b] = (body, ok)
    return blocks


def dma_files_from_blocks(blocks):
    """Files of a DMA disk from its logical blocks: {name: bytes}, bad names."""
    if not all(n in blocks for n in range(12, 16)):
        raise ImportError_('no DMA disk directory found')
    d = b''.join(blocks[n][0] for n in range(12, 16))
    owner = d[0xc00:0x1000]
    files, damaged = {}, []
    for i in range(192):
        e = d[i * 16:(i + 1) * 16]
        if e[0] == 0xff:
            continue
        name = e[:12].split(b'\0')[0].decode('latin1')
        size = _be32(e, 12)
        if name == 'Reserved' or not name:
            continue
        bl = [n for n in range(len(owner)) if owner[n] == i]
        files[name] = b''.join(blocks[n][0] if n in blocks else b'\0' * 0x400
                               for n in bl)[:size]
        if not all(blocks.get(n, (None, False))[1] for n in bl):
            damaged.append(name)
    return files, damaged


def dma_files_from_adf(data):
    """Sector dump of a DMA disk: directory at $400, data from $1600 in order."""
    files = {}
    pos = 0x1600
    for i in range(192):
        e = data[0x400 + 16 * i: 0x400 + 16 * (i + 1)]
        if e[0] == 0xff:
            continue
        name = e[:12].split(b'\0')[0].decode('latin1')
        size = _be32(e, 12)
        if name == 'Reserved':
            continue
        if not name or pos + size > len(data):
            raise ImportError_('not a DMA-format ADF')
        files[name] = data[pos:pos + size]
        pos += size
    if not files:
        raise ImportError_('not a DMA-format ADF')
    return files


def ofs_files_from_adf(disk):
    """Plain AmigaDOS (OFS) disk -> {name: bytes}, all directories flattened."""
    if len(disk) != ADF_SIZE or disk[:4] != b'DOS\0':
        raise ImportError_('not an AmigaDOS OFS disk')
    seen = set()

    def block(number):
        if not 2 <= number < len(disk) // 512 or number in seen:
            raise ImportError_('broken AmigaDOS disk (block %d)' % number)
        seen.add(number)
        raw = disk[number * 512:number * 512 + 512]
        words = struct.unpack('>128I', raw)
        if sum(words) % (1 << 32):
            raise ImportError_('checksum error in block %d' % number)
        return raw, words

    _, root = block(880)
    pending = [root]
    files = {}
    while pending:
        directory = pending.pop()
        for key in directory[6:78]:
            while key:
                raw, header = block(key)
                if header[-1] == 2:
                    pending.append(header)
                else:
                    name = raw[433:433 + raw[432]].decode('latin1')
                    data = bytearray()
                    sector, seq = header[4], 1
                    while sector:
                        sraw, words = block(sector)
                        if words[:3] != (8, key, seq) or words[3] > 488:
                            raise ImportError_('broken file %s' % name)
                        data += sraw[24:24 + words[3]]
                        sector, seq = words[4], seq + 1
                    files[name] = bytes(data[:header[81]])
                key = header[-4]
    return files


# --- The games' packer ---------------------------------------------------------

def depack(data):
    """Unpacked bytes, or None if (data) isn't a valid packed file."""
    if len(data) < 12 or len(data) % 4:
        return None
    longs = struct.unpack('>%dI' % (len(data) // 4), data)
    ulen = longs[-1]
    if not 0 < ulen <= 4000000:
        return None
    st = [longs[-3], longs[-2] ^ longs[-3], len(longs) - 3]

    def bit():
        d0 = st[0]
        c = d0 & 1
        d0 >>= 1
        if d0 == 0:
            st[2] -= 1
            if st[2] < 0:
                raise IndexError
            d0 = longs[st[2]]
            st[1] ^= d0
            c = d0 & 1
            d0 = (d0 >> 1) | 0x80000000
        st[0] = d0
        return c

    def bits(n):
        v = 0
        for _ in range(n):
            v = (v << 1) | bit()
        return v

    out = bytearray(ulen)
    a2 = ulen
    try:
        while a2 > 0:
            if bit() == 0:
                if bit() == 0:
                    for _ in range(bits(3) + 1):
                        a2 -= 1
                        out[a2] = bits(8)
                    continue
                offbits, cnt = 8, 2
            else:
                t = bits(2)
                if t == 3:
                    for _ in range(bits(8) + 9):
                        a2 -= 1
                        out[a2] = bits(8)
                    continue
                if t == 2:
                    cnt, offbits = bits(8) + 1, 12
                else:
                    offbits, cnt = 9 + t, 3 + t
            off = bits(offbits)
            for _ in range(cnt):
                a2 -= 1
                out[a2] = out[a2 + off] if a2 + off < ulen else 0
    except IndexError:
        return None
    if a2 != 0 or st[1] != 0:
        return None
    return bytes(out)


# --- IFF -------------------------------------------------------------------------

def _chunks(data, pos, end):
    while pos + 8 <= end:
        tag, size = struct.unpack_from('>4sI', data, pos)
        if pos + 8 + size > end:
            raise ImportError_('truncated IFF chunk %r' % tag)
        yield pos, tag, data[pos + 8:pos + 8 + size]
        pos += 8 + size + (size & 1)


def read_ilbm(data):
    """IFF ILBM -> (width, height, palette [(r,g,b)], rows [[index]])."""
    if data[:4] != b'FORM' or data[8:12] != b'ILBM':
        raise ImportError_('not an ILBM picture')
    parts = {tag: body for _, tag, body in _chunks(data, 12, min(len(data), 8 + _be32(data, 4)))}
    if b'BMHD' not in parts or b'BODY' not in parts:
        raise ImportError_('ILBM without BMHD or BODY')
    w, h, _, _, planes, masking, comp = struct.unpack_from('>HHhhBBB', parts[b'BMHD'])
    cmap = parts.get(b'CMAP', b'')
    pal = [tuple(cmap[3 * i:3 * i + 3]) for i in range(len(cmap) // 3)]
    body = parts[b'BODY']
    rowbytes = ((w + 15) // 16) * 2
    nplanes = planes + (1 if masking == 1 else 0)
    need = rowbytes * nplanes * h
    if comp == 1:
        out = bytearray()
        i = 0
        while len(out) < need and i < len(body):
            n = body[i]
            i += 1
            if n < 128:
                out += body[i:i + n + 1]
                i += n + 1
            elif n > 128:
                out += bytes([body[i]]) * (257 - n)
                i += 1
        body = bytes(out)
    if len(body) < need:
        raise ImportError_('ILBM BODY too short')
    rows = []
    for y in range(h):
        row = [0] * w
        for p in range(planes):
            o = (y * nplanes + p) * rowbytes
            for x in range(w):
                if body[o + (x >> 3)] & (0x80 >> (x & 7)):
                    row[x] |= 1 << p
        rows.append(row)
    return w, h, pal, rows


def find_ilbm(data):
    """The first ILBM inside (data), e.g., after a loader header."""
    i = data.find(b'FORM')
    while i >= 0:
        if data[i + 8:i + 12] == b'ILBM':
            return read_ilbm(data[i:])
        i = data.find(b'FORM', i + 1)
    raise ImportError_('no ILBM picture found')


def read_8svx_bank(data):
    """Concatenated IFF 8SVX samples -> [(name, header rate, signed 8-bit
    bytes)] in file order. The bytes are the one-shot part, which is all that
    the games play of their sound effects (see sfx.py); the header rate is
    not what the games play them at."""
    out = []
    for _, tag, form in _chunks(data, 0, len(data)):
        if tag != b'FORM' or form[:4] != b'8SVX':
            continue
        parts = {t: b for _, t, b in _chunks(form, 4, len(form))}
        if b'VHDR' not in parts or b'BODY' not in parts:
            continue
        oneshot, _, _, rate = struct.unpack_from('>IIIH', parts[b'VHDR'])
        name = parts.get(b'NAME', b'').split(b'\0')[0].decode('latin1').strip()
        body = parts[b'BODY'][:oneshot] if oneshot else parts[b'BODY']
        out.append((name, rate, body))  # keep every one: callers count positions
    return out
