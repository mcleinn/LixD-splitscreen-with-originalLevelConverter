"""Level conversion, input side: the level records, the graphics sets and the
music rule of the Amiga games, read from the files on your disks.

Record layout: 2048 bytes per level, four per LevelNNN file, the same layout as
the DOS games' .LVL files. Graphics: `leveldata` has one 1424-byte record per
graphics set (palette, 16 object records, 64 terrain records); GroundN and
ObjectsN hold the planar pictures that these records point into.

Standard library only. Format knowledge, no game data.
"""
import hashlib
import re
import struct

from . import amiga, imploder
from .util import ImportError_

SOURCES = ('lemmings', 'ohno', 'xmas1991', 'xmas1992')
SHORT = {'lemmings': 'lem', 'ohno': 'ohno', 'xmas1991': 'x91', 'xmas1992': 'x92'}

# SHA-1 over the level and graphics files (see data_hash) of the releases that
# the conversion rules were made and checked for. Identification only.
KNOWN = {
    'lemmings': '50a517812a4043d365d0619aa50555e94dd7b757',
    'ohno': 'b719a704953807359e8cae550aa319dd207d0455',
    'xmas1991': '6252fdb928f7bc799f8493a167571d0418255114',
    'xmas1992': 'ec63f143fc3ab238993cc5b9f10cbeed3b18ca6e',
}

# Load addresses that the pointers in `leveldata` refer to (objects, terrain):
# the full games store absolute addresses, the Christmas demos file offsets.
POINTER_BASE = {'lemmings': (0x5caf0, 0x75578), 'ohno': (0x5caf0, 0x75578),
                'xmas1991': (0, 0), 'xmas1992': (0, 0)}
LEVEL_FILES = {'lemmings': 25, 'ohno': 28, 'xmas1991': 1, 'xmas1992': 1}
TWO_PLAYER_SLOTS = {'lemmings': range(80, 100), 'ohno': range(100, 110)}
_HASHED = re.compile(r'^(level\d+|oddtable|leveldata|ground\d|objects\d|special\d)$')


def _w(b, o):
    return struct.unpack_from('>H', b, o)[0]


def _l(b, o):
    return struct.unpack_from('>I', b, o)[0]


class GameFiles:
    """The files of one game from its disks: case-insensitive, unpacked on demand."""

    def __init__(self, src, files):
        self.src = src
        self.raw = {}
        for name, data in files.items():
            self.raw.setdefault(name.lower(), data)
        self._unpacked = {}

    def has(self, name):
        return name.lower() in self.raw

    def get(self, name, unpack=True):
        key = name.lower()
        if key not in self.raw:
            raise ImportError_('file %s is missing' % name)
        if not unpack:
            return self.raw[key]
        if key not in self._unpacked:
            u = amiga.depack(self.raw[key])
            self._unpacked[key] = u if u is not None else self.raw[key]
        return self._unpacked[key]

    def data_hash(self):
        h = hashlib.sha1()
        for key in sorted(k for k in self.raw if _HASHED.match(k)):
            d = self.get(key, unpack=key != 'oddtable')
            h.update(key.encode() + b'\0' + struct.pack('>I', len(d)) + d)
        return h.hexdigest()

    def records(self):
        """The level records of the LevelNNN files, in slot order."""
        out = []
        for n in range(LEVEL_FILES[self.src]):
            d = self.get('Level%03d' % n)
            if len(d) % 2048:
                raise ImportError_('Level%03d has an unexpected size %d' % (n, len(d)))
            out += split_records(d)
        return out


def identify(gf):
    """(ok, message) for the level conversion of one game."""
    missing = [n for n in ['Level%03d' % i for i in range(LEVEL_FILES[gf.src])] + ['leveldata']
               if not gf.has(n)]
    if gf.src == 'lemmings' and not gf.has('oddtable'):
        missing.append('oddtable')
    if missing:
        return False, 'files missing (%s); pass all disks of the game' % ', '.join(missing[:4])
    h = gf.data_hash()
    if h != KNOWN[gf.src]:
        return False, 'unknown version of the level files (SHA-1 %s)' % h
    return True, 'identified by the SHA-1 of its level and graphics files'


class Record:
    """One 2048-byte level record, decoded."""

    def __init__(self, r):
        if len(r) != 2048:
            raise ImportError_('level record of %d bytes' % len(r))
        self.raw = r
        self.rr, self.lem, self.save = struct.unpack_from('>3H', r, 0)
        self.seconds_byte = r[6]
        self.minutes = r[7]
        self.skills = list(struct.unpack_from('>8H', r, 8))
        self.startx, self.gfx = struct.unpack_from('>HH', r, 0x18)
        self.xgfx = r[0x1d]
        self.superlem, = struct.unpack_from('>H', r, 0x1e)
        self.title_raw = r[0x7e0:0x800].decode('latin1')
        self.objects = []
        for i in range(32):
            b = r[0x20 + 8 * i:0x28 + 8 * i]
            if b == b'\0' * 8:
                continue
            x, y, oid, mod, disp = struct.unpack('>hhHBB', b)
            self.objects.append(dict(entry=i, x=x - 16, y=y, id=oid, mod=mod, disp=disp))
        self.terrain = []
        for i in range(400):
            b = r[0x120 + 4 * i:0x124 + 4 * i]
            if b == b'\xff\xff\xff\xff':
                continue
            y9 = b[2] << 1 | b[3] >> 7
            if y9 >= 256:
                y9 -= 512
            self.terrain.append(dict(entry=i, noow=bool(b[0] & 0x80), flip=bool(b[0] & 0x40),
                                     erase=bool(b[0] & 0x20), x=((b[0] & 15) << 8 | b[1]) - 16,
                                     y=y9 - 4, piece=b[3] & 0x3f))
        self.steel = []
        for i in range(32):
            b = r[0x760 + 4 * i:0x764 + 4 * i]
            if b == b'\0\0\0\0':
                continue
            sx = b[0] << 1 | b[1] >> 7
            sy = b[1] & 0x7f
            self.steel.append(dict(entry=i, x=sx * 4 - 16, y=sy * 4,
                                   w=((b[2] >> 4) + 1) * 4, h=((b[2] & 15) + 1) * 4))

    @property
    def title(self):
        return self.title_raw.strip(' ')

    def empty(self):
        return not self.title and not self.objects and not self.terrain


def split_records(d):
    return [d[i:i + 2048] for i in range(0, len(d) - 2047, 2048)]


class LevelIn:
    """A level to convert: source, identity, record."""

    def __init__(self, src, ident, label, rec, kind, slot, origin):
        self.src = src
        self.ident = ident        # file name prefix like 'lem-s080'
        self.label = label        # readable id like 'slot 80'
        self.rec = rec
        self.kind = kind          # '1p', '2p', 'picture'
        self.slot = slot
        self.origin = origin      # 'amiga', 'amiga-odd', 'dos'


def read_levels(gf, opts, notes, dos_records=None):
    """All convertible levels of a game. dos_records: 2048-byte records of the
    DOS demo of the same Christmas demo, or None."""
    src = gf.src
    out = []
    if src in ('lemmings', 'ohno'):
        recs = gf.records()
        twop = TWO_PLAYER_SLOTS[src]
        pre = SHORT[src]
        for slot, r in enumerate(recs):
            rec = Record(r)
            if rec.empty():
                notes.append('%s slot %d: empty placeholder record, skipped' % (src, slot))
                continue
            kind = '2p' if slot in twop else ('picture' if rec.xgfx else '1p')
            out.append(LevelIn(src, '%s-s%03d' % (pre, slot), 'slot %d' % slot, rec, kind, slot, 'amiga'))
        if src == 'lemmings':
            od = gf.get('oddtable', unpack=False)
            for i in range(len(od) // 56):
                e = od[i * 56:(i + 1) * 56]
                title = e[0x18:0x38].decode('latin1')
                if title.strip().startswith('This is a non-used'):
                    notes.append('lemmings odd record %d: marked unused in its title, skipped' % i)
                    continue
                base = bytearray(recs[i])
                base[0:0x18] = e[0:0x18]
                base[0x7e0:0x800] = e[0x18:0x38]
                rec = Record(bytes(base))
                kind = 'picture' if rec.xgfx else '1p'
                out.append(LevelIn(src, 'lem-o%03d' % i, 'odd %d (layout of slot %d)' % (i, i), rec, kind, i,
                                   'amiga-odd'))
        return out
    short = SHORT[src]
    amiga_recs = gf.records()
    for k, r in enumerate(amiga_recs):
        out.append(LevelIn(src, '%s-a%d' % (short, k + 1), 'Amiga record %d' % (k + 1), Record(r), '1p', k + 1,
                           'amiga'))
    for k, r in enumerate(dos_records or []):
        dup = [j for j, a in enumerate(amiga_recs) if a == r]
        if dup and opts.xmas_dos == 'dedupe':
            notes.append('%s DOS record %d: byte-identical to Amiga record %d, skipped' % (src, k + 1, dup[0] + 1))
            continue
        out.append(LevelIn(src, '%s-d%d' % (short, k + 1), 'DOS record %d' % (k + 1), Record(r), '1p', k + 1, 'dos'))
    return out


# --- graphics sets -------------------------------------------------------------

def _planes_to_rows(strip, w, h, plane_list):
    """Contiguous planes (each w*h/8 bytes, rows MSB first) -> rows of pixel values."""
    size = w * h // 8
    bpr = w // 8
    rows = []
    for y in range(h):
        row = bytearray(w)
        for bitno, p in enumerate(plane_list):
            base = p * size + y * bpr
            for xb in range(bpr):
                v = strip[base + xb]
                if not v:
                    continue
                for k in range(8):
                    if v & (0x80 >> k):
                        row[8 * xb + k] |= 1 << bitno
        rows.append(bytes(row))
    return rows


class GfxSet:
    """leveldata set record plus the decoded terrain and object pictures of one set."""

    def __init__(self, gf, n, warnings=None):
        self.src = gf.src
        self.n = n
        m = gf.get('leveldata')[n * 1424:(n + 1) * 1424]
        if len(m) != 1424:
            raise ImportError_('leveldata has no record for graphics set %d' % n)
        self.palette = []
        for i in range(16):
            c = _w(m, 2 * i)
            self.palette.append((((c >> 8) & 15) * 17, ((c >> 4) & 15) * 17, (c & 15) * 17))
        self.objrec = {}
        for i in range(16):
            w = struct.unpack_from('>17H', m, 112 + 34 * i)
            if w[3] and w[4]:
                self.objrec[i] = dict(anim=w[0], start=w[1], frames=w[2], w=w[3], h=w[4],
                                      tx=w[8], ty=w[9], tw=w[10], th=w[11], effect=w[12])
        self.terrec = {}
        for i in range(64):
            w, h = struct.unpack_from('>HH', m, 656 + 12 * i)
            if w and h and w != 0xffff:
                self.terrec[i] = (w, h)
        self._m = m
        self._gf = gf
        self._warn = warnings if warnings is not None else []
        self._raw = {}
        self._cache = {}

    def _file(self, objects):
        name = ('Objects%d' if objects else 'Ground%d') % (self.n + 1)
        if name not in self._raw:
            self._raw[name] = self._gf.get(name) if self._gf.has(name) else None
        return self._raw[name]

    def _decode(self, kind, i):
        objects = kind == 'object'
        base = POINTER_BASE[self.src][0 if objects else 1]
        m = self._m
        if objects:
            if i >= 16:
                return None
            r = m[112 + 34 * i:112 + 34 * (i + 1)]
            w, h, frames, ptr = _w(r, 6), _w(r, 8), _w(r, 4), _l(r, 26)
        else:
            if i >= 64:
                return None
            r = m[656 + 12 * i:656 + 12 * (i + 1)]
            w, h, frames, ptr = _w(r, 0), _w(r, 2), 1, _l(r, 4)
        size = w * h // 8
        used = _w(r, 10) == size * 5 if objects else _l(r, 8) == ptr + 3 * size
        if w == 0 or h == 0 or (ptr == 0 and not (base == 0 and used)):
            return None
        raw = self._file(objects)
        if raw is None:
            return None
        planes = 5 if objects else 4
        if ptr < base or ptr - base + size * planes * frames > len(raw) or not used or w % 8:
            self._warn.append('set %d %s %d: picture outside its file, skipped' % (self.n, kind, i))
            return None
        start = ptr - base
        chunk = raw[start:start + size * planes * frames]
        strip = bytearray()
        for plane in range(planes):
            for f in range(frames):
                fr = chunk[f * size * planes:(f + 1) * size * planes]
                strip += fr[plane * size:(plane + 1) * size]
        hh = h * frames
        rows = _planes_to_rows(strip, w, hh, [0, 1, 2, 3])
        masks = _planes_to_rows(strip, w, hh, [planes - 1])
        return (w, hh, rows, masks, list(self.palette))

    def image(self, kind, i):
        """(w, h, index rows, mask rows, palette) of terrain/object i, or None if absent."""
        key = (kind, i)
        if key not in self._cache:
            self._cache[key] = self._decode(kind, i)
        return self._cache[key]


class Picture:
    """A palettised picture: w, h, palette [(r, g, b)], rows of indices."""

    def __init__(self, w, h, palette, rows):
        self.w, self.h, self.palette, self.rows = w, h, palette, rows


def load_special(gf, k):
    """Pre-drawn special picture k (0-3) of Lemmings, from file specialK."""
    w, h, pal, rows = amiga.find_ilbm(gf.get('special%d' % k))
    planes = 1
    while (1 << planes) < max(2, len(pal)):
        planes += 1
    deepest = max(max(r) for r in rows) if rows else 0
    while (1 << planes) <= deepest:
        planes += 1
    pal = (list(pal) + [(0, 0, 0)] * (1 << planes))[:1 << planes]
    return Picture(w, h, pal, [bytes(r) for r in rows])


# --- which tune each level plays (the $MUSIC line) --------------------------------

ORDER_OFFSET = 0x1BD0
TUNE_FOLDER = {'lemmings': 'orig-lemmings', 'ohno': 'orig-ohno', 'xmas1991': 'orig-xmas', 'xmas1992': 'orig-xmas'}
RATINGS = {'lemmings': (30, ('Fun', 'Tricky', 'Taxing', 'Mayhem'), 20),
           'ohno': (20, ('Tame', 'Crazy', 'Wild', 'Wicked', 'Havoc'), 10),
           'xmas1991': (4, ('Xmas91',), 0), 'xmas1992': (4, ('Xmas92',), 0)}


class Tune:
    def __init__(self, name, folder, where, k, rule):
        self.name = name
        self.music = '%s/%s' % (folder, name)
        self.where = where
        self.k = k
        self.rule = rule


def _find_all(data, pat):
    out, p = [], data.find(pat)
    while p >= 0:
        out.append(p)
        p = data.find(pat, p + 1)
    return out


def game_code(gf):
    """The game's main program: `Code` (Lemmings, Oh No!), or the code hunk of
    the Christmas demos' crunched executable."""
    if gf.src in ('lemmings', 'ohno'):
        return gf.get('Code')
    if not gf.has('demo'):
        raise ImportError_('no `demo\' program on the disk')
    hunks = imploder.unpack_executable(gf.get('demo', unpack=False))
    if len(hunks) < 3:
        raise ImportError_('unexpected layout of the `demo\' program')
    return hunks[2]


def read_code(c):
    """From the music routine and the level loader in the game code:
    dict(var, table1, modulus, order, lsr1).

    Music routine:  move.w V(a5),d0 ; ext.l d0 ; lea TABLE1,a0 ; move.w SPECIAL,d1 ;
      beq.s ; subq.w #1,d1 ; move.w d1,d0 ; lea $1dc(a0),a0 ; divu.w #N,d0 (or moveq #0,d0) ;
      swap d0 ; mulu.w #$1c,d0  ->  tune = table1[k mod N], or table2[s-1] for special set s.
    Level loader:   move.w V(a5),d0 ; tst.b TWO(a5) ; beq.s ; addi.w #$a0,d0 ; lea ORDER,a0 ;
      add.w d0,d0 ; move.w (a0,d0.w),d0 ; subq.w #1,d0 ; [lsr.w #1,d0 in Lemmings]."""
    music = None
    for p in _find_all(c, bytes.fromhex('4840c0fc001c')):
        if c[p - 8:p - 4] == bytes.fromhex('41e801dc') and c[p - 4:p - 2] == bytes.fromhex('80fc'):
            mod, start = _w(c, p - 2), p - 8
        elif c[p - 6:p - 2] == bytes.fromhex('41e801dc') and c[p - 2:p] == bytes.fromhex('7000'):
            mod, start = 1, p - 6
        else:
            continue
        q = start - 26
        if c[q:q + 2] == bytes.fromhex('302d') and c[q + 4:q + 8] == bytes.fromhex('48c041f9'):
            music = dict(var=_w(c, q + 2), table1=_l(c, q + 8), modulus=mod)
            break
    if music is None:
        raise ImportError_('music routine not found in the game code')
    loader = None
    for p in _find_all(c, bytes.fromhex('064000a041f9')):
        if c[p + 10:p + 18] == bytes.fromhex('d040303000005340') and c[p - 12:p - 10] == bytes.fromhex('302d'):
            loader = dict(var=_w(c, p - 10), order=_l(c, p + 6))
            break
    if loader is None:
        raise ImportError_('level loader not found in the game code')
    if loader['var'] != music['var']:
        raise ImportError_('music routine and level loader use different level variables')
    lsr1 = False
    for p in _find_all(c, bytes.fromhex('d04041f9') + struct.pack('>I', loader['order'])):
        lsr1 = lsr1 or c[p + 8:p + 16] == bytes.fromhex('303000005340e248')
    return dict(music, order=loader['order'], lsr1=lsr1)


def _table_names(ld, offset, count):
    return [ld[offset + 28 * i:offset + 28 * i + 12].split(b'\0')[0].decode('latin1') for i in range(count)]


def tunes(gf):
    """{level ident: Tune} from the game code and leveldata. Levels that the
    game's play order does not reach are absent."""
    src = gf.src
    ld = gf.get('leveldata')
    code = read_code(game_code(gf))
    load = code['order'] - ORDER_OFFSET
    t1 = code['table1'] - load
    if not 0 < t1 < len(ld):
        raise ImportError_('tune table outside leveldata')
    n = code['modulus']
    names1 = _table_names(ld, t1, n)
    names2 = _table_names(ld, t1 + 0x1DC, 4) if t1 + 0x1DC + 4 * 28 <= len(ld) else []
    per, ratings, two = RATINGS[src]
    recs = gf.records()
    out = {}
    for k in range(per * len(ratings) + two):
        is2p = k >= per * len(ratings)
        idx = k - per * len(ratings) if is2p else k
        v = _w(ld, ORDER_OFFSET + 2 * (idx + (0xA0 if is2p else 0)))
        if v == 0:
            continue
        if code['lsr1']:
            slot, odd = (v - 1) >> 1, (v - 1) & 1
        else:
            slot, odd = v - 1, 0
        if slot >= len(recs):
            continue
        if src == 'lemmings':
            ident = ('lem-o%03d' if odd else 'lem-s%03d') % slot
        elif src == 'ohno':
            ident = 'ohno-s%03d' % slot
        else:
            ident = '%s-a%d' % (SHORT[src], slot + 1)
        special = _w(recs[slot], 0x1C)
        where = '2P %d' % (idx + 1) if is2p else '%s %d' % (ratings[idx // per], idx % per + 1)
        if 1 <= special <= 4:
            if len(names2) < special:
                continue
            name, rule = names2[special - 1], 'special set %d -> table 2 entry %d' % (special, special - 1)
        else:
            name, rule = names1[idx % n], 'play index %d mod %d -> table 1 entry %d' % (idx, n, idx % n)
        if not name:
            continue
        out[ident] = Tune(name, TUNE_FOLDER[src], where, idx, rule)
    return out
