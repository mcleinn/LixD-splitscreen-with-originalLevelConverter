"""Minimal Impulse Tracker .it writer (sample mode, no instruments), written from
the public ITTECH layout: signed 8- or 16-bit samples with C5Speed and forward
loops, channel panning and volume, volume column, effects. Standard library only.
"""
import struct

# IT effect letters as numbers (A = 1)
CMD_A, CMD_S, CMD_T = 1, 19, 20
NOTE_CUT = 254


class ITSample:
    """data: 8-bit signed bytes, or with bits16 little-endian signed 16-bit words.
    loop_start/loop_len count sample frames."""
    def __init__(self, name, data, c5speed, loop_start=0, loop_len=0, volume=64, bits16=False):
        self.name, self.data, self.c5speed = name, bytes(data), int(round(c5speed))
        self.loop_start, self.loop_len, self.volume = loop_start, loop_len, volume
        self.bits16 = bits16
        self.frames = len(self.data) // (2 if bits16 else 1)


def _text(s, n):
    return s.encode('latin1', 'replace')[:n].ljust(n, b'\0')


def pack_pattern(rows, channels):
    """rows: list of rows, a row = list of cells (note, sample, vol, cmd, param) per channel.
    note: None = empty, 0..119 note, 254 cut; sample 0 = none; vol None = none, 0..64;
    cmd 0 = none. Every non-empty cell is written with an explicit mask."""
    out = bytearray()
    for row in rows:
        for ch, (note, smp, vol, cmd, par) in enumerate(row[:channels]):
            mask = ((note is not None) * 1) | ((smp != 0) * 2) | ((vol is not None) * 4) | \
                   ((cmd != 0) * 8)
            if not mask:
                continue
            out.append((ch + 1) | 0x80)
            out.append(mask)
            if mask & 1:
                out.append(note)
            if mask & 2:
                out.append(smp)
            if mask & 4:
                out.append(vol)
            if mask & 8:
                out += bytes((cmd, par))
        out.append(0)
    return bytes(out)


def it_bytes(title, pans, vols, patterns, orders, speed, tempo, samples,
             global_volume=128, mix_volume=48):
    """pans/vols: per used channel (0-64); other channels are disabled.
    patterns: list of row lists; orders: pattern indices."""
    if not (1 <= len(orders) <= 255 and len(patterns) <= 200 and 1 <= len(samples) <= 99):
        raise ValueError('IT limits exceeded (orders/patterns/samples)')
    if not (1 <= speed <= 255 and 32 <= tempo <= 255):
        raise ValueError('speed/tempo out of range')
    channels = len(pans)
    ordlist = list(orders) + [255]
    head = bytearray(b'IMPM' + _text(title, 26) + struct.pack('<H', 0x0410))
    head += struct.pack('<HHHH', len(ordlist), 0, len(samples), len(patterns))
    head += struct.pack('<HHHH', 0x0214, 0x0214, 1 | 8, 0)       # stereo, linear slides
    head += bytes((global_volume, mix_volume, speed, tempo, 128, 0))
    head += struct.pack('<HII', 0, 0, 0)
    chpan = bytes(pans) + bytes([128 + 32] * (64 - channels))
    chvol = bytes(vols) + bytes([64] * (64 - channels))
    head += chpan + chvol + bytes(ordlist)
    table_pos = len(head)
    head += bytes(4 * (len(samples) + len(patterns)))
    body = bytearray()
    base = len(head)
    smp_offsets, pat_offsets = [], []
    # sample headers first, then patterns, then sample data
    smp_hdr_pos = []
    for s in samples:
        smp_hdr_pos.append(base + len(body))
        body += bytes(0x50)
    for rows in patterns:
        if not 1 <= len(rows) <= 200:
            raise ValueError('pattern rows')
        pat_offsets.append(base + len(body))
        packed = pack_pattern(rows, channels)
        body += struct.pack('<HH', len(packed), len(rows)) + bytes(4) + packed
    for i, s in enumerate(samples):
        data_pos = base + len(body)
        body += s.data
        loop = 0x10 if s.loop_len else 0
        hdr = bytearray(b'IMPS' + _text('', 12) + b'\0')
        hdr += bytes((64, 0x01 | loop | (0x02 if s.bits16 else 0), s.volume)) + _text(s.name, 26)
        hdr += bytes((0x01, 32))          # signed samples; default pan 32, not used (bit 7 off)
        hdr += struct.pack('<IIIIIII', s.frames, s.loop_start if loop else 0,
                           s.loop_start + s.loop_len if loop else 0, s.c5speed, 0, 0, data_pos)
        hdr += bytes(4)
        rel = smp_hdr_pos[i] - base
        body[rel:rel + 0x50] = hdr
    for i, off in enumerate(smp_hdr_pos + pat_offsets):
        struct.pack_into('<I', head, table_pos + 4 * i, off)
    return bytes(head + body)


def check_it(d):
    """Independent structural check of an .it written here: follows every offset, walks
    every pattern by its own packing rules. Raises ValueError on inconsistency."""
    if d[:4] != b'IMPM':
        raise ValueError('no IMPM signature')
    ordnum, insnum, smpnum, patnum, cwt, cmwt, flags, special = struct.unpack_from('<8H', d, 0x20)
    gv, mv, speed, tempo = d[0x30:0x34]
    orders = list(d[0xC0:0xC0 + ordnum])
    if orders[-1] != 255:
        raise ValueError('order list not terminated')
    p = 0xC0 + ordnum
    ins_off = struct.unpack_from('<%dI' % insnum, d, p)
    p += 4 * insnum
    smp_off = struct.unpack_from('<%dI' % smpnum, d, p)
    p += 4 * smpnum
    pat_off = struct.unpack_from('<%dI' % patnum, d, p)
    used = set()
    pat_rows = []
    for po in pat_off:
        plen, rows = struct.unpack_from('<HH', d, po)
        body = d[po + 8:po + 8 + plen]
        i, r, masks = 0, 0, {}
        while i < len(body):
            cv = body[i]
            i += 1
            if cv == 0:
                r += 1
                continue
            ch = (cv - 1) & 63
            used.add(ch)
            if cv & 0x80:
                masks[ch] = body[i]
                i += 1
            m = masks.get(ch)
            if m is None:
                raise ValueError('channel without mask')
            i += (m & 1) + ((m >> 1) & 1) + ((m >> 2) & 1) + 2 * ((m >> 3) & 1)
        if i != len(body) or r != rows:
            raise ValueError('pattern at %d: %d rows decoded, %d declared' % (po, r, rows))
        pat_rows.append(rows)
    total_smp = 0
    for so in smp_off:
        if d[so:so + 4] != b'IMPS':
            raise ValueError('sample header signature')
        flg = d[so + 0x12]
        length, lb, le, c5, _, _, ptr = struct.unpack_from('<7I', d, so + 0x30)
        if flg & 0x10 and not (lb < le <= length):
            raise ValueError('loop outside sample')
        if ptr + length * (2 if flg & 0x02 else 1) > len(d):
            raise ValueError('sample data beyond end of file')
        total_smp += length
    return dict(orders=len(orders) - 1, patterns=patnum, samples=smpnum, instruments=insnum,
                speed=speed, tempo=tempo, linear=bool(flags & 8), channels_used=sorted(used),
                rows=sum(pat_rows[o] for o in orders if o < 254), bytes=len(d))
