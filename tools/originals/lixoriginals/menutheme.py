"""Build a Lix menu theme (see doc/formats/theme.txt) from the main-menu art
of the original games: the dirt background, the logo, a sign held by a
lemming, the colors of the signs, the menu font, and the sound effects
(Amiga; see sfx.py).

Both the Amiga picture `Icons' and the DOS main.dat graphics use the same
16-color layout for the signs and logo: 0 black, 8-11 greens, 12 light gray,
13 yellow, 14 blue, 15 pink. The colors themselves come from the files.
"""
import hashlib
import random
from collections import deque

from .sfx import SOUNDS, write_effect_wav
from .util import CLEAR, opaque, say, warn, write_png

I_BLACK = 0
I_GREEN_DARK, I_GREEN, I_GREEN_MID, I_GREEN_LIGHT = 8, 9, 10, 11
I_WHITE, I_YELLOW, I_BLUE, I_PINK = 12, 13, 14, 15
ART = range(8, 16)  # palette indices of logo and signs

BORDER = 4  # nine-slice border, written as #FRAME_BORDER
TILE = 256  # synthesized dirt tile
BLOCK = 16  # quilting block

# Amiga menu font in the unpacked game program `Code': 93 glyphs '!'..'}',
# 16x16, 3 bitplanes each; and a table of 6 palettes for it. Offsets per game,
# checked by hash; if a file differs, we search the hash.
FONT_SHA1 = '55276eae6b955bc0389d19c28c9282ef0a1cd077'
FONTPAL_SHA1 = '0591e6b43371d2c886bfb1dc7493525a27d6e7e0'
FONT_GLYPHS, FONT_GLYPH_BYTES = 93, 96

# Which original sample for which Lix sound event, at which rate: see sfx.py.


def pick_sample(banks, bank, pos):
    """(name, header rate, signed8) from banks {bank: [(name, rate, body)]},
    by 1-based position in the bank as the game counts them, or None."""
    samples = banks.get(bank) or []
    return samples[pos - 1] if 0 < pos <= len(samples) else None


# --- Pictures ----------------------------------------------------------------

def summed(grid):
    h, w = len(grid), len(grid[0])
    s = [[0] * (w + 1) for _ in range(h + 1)]
    for y in range(h):
        acc = 0
        row, prev, cur = grid[y], s[y], s[y + 1]
        for x in range(w):
            acc += row[x]
            cur[x + 1] = prev[x + 1] + acc
    return s


def box(s, x, y, w, h):
    return s[y + h][x + w] - s[y][x + w] - s[y + h][x] + s[y][x]


def dirt_indices(pal):
    """Amiga Icons: colors 1-7 are dirt, except a saturated red (Santa hats)."""
    return [i for i in range(1, 8)
            if i < len(pal) and not (pal[i][0] > 150 and pal[i][0] > 3 * pal[i][1])]


def quilt_dirt_tile(w, h, rows, dirt, lum, seed=1):
    """Seamless tile of dirt texture from clean patches of the picture:
    blocks chosen to match their neighbours' edges, also across the wrap."""
    dirt = set(dirt)
    dirt_bottom = max(y for y in range(h) if sum(1 for v in rows[y] if v in dirt) > w // 10)
    nodirt = [[0 if (v in dirt or v == I_BLACK) and y <= dirt_bottom else 1
               for v in r] for y, r in enumerate(rows)]
    s_nodirt = summed(nodirt)
    s_black = summed([[1 if v == I_BLACK else 0 for v in r] for r in rows])
    pad = 2
    cands, black = [], []
    for y in range(pad, dirt_bottom - BLOCK - pad):
        for x in range(pad, w - BLOCK - pad):
            if box(s_nodirt, x - pad, y - pad, BLOCK + 2 * pad, BLOCK + 2 * pad):
                continue
            cands.append((x, y))
            black.append(box(s_black, x, y, BLOCK, BLOCK))
    if len(cands) < 200:
        return None
    limit = sorted(black)[len(black) // 2]  # the denser half of the dirt
    cands = [c for c, b in zip(cands, black) if b <= limit]
    rnd = random.Random(seed)
    cands = rnd.sample(cands, min(3000, len(cands)))
    blocks = [[rows[y + j][x:x + BLOCK] for j in range(BLOCK)] for x, y in cands]
    edges = [([lum[b[j][0]] for j in range(BLOCK)], [lum[b[j][-1]] for j in range(BLOCK)],
              [lum[v] for v in b[0]], [lum[v] for v in b[-1]]) for b in blocks]
    n = TILE // BLOCK
    grid = [[None] * n for _ in range(n)]

    def diff(a, b):
        return sum(abs(p - q) for p, q in zip(a, b))

    for gy in range(n):
        for gx in range(n):
            def cost(k):
                e, c = edges[k], 0
                for dx, dy, mine, theirs in ((-1, 0, 0, 1), (0, -1, 2, 3),
                                             (1, 0, 1, 0), (0, 1, 3, 2)):
                    nb = grid[(gy + dy) % n][(gx + dx) % n]
                    if nb is not None:
                        c += diff(edges[nb][theirs], e[mine])
                return c
            grid[gy][gx] = min(rnd.sample(range(len(blocks)), 400), key=cost)
    tile = [[0] * TILE for _ in range(TILE)]
    for gy in range(n):
        for gx in range(n):
            for j in range(BLOCK):
                tile[gy * BLOCK + j][gx * BLOCK:(gx + 1) * BLOCK] = blocks[grid[gy][gx]][j]
    return tile


def darken(rows, pal, dirt, steps):
    """Shift dirt colors towards the darkest dirt color of the same palette."""
    order = sorted(dirt, key=lambda i: sum(pal[i]), reverse=True)
    darker = {i: order[min(len(order) - 1, k + steps)] for k, i in enumerate(order)}
    return [[darker.get(v, v) for v in r] for r in rows]


def fill_small_holes(m, x0, y0, x1, y1, max_size):
    """Mark enclosed unmarked areas up to max_size pixels in the rectangle."""
    seen = set()
    for sy in range(y0, y1 + 1):
        for sx in range(x0, x1 + 1):
            if (sx, sy) in m or (sx, sy) in seen:
                continue
            comp, q, border = [], deque([(sx, sy)]), False
            seen.add((sx, sy))
            while q:
                x, y = q.popleft()
                comp.append((x, y))
                if x in (x0, x1) or y in (y0, y1):
                    border = True
                for n in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
                    if (x0 <= n[0] <= x1 and y0 <= n[1] <= y1
                            and n not in m and n not in seen):
                        seen.add(n)
                        q.append(n)
            if not border and len(comp) <= max_size:
                m.update(comp)


def add_black_outline(m, rows, x0, x1):
    add = [(x + dx, y + dy) for (x, y) in m for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1))
           if (x + dx, y + dy) not in m and 0 <= y + dy < len(rows)
           and x0 <= x + dx < x1 and rows[y + dy][x + dx] == I_BLACK]
    m.update(add)


def crop(m, rows, pal, extra_rect=None):
    xs = [x for x, _ in m]
    ys = [y for _, y in m]
    if extra_rect:
        xs += [extra_rect[0], extra_rect[2]]
        ys += [extra_rect[1], extra_rect[3]]
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    img = [[opaque(pal[rows[y][x]]) if (x, y) in m else CLEAR
            for x in range(x0, x1 + 1)] for y in range(y0, y1 + 1)]
    return img, x0, y0


def amiga_logo(w, h, pal, rows):
    """The logo: everything above the signs that isn't dirt. Also returns
    the row where the signs start."""
    counts = [sum(1 for v in r if v in ART) for r in rows]
    split = min(range(h // 2 - 10, h * 2 // 3), key=lambda y: (counts[y], y))
    m = {(x, y) for y in range(split) for x in range(w) if rows[y][x] in ART}
    fill_small_holes(m, 0, 0, w - 1, split - 1, 40)
    add_black_outline(m, rows[:split], 0, w)
    return crop(m, rows, pal)[0], split


def sign_holder(rows, pal, x_lo, x_hi, y_lo, y_hi):
    """The lemming holding a yellow sign within the given area, without the
    sign: head and feet around it, hands on its edges. Returns the image and
    the board rectangle (x, y, xl, yl) within the image, or None."""
    pts = [(x, y) for y in range(y_lo, y_hi) for x in range(x_lo, x_hi)
           if rows[y][x] == I_YELLOW]
    if len(pts) < 100:
        return None
    bx0, bx1 = min(x for x, _ in pts) - 1, max(x for x, _ in pts) + 1
    by0, by1 = min(y for _, y in pts), max(y for _, y in pts)
    m = set()
    for y in range(y_lo, y_hi):
        for x in range(x_lo, x_hi):
            v = rows[y][x]
            inside = bx0 <= x <= bx1 and by0 <= y <= by1
            if v == I_PINK or (not inside and v == I_BLUE and y > by1) or (
                    y < by0 and v in (I_GREEN_LIGHT, I_WHITE, I_BLUE)):
                m.add((x, y))
    head = [(x, y) for x, y in m if y < by0]
    if head:
        fill_small_holes(m, min(x for x, _ in head) - 1, min(y for _, y in head) - 1,
                         max(x for x, _ in head) + 1, by0 + 4, 60)
    add_black_outline(m, rows, x_lo, x_hi)
    img, ox, oy = crop(m, rows, pal, (bx0, by0, bx1, by1))
    return img, (bx0 - ox, by0 - oy, bx1 - bx0 + 1, by1 - by0 + 1)


def stretch_rows(rows, num, den):
    """Nearest-neighbor vertical stretch by num/den (DOS pixels aren't square)."""
    h = len(rows)
    return [list(rows[min(h - 1, y * den // num)]) for y in range(h * num // den)]


def scale_rgb(c, f):
    return tuple(max(0, min(255, int(round(v * f)))) for v in c)


def nine_slice(layers, face, corner=None, size=BORDER * 2 + 4):
    """layers: BORDER entries from the outside in, each (light, dark):
    top and right edges light, left and bottom dark, like the signs."""
    out = [[CLEAR] * size for _ in range(size)]
    for y in range(size):
        for x in range(size):
            d = min(x, y, size - 1 - x, size - 1 - y)
            if d >= BORDER:
                out[y][x] = opaque(face) if face is not None else CLEAR
                continue
            light, dark = layers[d]
            top, bottom, right = y == d, y == size - 1 - d, x == size - 1 - d
            c = light if top or (right and not bottom) else dark
            out[y][x] = opaque(c) if c is not None else CLEAR
    if corner is not None:
        for cx, cy, sx, sy in ((0, 0, 1, 1), (size - 1, 0, -1, 1),
                               (0, size - 1, 1, -1), (size - 1, size - 1, -1, -1)):
            for j in range(3):
                for i in range(3 - j):
                    out[cy + sy * j][cx + sx * i] = opaque(corner)
    return out


# --- Fonts -------------------------------------------------------------------

def _find_hashed(code, offset, length, sha1):
    if hashlib.sha1(code[offset:offset + length]).hexdigest() == sha1:
        return offset
    for o in range(0, len(code) - length, 2):
        if hashlib.sha1(code[o:o + length]).hexdigest() == sha1:
            return o
    return None


def amiga_font_sheet(code, font_offset, pal_offset, pal_index):
    """16 columns x 6 rows of 16x16 cells, first cell ' ', or None."""
    fo = _find_hashed(code, font_offset, FONT_GLYPHS * FONT_GLYPH_BYTES, FONT_SHA1)
    po = _find_hashed(code, pal_offset, 6 * 32, FONTPAL_SHA1)
    if fo is None or po is None:
        return None
    o = po + pal_index * 32
    words = [(code[o + 2 * i] << 8) | code[o + 2 * i + 1] for i in range(8)]
    pal = [(((w >> 8) & 15) * 17, ((w >> 4) & 15) * 17, (w & 15) * 17) for w in words]
    sheet = [[CLEAR] * 256 for _ in range(96)]
    for g in range(FONT_GLYPHS):
        cx, cy = ((g + 1) % 16) * 16, ((g + 1) // 16) * 16
        base = fo + g * FONT_GLYPH_BYTES
        for y in range(16):
            planes = [(code[base + p * 32 + 2 * y] << 8) | code[base + p * 32 + 2 * y + 1]
                      for p in range(3)]
            for x in range(16):
                v = sum(((planes[p] >> (15 - x)) & 1) << p for p in range(3))
                if v:
                    sheet[cy + y][cx + x] = opaque(pal[v])
    return sheet


def strip_font_sheet(pal, rows, cell=16, first=33):
    """A vertical strip of cell x cell glyphs from chr(first) -> font sheet."""
    n = len(rows) // cell
    sheet_rows = (first - 32 + n + 15) // 16
    sheet = [[CLEAR] * (16 * cell) for _ in range(sheet_rows * cell)]
    for g in range(n):
        c = g + first - 32
        cx, cy = (c % 16) * cell, (c // 16) * cell
        for y in range(cell):
            for x in range(cell):
                v = rows[g * cell + y][x]
                if v:
                    sheet[cy + y][cx + x] = opaque(pal[v])
    return sheet


# --- The theme ----------------------------------------------------------------

def write_theme(out_dir, title, provenance, pal, background, window_fill, logo,
                holder, font, sounds):
    """pal: the 16-color layout above. background, window_fill: (pal, rows)
    of a seamless tile. logo, font: RGBA rows or None. holder: (rows, board)
    or None. sounds: {key: (name, rate, signed8)}."""
    out_dir.mkdir(parents=True, exist_ok=True)
    for f in out_dir.iterdir():  # Leave no stale files from an older run.
        if f.is_file():
            f.unlink()
    tpal, tile = background
    write_png(out_dir / 'background.png', [[opaque(tpal[v]) for v in r] for r in tile])
    fpal, ftile = window_fill
    write_png(out_dir / 'windowfill.png', [[opaque(fpal[v]) for v in r] for r in ftile])
    black, white, yellow = pal[I_BLACK], pal[I_WHITE], pal[I_YELLOW]
    g_dark, g_face, g_light, blue = pal[I_GREEN_DARK], pal[I_GREEN], pal[I_GREEN_MID], pal[I_BLUE]
    write_png(out_dir / 'button.png', nine_slice(
        [(black, black), (g_light, g_dark), (g_light, g_dark), (g_face, g_face)],
        g_face, corner=white))
    bl, bd = scale_rgb(blue, 1.35), scale_rgb(blue, 0.6)
    write_png(out_dir / 'buttonon.png', nine_slice(
        [(black, black), (bl, bd), (bl, bd), (blue, blue)], blue, corner=white))
    write_png(out_dir / 'buttondown.png', nine_slice(
        [(black, black), (g_dark, g_light), (g_dark, g_light), (g_dark, g_dark)],
        g_dark, corner=white))
    yd = scale_rgb(yellow, 0.7)
    write_png(out_dir / 'titlebar.png', nine_slice(
        [(black, black), (yellow, yd), (yellow, yd), (black, black)], black))
    dirt_order = sorted(set(v for r in tile for v in r) - {I_BLACK},
                        key=lambda i: sum(tpal[i]), reverse=True)
    wl = tpal[dirt_order[0]]
    wm = tpal[dirt_order[len(dirt_order) // 2]]
    wd = tpal[dirt_order[-1]]
    write_png(out_dir / 'windowframe.png', nine_slice(
        [(black, black), (wl, wd), (wm, wd), (black, black)], None))

    lines = [
        '// Local menu theme for Lix, converted from your own copy of',
        '// %s by tools/originals/lix-originals.py.' % title,
        '// Derived from copyrighted original artwork and sound: do not share.',
        '', '$TITLE %s' % title, '',
        '$BACKGROUND background.png', '$BACKGROUND_MODE tile', '#BACKGROUND_SCALE 0',
    ]
    if logo:
        write_png(out_dir / 'logo.png', logo)
        lines.append('$LOGO logo.png')
    if holder:
        himg, board = holder
        write_png(out_dir / 'sign.png', himg)
        lines += ['$SIGN sign.png', '#SIGN_BOARD_X %d' % board[0], '#SIGN_BOARD_Y %d' % board[1],
                  '#SIGN_BOARD_XL %d' % board[2], '#SIGN_BOARD_YL %d' % board[3]]
    lines += ['', '$WINDOW_FILL windowfill.png', '$WINDOW_FRAME windowframe.png',
              '$TITLE_BAR titlebar.png', '$BUTTON button.png', '$BUTTON_ON buttonon.png',
              '$BUTTON_DOWN buttondown.png', '#FRAME_BORDER %d' % BORDER]
    if font:
        write_png(out_dir / 'titlefont.png', font)
        lines.append('$TITLE_FONT titlefont.png')
    hexcol = lambda c: '%02X%02X%02X' % tuple(c)
    lines += ['', '$COLOR_BASE %s' % hexcol(scale_rgb(g_face, 1 / 0.969)),
              '$COLOR_TEXT %s' % hexcol(white), '$COLOR_TEXT_ON FFFFFF',
              '$COLOR_SHADOW %s' % hexcol(black), '$COLOR_TITLE %s' % hexcol(yellow), '']
    for key, bank, pos, note, fn, target in SOUNDS:
        if key not in sounds:
            continue
        name, _, body = sounds[key]
        rate, secs, gain_db = write_effect_wav(out_dir / fn, body, note, target)
        lines.append('$SOUND_%s %s' % (key, fn))
        say('    sound %-13s <- %s %d %s, note %d (%d Hz, %.2f s, gain %+.1f dB)'
            % (key, bank, pos, name or 'unnamed', note, rate, secs, gain_db))
    (out_dir / 'theme.txt').write_bytes(('\n'.join(lines) + '\n').encode('utf-8'))
    (out_dir / 'LOCAL-ONLY.txt').write_bytes((
        'Converted from your own copy of %s (%s).\n'
        'Contains derived copyrighted artwork and sound. Keep it local:\n'
        'do not commit, share, upload, or publish screenshots of it.\n'
        % (title, provenance)).encode('utf-8'))
    say('    wrote theme %s' % out_dir)


def amiga_theme(out_dir, title, provenance, icons, code=None, font_info=None, banks=None):
    """icons: (w, h, pal, rows) of the Amiga main-menu picture `Icons'.
    code: unpacked `Code' or None; font_info: (font offset, palette offset,
    palette index). banks: {'BasicFX': [(name, rate, signed8)], 'FullFX': ...}."""
    w, h, pal, rows = icons
    if len(pal) < 16:
        warn('%s: the menu picture has only %d colors, skipping' % (title, len(pal)))
        return False
    dirt = dirt_indices(pal)
    lum = [sum(c) for c in pal]
    tile = quilt_dirt_tile(w, h, rows, dirt, lum)
    if tile is None:
        warn('%s: too little dirt texture in the menu picture, skipping' % title)
        return False
    logo, split = amiga_logo(w, h, pal, rows)
    holder = sign_holder(rows, pal, 3 * w // 5, 4 * w // 5, split, h)
    if holder is None:
        warn('%s: no blank sign found, the main menu gets plain buttons' % title)
    font = None
    if code and font_info:
        font = amiga_font_sheet(code, *font_info)
        if font is None:
            warn('%s: menu font not found, titles use the normal font' % title)
    sounds = {}
    for key, bank, pos, _, _, _ in SOUNDS:
        found = pick_sample(banks or {}, bank, pos)
        if found:
            sounds[key] = found
        else:
            warn('%s: no sample %s %d, Lix keeps its own %s sound' % (title, bank, pos, key))
    write_theme(out_dir, title, provenance, pal, (pal, tile),
                (pal, darken(tile, pal, dirt, 4)), logo, holder, font, sounds)
    return True


def dos_theme(out_dir, title, provenance, bmps):
    """bmps: {name: (w, h, pal, rows)} of modlem's main.dat menu bitmaps."""
    try:
        _, _, bpal, brows = bmps['menu_background']
        _, _, lpal, lrows = bmps['menu_logo']
    except KeyError as e:
        warn('%s: missing DOS menu bitmap %s, skipping' % (title, e))
        return False
    # DOS menus run at 640x350: pixels are about 4/3 as tall as wide.
    tile = stretch_rows(brows, 4, 3)
    dirt = sorted(set(v for r in tile for v in r) - {I_BLACK})
    m = {(x, y) for y, r in enumerate(lrows) for x, v in enumerate(r) if v != I_BLACK}
    fill_small_holes(m, 0, 0, len(lrows[0]) - 1, len(lrows) - 1, 40)
    add_black_outline(m, lrows, 0, len(lrows[0]))
    logo = stretch_rows(crop(m, lrows, lpal)[0], 4, 3)
    holder = None
    for name in ('menu_sndbutton', 'menu_rating'):
        if name in bmps:
            _, _, spal, srows = bmps[name]
            srows = stretch_rows(srows, 4, 3)
            holder = sign_holder(srows, spal, 0, len(srows[0]), 0, len(srows))
            if holder:
                break
    font = None
    if 'menuanim_menufont' in bmps:
        _, _, fpal, frows = bmps['menuanim_menufont']
        font = strip_font_sheet(fpal, frows)
    write_theme(out_dir, title, provenance, lpal, (bpal, tile),
                (bpal, darken(tile, bpal, dirt, 2)), logo, holder, font, {})
    return True
