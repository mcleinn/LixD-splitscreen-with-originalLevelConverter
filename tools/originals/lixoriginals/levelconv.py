"""Level conversion, rules: an original level record -> Lix level text, tiles
and gadgets. All numbers here are format knowledge; every picture and every
level is read from your own files at run time.

Standard library only.
"""
import math
import re
import struct
import zlib

from . import levelsrc

BUILT = '2026-12-13 00:00:00'     # date of the mapping rules; constant for byte-identical output
RULES_VERSION = 'rules of 2026-12-13'
GRID = bytes((255, 1, 128, 255))   # frame grid colour, cannot occur in a 12-bit Amiga palette
TRANSPARENT = b'\0\0\0\0'

EFFECT_NAMES = {0: 'none', 1: 'exit', 4: 'trap', 5: 'water', 6: 'fire', 7: 'one-way left', 8: 'one-way right'}


# --- images ----------------------------------------------------------------------

def png_bytes(w, h, rows):
    """Encode RGBA rows into a PNG. Deterministic: no time chunk, fixed filter 0, zlib level 9."""
    raw = bytearray()
    for r in rows:
        if len(r) != 4 * w:
            raise ValueError('row length %d != %d' % (len(r), 4 * w))
        raw.append(0)
        raw += r

    def chunk(t, data):
        c = struct.pack('>I', len(data)) + t + data
        return c + struct.pack('>I', zlib.crc32(t + data) & 0xffffffff)

    return (b'\x89PNG\r\n\x1a\n'
            + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(bytes(raw), 9))
            + chunk(b'IEND', b''))


def scale2_row(row):
    """Duplicate every RGBA pixel horizontally."""
    n = len(row) // 4
    out = bytearray(8 * n)
    for k in range(4):
        ch = row[k::4]
        out[k::8] = ch
        out[4 + k::8] = ch
    return bytes(out)


# --- reference renderer: the original terrain semantics at lo-res -------------

_RUN = re.compile(rb'[^\x00]+')


def opaque_runs(alpha):
    """alpha: bytes of alpha values. Returns [(x0, x1)] of non-zero runs."""
    return [m.span() for m in _RUN.finditer(alpha)]


class Piece:
    """A lo-res piece: rows of colour ids (0 = air)."""

    def __init__(self, w, h, rows):
        self.w, self.h, self.rows = w, h, rows
        self.runs = [opaque_runs(r) for r in rows]


def piece_from_gfx(img, id_of_index):
    """img = (w, h, index rows, mask rows, palette). id_of_index(i) -> colour id (> 0)."""
    w, h, rows, masks, pal = img
    out = []
    for r, m in zip(rows, masks):
        out.append(bytes(id_of_index(r[x]) if m[x] else 0 for x in range(w)))
    return Piece(w, h, out)


class ReferenceRenderer:
    def __init__(self, width, height=160):
        self.W, self.H = width, height
        self.can = [bytearray(width) for _ in range(height)]

    def draw(self, piece, x, y, flip=False, erase=False, noow=False):
        W = self.W
        for yy in range(piece.h):
            cy = y + yy
            if not 0 <= cy < self.H:
                continue
            sy = piece.h - 1 - yy if flip else yy
            src = piece.rows[sy]
            line = self.can[cy]
            for (a, b) in piece.runs[sy]:
                x0, x1 = x + a, x + b
                if x1 <= 0 or x0 >= W:
                    continue
                if x0 < 0:
                    a -= x0
                    x0 = 0
                if x1 > W:
                    b -= x1 - W
                    x1 = W
                if erase:
                    line[x0:x1] = bytes(x1 - x0)
                elif noow:
                    for k in range(x1 - x0):
                        if not line[x0 + k]:
                            line[x0 + k] = src[a + k]
                else:
                    line[x0:x1] = src[a:b]


# --- options ---------------------------------------------------------------------

class Options:
    """Every choice of the conversion, with its default. The D numbers appear
    in the conversion reports."""
    physics = 'lix'               # D1 (only Lix physics exists; 1P marked approximate)
    overtime = '60'               # D2: '60', 'from-minutes', or an integer > 0
    bomber = 'imploder'           # D3: imploder | exploder2
    count2p = 'original'          # D4: original (40, carry-over to 80) | level (lem, carry-over to 80) | total | per-player
    interval2p = None             # D5: double | same; None = double with total, same with per-player
    hatches2p = 'original'        # D6: original | cross | same-side | list
    release2p = 'turns'           # D21: turns | shared-only | simultaneous
    facing2p = 'original'         # D22: original | right
    nuke2p = 'all'                # D23: all (#NUKE_NEEDS_ALL 1) | lix (Lix's own nuke)
    goals2p = 'green-first'       # D7: green-first | blue-first
    flags2p = 'keep'              # D8: keep | drop
    deco = 'inert-gadget'         # D9: inert-gadget | drop
    oneway = 'drop'               # D10: drop | overlay
    width = 1600                  # D11: 1600 | 1584
    erasenoow = 'erase-wins'      # D12: erase-wins | no-op
    high_entries = 'keep'         # D13: keep | neolemmix
    background = 'palette'        # D14: palette | black
    backtick = 'apostrophe'       # D15: apostrophe | keep
    sources = list(levelsrc.SOURCES)  # D16
    only2p = False                # D16 --2p-only
    xmas_dos = 'dedupe'           # D17: dedupe | all
    special = 'picture'           # D18: picture | skip
    fire_th1 = 'accept'           # D19: accept | as-water
    hatch_spawn = 'l1'            # D20: l1 | lix-default
    author = 'DMA Design (local conversion)'
    crop_terrain = True           # crop tiles to their opaque box: avoids a shift of Lix's tile groups
    music = 'on'                  # on: $MUSIC orig-<game>/<tune> where the original's tune is known (levelsrc.tunes)

    def interval_mode(self, turns=None):
        """turns: whether the level gets #SPAWN_IN_TURNS 1; None = as the default under D21."""
        if self.interval2p:
            return self.interval2p
        if turns is None:
            turns = self.release2p == 'turns'
        if turns:
            return 'same'   # one lemming per interval in total, as the original (Code $255C)
        return 'same' if self.count2p in ('per-player', 'level') else 'double'

    def describe(self):
        return [('D1 physics', self.physics), ('D2 overtime', self.overtime), ('D3 bomber', self.bomber),
                ('D4 2P count', self.count2p),
                ('D5 2P interval', self.interval2p or 'auto (same with turns, %s without)' % self.interval_mode(False)),
                ('D6 2P hatches', self.hatches2p), ('D7 goal order', self.goals2p), ('D8 2P flags', self.flags2p),
                ('D9 decorations', self.deco), ('D10 one-way walls', self.oneway), ('D11 width', self.width),
                ('D12 erase+noow', self.erasenoow), ('D13 entries 16-31', self.high_entries),
                ('D14 background', self.background), ('D15 back-tick', self.backtick),
                ('D16 sources', ','.join(self.sources) + (' (2P only)' if self.only2p else '')),
                ('D17 Xmas DOS', self.xmas_dos), ('D18 special', self.special), ('D19 fire th=1', self.fire_th1),
                ('D20 hatch spawn', self.hatch_spawn), ('D21 2P release', self.release2p),
                ('D22 2P facing', self.facing2p), ('D23 2P nuke', self.nuke2p), ('crop terrain tiles', self.crop_terrain),
                ('music', self.music),
                ('author', self.author)]


def slugify(title):
    s = re.sub(r'[^a-z0-9]+', '-', title.lower()).strip('-')
    return s[:40].strip('-') or 'untitled'


def spawn_interval(rr):
    rr = min(99, max(1, rr))
    return 53 - rr // 2


# ---------------------------------------------------------------------------------------------
# Tiles

def rgba_rows_of(img, frame=0, frames=1):
    """Object/terrain image (w, h_total, index rows, mask rows, palette) -> RGBA rows of one frame, lo-res."""
    w, htot, rows, masks, pal = img
    h = htot // frames
    lut = [bytes((c[0], c[1], c[2], 255)) for c in pal] + [GRID] * (256 - len(pal))
    out = []
    for y in range(frame * h, (frame + 1) * h):
        r, m = rows[y], masks[y]
        out.append(b''.join([lut[r[x]] if m[x] else TRANSPARENT for x in range(w)]))
    return out


def scale2(rows):
    out = []
    for r in rows:
        s = scale2_row(r)
        out.append(s)
        out.append(s)
    return out


def grid_png(frames_rows, w, h, cols, nrows, layout):
    """layout: dict (fx, fy) -> index into frames_rows, missing cells are non-existent frames."""
    W = cols * (w + 1) + 1
    H = nrows * (h + 1) + 1
    can = [bytearray(GRID * W) for _ in range(H)]
    for (fx, fy), k in layout.items():
        fr = frames_rows[k]
        for yy in range(h):
            y = fy * (h + 1) + 1 + yy
            x = fx * (w + 1) + 1
            can[y][4 * x:4 * (x + w)] = fr[yy]
    return png_bytes(W, H, [bytes(r) for r in can])


class SetTiles:
    """Tiles and gadgets of one source set, produced on demand."""

    def __init__(self, gset, src, opts):
        self.g = gset
        self.src = src
        self.opts = opts
        self.base = 'orig/%s/set%d' % (src, gset.n)
        self.files = {}         # images-relative path -> bytes
        self.crop = {}          # terrain tile name -> (left, top, bottom, full height), lo-res
        self.info = {}          # tile name -> description

    def terrain(self, pid):
        name = '%s/terrain_%02d' % (self.base, pid)
        if name not in self.info:
            img = self.g.image('terrain', pid)
            if img is None:
                return None
            lo = rgba_rows_of(img)
            box = None
            if self.opts.crop_terrain:
                ys = [y for y, m in enumerate(img[3]) if any(m)]
                if ys:
                    xs = [x for x in range(img[0]) if any(m[x] for m in img[3])]
                    box = (xs[0], ys[0], xs[-1] + 1, ys[-1] + 1)
            if box is None:
                box = (0, 0, img[0], img[1])
            l, t, r, b = box
            lo = [row[4 * l:4 * r] for row in lo[t:b]]
            self.files[name + '.png'] = png_bytes(2 * (r - l), 2 * (b - t), scale2(lo))
            self.info[name] = 'terrain %d' % pid
            self.crop[name] = (l, t, b, img[1])
        return name

    def terrain_pos(self, name, x, y, flip):
        """Lo-res position of the (cropped) tile for a piece at x, y. A vertical flip mirrors the
        opaque rows t..b-1 of the full box h to h-b..h-t-1."""
        l, t, b, h = self.crop[name]
        return x + l, y + (h - b if flip else t)

    def gadget(self, oid, kind):
        """kind: H G T W F or 'deco'. Returns tile name or None."""
        rec = self.g.objrec.get(oid)
        img = self.g.image('object', oid)
        if rec is None or img is None:
            return None
        pre = 'W' if kind == 'deco' else kind
        stem = ('deco_%02d' if kind == 'deco' else 'object_%02d') % oid
        name = '%s/%s.%s' % (self.base, stem, pre)
        if name in self.info:
            return name
        n = rec['frames']
        w, h = 2 * rec['w'], 2 * rec['h']
        frames = [scale2(rgba_rows_of(img, f, n)) for f in range(n)]
        if kind == 'T' and n >= 2:
            cols = n - 1
            layout = {(0, 0): 0}
            for k in range(1, n):
                layout[(k - 1, 1)] = k
            png = grid_png(frames, w, h, cols, 2, layout)
        elif n == 1:
            png = png_bytes(w, h, frames[0])
        else:
            start = rec['start'] % n
            layout = {(k, 0): (start + k) % n for k in range(n)}
            png = grid_png(frames, w, h, n, 1, layout)
        self.files[name + '.png'] = png
        self.files[name + '.txt'] = self.sidecar(rec, kind).encode('ascii')
        self.info[name] = '%s object %d' % (kind, oid)
        return name

    def sidecar(self, rec, kind):
        tx, ty, tw, th = rec['tx'], rec['ty'], rec['tw'], rec['th']
        L = []
        if kind == 'H':
            if self.opts.hatch_spawn == 'l1':
                L += ['#TRIGGER_AREA_POSITION_ABSOLUTE_X 48', '#TRIGGER_AREA_POSITION_ABSOLUTE_Y 24']
            L += ['#HATCH_OPENING_FRAME 1']
        elif kind == 'deco':
            L += ['#TRIGGER_AREA_SIZE_X 0', '#TRIGGER_AREA_SIZE_Y 0']
        else:
            sy = 8 * th
            if kind == 'F':
                sy = max(0, 8 * th - 12)
            L += ['#TRIGGER_AREA_POSITION_ABSOLUTE_X %d' % (8 * tx),
                  '#TRIGGER_AREA_POSITION_ABSOLUTE_Y %d' % (8 * ty - 10),
                  '#TRIGGER_AREA_SIZE_X %d' % (8 * tw),
                  '#TRIGGER_AREA_SIZE_Y %d' % sy]
        return '\n'.join(L) + '\n'

    def ref_piece(self, pid):
        """lo-res Piece with colour ids = palette index + 1."""
        img = self.g.image('terrain', pid)
        return piece_from_gfx(img, lambda i: i + 1)


def id_lut_for_set(gset):
    return {i + 1: gset.palette[i] for i in range(16)}


# ---------------------------------------------------------------------------------------------
# Level conversion

class Converted:
    def __init__(self):
        self.text = ''
        self.files = {}          # images-relative files specific to this level (steel, overlays)
        self.report = []         # (category, message)
        self.counts = {}
        self.ref_rows = None     # reference render (lo-res colour ids)
        self.ref_lut = None
        self.folder = ''
        self.stem = ''
        self.spawn_in_turns = False
        self.title = ''


def find_flags(objs, gset):
    """2P flags: decorations of 16x16 with 14 frames. Returns {exit entry: (flag entry, colour)}."""
    flags = []
    for o in objs:
        rec = gset.objrec.get(o['id'])
        if rec and rec['effect'] == 0 and o['id'] != 1 and rec['w'] == 16 and rec['h'] == 16 and rec['frames'] == 14:
            flags.append(o)
    res = {}
    for e in objs:
        rec = gset.objrec.get(e['id'])
        if not rec or rec['effect'] != 1:
            continue
        best = None
        for f in flags:
            d = abs(f['x'] - e['x'] - 16) + abs(f['y'] - e['y'] + 24)
            if d < 40 and (best is None or d < best[0]):
                best = (d, f)
        if best:
            res[e['entry']] = (best[1]['entry'], 'green' if best[1]['id'] == 2 else 'blue')
    return res


def convert_level(L, gset, tiles, opts, special_tiles, title_seen):
    """L: levelsrc.LevelIn. tiles: SetTiles. Returns Converted."""
    rec = L.rec
    c = Converted()
    rep = c.report
    W = opts.width
    title = rec.title
    if opts.backtick == 'apostrophe':
        title = title.replace('`', "'")
    c.stem = '%s-%s' % (L.ident, slugify(title))
    if title in title_seen:
        rep.append(('title', 'title also used by %s; made unique' % title_seen[title]))
        title = '%s (%s)' % (title, c.stem)
    else:
        title_seen[title] = c.stem
    c.title = title
    two = L.kind == '2p'
    c.folder = ('network/2p/orig-%s' if two else 'single/orig-%s') % L.src

    # --- objects -> gadgets
    objs = list(rec.objects)
    n_in = len(objs)
    cnt = dict(objects_in=n_in, hatch=0, goal=0, trap=0, water=0, fire=0, deco=0, dropped_oneway=0,
               dropped_missing=0, dropped_high=0, dropped_flag=0, dropped_deco=0, hatch_copies=0)
    if opts.high_entries == 'neolemmix':
        keep = [o for o in objs if o['entry'] < 16 or o['id'] == 1]
        cnt['dropped_high'] = len(objs) - len(keep)
        if cnt['dropped_high']:
            rep.append(('objects', '%d objects in entries 16-31 dropped (D13 neolemmix)' % cnt['dropped_high']))
        objs = keep
    elif any(o['entry'] >= 16 for o in objs):
        rep.append(('objects', '%d objects in entries 16-31 kept (D13)' % sum(o['entry'] >= 16 for o in objs)))
    flags = find_flags(objs, gset) if two else {}
    flag_entries = {v[0] for v in flags.values()}
    blocks = {'H': [], 'G': [], 'T': [], 'W': [], 'F': []}
    oneways = []
    modnote = {0x00: 0, 0x40: 0, 0xC0: 0}
    for o in objs:
        r = gset.objrec.get(o['id'])
        if r is None:
            cnt['dropped_missing'] += 1
            rep.append(('objects', 'object id %d not defined in set %d, dropped' % (o['id'], gset.n)))
            continue
        eff = r['effect']
        pos = (2 * o['x'], 2 * o['y'])
        if o['id'] == 1 or r['anim'] == 3:
            kind = 'H'
        elif eff == 1:
            kind = 'G'
        elif eff == 4 and r['anim'] == 1 and r['frames'] >= 2:
            kind = 'T'
        elif eff == 5:
            kind = 'W'
        elif eff == 6:
            kind = 'F'
            if r['th'] == 1:
                if opts.fire_th1 == 'as-water':
                    kind = 'W'
                    rep.append(('approx', 'fire object %d (trigger height 1) written as water (D19 as-water)' % o['id']))
                else:
                    rep.append(('approx', 'fire object %d: trigger 2 lo-res px deeper than original (D19)' % o['id']))
        elif eff in (7, 8):
            cnt['dropped_oneway'] += 1
            oneways.append(o)
            continue
        else:
            kind = 'deco'
            if eff != 0:
                rep.append(('objects', 'object id %d has unknown effect %d, kept as decoration' % (o['id'], eff)))
        if o['mod'] in modnote and o['mod'] != 0x80 and kind != 'H':
            modnote[o['mod']] += 1
        if kind == 'deco':
            if two and o['entry'] in flag_entries and opts.flags2p == 'drop':
                cnt['dropped_flag'] += 1
                continue
            if opts.deco == 'drop':
                cnt['dropped_deco'] += 1
                continue
        name = tiles.gadget(o['id'], kind)
        if name is None:
            cnt['dropped_missing'] += 1
            rep.append(('objects', 'object id %d image missing, dropped' % o['id']))
            continue
        blk = 'W' if kind == 'deco' else kind
        blocks[blk].append(dict(o=o, name=name, pos=pos, w=r['w'], kind=kind))
        cnt[{'H': 'hatch', 'G': 'goal', 'T': 'trap', 'W': 'water', 'F': 'fire', 'deco': 'deco'}[kind]] += 1
    if modnote[0x00]:
        rep.append(('approx', '%d objects drawn in front of terrain in the original; Lix draws all gadgets behind '
                              'terrain' % modnote[0x00]))
    if modnote[0x40] + modnote[0xC0]:
        rep.append(('approx', '%d objects drawn only over terrain in the original; drawn behind terrain' %
                    (modnote[0x40] + modnote[0xC0])))
    if oneways:
        rep.append(('approx', '%d one-way wall object(s) have no Lix equivalent: %s (D10)' % (
            len(oneways), 'dropped' if opts.oneway == 'drop' else 'drawn as visual overlay only')))

    # --- 2P ownership
    turns = False
    if two:
        goals = blocks['G']
        goal0_green = None    # whether slot 0 (Local Battle's green team) is the original's green player; None = unknown
        if len(goals) == 2:
            col = [flags.get(g['o']['entry'], (None, None))[1] for g in goals]
            if sorted(col, key=str) == ['blue', 'green']:
                green_first = goals if col[0] == 'green' else goals[::-1]
                blocks['G'] = green_first if opts.goals2p == 'green-first' else green_first[::-1]
                goal0_green = opts.goals2p == 'green-first'
                rep.append(('2p', 'goal 0 (slot 0, in Local Battle the green team in the right view) = %s-flag exit at x %d; goal 1 (slot 1, blue, left view) = %s-flag exit at x %d' % (
                    'green' if opts.goals2p == 'green-first' else 'blue', blocks['G'][0]['o']['x'],
                    'blue' if opts.goals2p == 'green-first' else 'green', blocks['G'][1]['o']['x'])))
            else:
                rep.append(('warning', 'flags at the exits not identified (%s); record order kept' % col))
        else:
            rep.append(('warning', '%d exits in a 2P level' % len(goals)))
        hs = blocks['H']
        if len(hs) == 1:
            rep.append(('2p', 'one hatch at x %d, shared by both players' % hs[0]['o']['x']))
        elif len(hs) == 2 and len(blocks['G']) == 2:
            def cx(b):
                return b['o']['x'] + b['w'] / 2
            e1, e2 = cx(blocks['G'][0]), cx(blocks['G'][1])
            keep = abs(cx(hs[0]) - e1) + abs(cx(hs[1]) - e2)
            swap = abs(cx(hs[1]) - e1) + abs(cx(hs[0]) - e2)
            if opts.hatches2p == 'original':
                # Code $255C: green's lemmings come from the first entrance of the record, blue's from the second
                if goal0_green is False:
                    blocks['H'] = hs[::-1]
                rule = 'original: green player gets the first entrance of the record' if goal0_green is not None \
                    else 'original, but exit colours unknown: record order'
                if goal0_green is not None and (blocks['H'][0] is hs[1]) != (swap > keep):
                    rule += '; differs from the former default cross'
            else:
                if opts.hatches2p == 'cross' and swap > keep or opts.hatches2p == 'same-side' and swap < keep:
                    blocks['H'] = hs[::-1]
                rule = opts.hatches2p if keep != swap or opts.hatches2p == 'list' else 'tie, record order'
            rep.append(('2p', 'hatch 0 (slot 0) at x %d, hatch 1 (slot 1) at x %d (D6 %s)' % (
                blocks['H'][0]['o']['x'], blocks['H'][1]['o']['x'], rule)))
        # D22: the original's green lemmings start facing left, blue ones right (Code $255C)
        if opts.facing2p == 'original' and goal0_green is not None and len(blocks['H']) in (1, 2):
            gi = 0 if goal0_green else 1
            if len(blocks['H']) == 1:
                h = blocks['H'][0]
                blocks['H'] = [dict(h), dict(h)]
                cnt['hatch_copies'] = 1
                rep.append(('2p', 'hatch copied onto itself, so that each player has an own hatch with an own '
                                  'direction (D22 original)'))
            blocks['H'][gi]['rot'] = True
            rep.append(('2p', 'slot %d (the original\'s green) spawns facing left from hatch %d, slot %d (blue) facing right from '
                              'hatch %d, as in the original (D22 original)' % (gi, gi, 1 - gi, 1 - gi)))
        # D21: the original releases one lemming per interval in total, alternately green and blue (Code $255C)
        turns = opts.release2p == 'turns' or opts.release2p == 'shared-only' and len(hs) == 1
        if turns:
            rep.append(('2p', '#SPAWN_IN_TURNS 1: the players take turns, one lemming per interval in total, '
                              'slot 0 first%s (D21 %s)' % (
                                  ' (= green, as in the original)' if goal0_green else
                                  ' (the original starts with green)' if goal0_green is False else '',
                                  opts.release2p)))
        else:
            rep.append(('2p', 'no #SPAWN_IN_TURNS: both players spawn at the same time (D21 %s)' % opts.release2p))
        if flags:
            rep.append(('2p', 'flags %s (D8)' % ('kept as decorations' if opts.flags2p == 'keep' else 'dropped')))

    # --- reference render (for steel overlays and verification)
    ref = ReferenceRenderer(W, 160)
    lut = id_lut_for_set(gset)
    terr_lines = []
    tcnt = dict(terrain_in=len(rec.terrain), junk=0, erasenoow=0, erasenoow_dropped=0, missing_piece=0)
    for t in rec.terrain:
        if t['x'] >= W:
            tcnt['junk'] += 1
            continue
        name = tiles.terrain(t['piece'])
        if name is None:
            tcnt['missing_piece'] += 1
            rep.append(('terrain', 'piece %d missing in set %d, dropped' % (t['piece'], gset.n)))
            continue
        erase, noow, flip = t['erase'], t['noow'], t['flip']
        if erase and noow:
            tcnt['erasenoow'] += 1
            if opts.erasenoow == 'no-op':
                tcnt['erasenoow_dropped'] += 1
                continue
            noow = False
        ref.draw(tiles_piece(tiles, t['piece']), t['x'], t['y'], flip, erase, noow)
        mods = ('f' if flip else '') + ('d' if erase else '') + ('n' if noow else '')
        px, py = tiles.terrain_pos(name, t['x'], t['y'], flip)
        terr_lines.append(':%s: %d %d%s' % (name, 2 * px, 2 * py, ' ' + mods if mods else ''))
    if tcnt['junk']:
        rep.append(('terrain', '%d junk entries with x >= %d dropped' % (tcnt['junk'], W)))
    if tcnt['erasenoow']:
        rep.append(('approx', '%d erase+no-overwrite piece(s): %s (D12; Amiga semantics unknown, U9)' % (
            tcnt['erasenoow'], 'written as erase only' if opts.erasenoow == 'erase-wins' else 'dropped')))

    # pre-drawn picture
    if L.kind == 'picture':
        k = rec.xgfx - 1
        pname, ppiece, plut = special_tiles(k)
        for i, col in plut.items():
            lut[i] = col
        ref.draw(ppiece, 304, 0)
        terr_lines.insert(0, ':%s: 608 0' % pname)
        rep.append(('approx', 'pre-drawn picture special%d placed at lo-res x 304 (assumption U11, not proven)' % k))

    # one-way overlays (D10 overlay): visual only, arrows' first frame on existing terrain
    overlay_lines = []
    if oneways and opts.oneway == 'overlay':
        for o in oneways:
            img = gset.image('object', o['id'])
            r = gset.objrec[o['id']]
            fr = rgba_rows_of(img, 0, r['frames'])
            rows = []
            any_px = False
            for yy in range(r['h']):
                y = o['y'] + yy
                line = bytearray()
                for xx in range(r['w']):
                    x = o['x'] + xx
                    px = fr[yy][4 * xx:4 * xx + 4]
                    if 0 <= y < 160 and 0 <= x < W and ref.can[y][x] and px != TRANSPARENT:
                        line += px
                        any_px = True
                    else:
                        line += TRANSPARENT
                rows.append(bytes(line))
            if any_px:
                nm = 'orig/%s/level/%s/oneway_%02d' % (L.src, c.stem, o['entry'])
                c.files[nm + '.png'] = png_bytes(2 * r['w'], 2 * r['h'], scale2(rows))
                overlay_lines.append(':%s: %d %d' % (nm, 2 * o['x'], 2 * o['y']))

    # --- steel overlays from the reference render
    steel_lines = []
    scnt = dict(steel_in=len(rec.steel), steel_empty=0)
    rgb = {i: bytes((col[0], col[1], col[2], 255)) for i, col in lut.items()}
    for k, s in enumerate(rec.steel):
        x0, y0 = max(0, s['x']), max(0, s['y'])
        x1, y1 = min(W, s['x'] + s['w']), min(160, s['y'] + s['h'])
        rows = []
        solid = 0
        for y in range(y0, y1):
            line = ref.can[y][x0:x1] if x1 > x0 else b''
            solid += sum(1 for v in line if v)
            rows.append(b''.join([rgb[v] if v else TRANSPARENT for v in line]))
        if x1 <= x0 or y1 <= y0 or not solid:
            scnt['steel_empty'] += 1
            continue
        nm = 'orig/%s/level/%s/steel_%02d.S' % (L.src, c.stem, k)
        c.files[nm + '.png'] = png_bytes(2 * (x1 - x0), 2 * (y1 - y0), scale2(rows))
        steel_lines.append(':%s: %d %d' % (nm, 2 * x0, 2 * y0))
    if scnt['steel_empty']:
        rep.append(('steel', '%d steel area(s) without solid terrain skipped' % scnt['steel_empty']))
    if rec.steel:
        rep.append(('approx', 'steel is per-pixel in Lix: terrain added later inside a steel area is not steel'))

    # --- header
    out = ['$BUILT %s' % BUILT, '$AUTHOR %s' % opts.author, '$ENGLISH %s' % title, '',
           '#INTENDED_NUMBER_OF_PLAYERS %d' % (2 if two else 1), '#SIZE_X %d' % (2 * W), '#SIZE_Y 320']
    bgc = gset.palette[0] if opts.background == 'palette' else (0, 0, 0)
    if bgc != (0, 0, 0):
        out += ['#BACKGROUND_RED %d' % bgc[0], '#BACKGROUND_GREEN %d' % bgc[1], '#BACKGROUND_BLUE %d' % bgc[2]]
    out.append('')
    si = spawn_interval(rec.rr)
    if two:
        if opts.overtime == '60':
            secs = 60
        elif opts.overtime == 'from-minutes':
            secs = min(60 * max(1, rec.minutes), 600)
        else:
            secs = int(opts.overtime)
        if secs <= 0:
            raise ValueError('overtime must be > 0 in 2P levels')
        # D4: the original gives every player 40 at the start of a match, then 40 + the lemmings that the
        # player rescued in the previous level, at most 80 (Code $28EE): #CARRY_OVER_MAX
        carry = 0
        if opts.count2p == 'original':
            initial, carry = 40, 80
        elif opts.count2p == 'level':
            initial, carry = rec.lem, 80
        else:
            initial = math.ceil(rec.lem / 2) if opts.count2p == 'total' else rec.lem
        si2 = min(96, 2 * si) if opts.interval_mode(turns) == 'double' else si
        out += ['#SECONDS %d' % secs, '#INITIAL %d' % max(1, initial), '#SPAWN_INTERVAL %d' % min(96, si2)]
        if turns:
            out.append('#SPAWN_IN_TURNS 1')
        if opts.nuke2p == 'all':
            out.append('#NUKE_NEEDS_ALL 1')
            rep.append(('2p', '#NUKE_NEEDS_ALL 1: a nuke press is a vote, the nuke starts when both players have '
                              'pressed it, as in the original (D23 all)'))
        if carry:
            out.append('#CARRY_OVER_MAX %d' % carry)
            rep.append(('2p', '#CARRY_OVER_MAX %d: with "Next level" in a local battle each player starts with '
                              '#INITIAL %d + the lix that player saved in the previous level, at most %d, as the '
                              'original\'s match (D4 %s)' % (carry, max(1, initial), carry, opts.count2p)))
        rep.append(('2p', 'lemmings %d -> %d per player (D4 %s); release rate %d -> spawn interval %d (D5 %s); '
                          'overtime %d s (D2)' % (rec.lem, max(1, initial), opts.count2p, rec.rr, min(96, si2),
                                                  opts.interval_mode(turns), secs)))
        if 2 * si > 96 and opts.interval_mode(turns) == 'double':
            rep.append(('approx', 'spawn interval %d clamped to 96' % (2 * si)))
    else:
        out += ['#INITIAL %d' % max(1, rec.lem), '#REQUIRED %d' % max(1, min(rec.save, max(1, rec.lem))),
                '#SPAWN_INTERVAL %d' % si]
        rep.append(('approx', 'time limit %d min dropped (Lix has none in 1P); release rate %d -> spawn interval %d, '
                              'cannot be raised during play' % (rec.minutes, rec.rr, si)))
    out.append('')
    ploder = 'EXPLODER' if opts.bomber == 'imploder' else 'EXPLODER2'
    names = ['CLIMBER', 'FLOATER', ploder, 'BLOCKER', 'BUILDER', 'BASHER', 'MINER', 'DIGGER']
    for nm, v in zip(names, rec.skills):
        v &= 0xff
        if v or nm == ploder:
            out.append('#%s %d' % (nm, v))
    for blk in 'HGTWF':
        if blocks[blk]:
            out.append('')
            for b in blocks[blk]:
                out.append(':%s: %d %d%s' % (b['name'], b['pos'][0], b['pos'][1], ' r' if b.get('rot') else ''))
    out.append('')
    out += terr_lines + overlay_lines + steel_lines
    c.text = '\n'.join(out) + '\n'

    if rec.startx:
        rep.append(('dropped', 'initial view startx %d not representable (Lix centres on the hatch)' % rec.startx))
    if rec.superlem == 0xFFFF:
        rep.append(('approx', 'super-lemming level: plays as a normal level'))
    if L.kind != '2p':
        rep.append(('approx', 'one-player level under Lix physics (D1): approximate'))
    c.counts = dict(cnt, **tcnt, **scnt, terrain_lines=len(terr_lines), steel_lines=len(steel_lines),
                    overlay_lines=len(overlay_lines), flags_found=len(flags))
    c.spawn_in_turns = turns
    c.ref_rows = ref.can
    c.ref_lut = lut
    return c


def tiles_piece(tiles, pid):
    """Cached lo-res reference piece (cache lives on the SetTiles object)."""
    cache = tiles.__dict__.setdefault('_pieces', {})
    if pid not in cache:
        cache[pid] = tiles.ref_piece(pid)
    return cache[pid]


def make_special(bmp, k):
    """Special picture k -> (tile name, lo-res Piece, colour lut, png bytes). Index 0 = air."""
    rows = bmp.rows[:160]
    ids = [bytes((17 + v) if v else 0 for v in r) for r in rows]
    piece = Piece(bmp.w, len(rows), ids)
    lut = {17 + i: bmp.palette[i] for i in range(1, min(len(bmp.palette), 239))}
    rgba = [b''.join([bytes(bmp.palette[v]) + b'\xff' if v else TRANSPARENT for v in r]) for r in rows]
    name = 'orig/lemmings/special/special%d' % k
    return name, piece, lut, png_bytes(2 * bmp.w, 2 * len(rows), scale2(rgba))
