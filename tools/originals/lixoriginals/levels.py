"""Level conversion: the original games' levels -> Lix levels, tiles and gadgets.

Writes, below the output root (Lix's local/ folder):
    levels/single/orig-<game>/<id>-<title>.txt        one-player levels
    levels/network/2p/orig-<game>/<id>-<title>.txt    two-player levels
    levels/.../_conversion-report.X.txt               what was converted how
    images/orig/<game>/...                            tiles and gadgets
    images/orig/_manifest.X.txt                       every file written here,
                                                      the tunes (music.py) included

Level files name their tiles by game-relative names (orig/...), so Lix finds
them through its local/ overlay. Standard library only.
"""
import os

from . import levelconv, levelsrc
from .util import ImportError_, say, warn

MANIFEST = 'images/orig/_manifest.X.txt'
PROVENANCE = 'images/orig/_provenance.X.txt'
# Amiga levels of the identified releases; DOS-only Christmas levels come on top.
EXPECTED = {'lemmings': 140, 'ohno': 110, 'xmas1991': 4, 'xmas1992': 4}


MUSIC_FOLDERS = {'orig-lemmings': 'lemmings', 'orig-ohno': 'ohno'}   # orig-xmas: both demos
TOPS = ('images', 'levels', 'music')


def source_of(rel):
    """The game a written file belongs to, or None for shared files."""
    parts = rel.split('/')
    if parts[0] == 'images' and len(parts) > 3 and parts[1] == 'orig':
        return parts[2] if parts[2] in levelsrc.SOURCES else None
    if parts[0] == 'music':
        return MUSIC_FOLDERS.get(parts[1]) if len(parts) > 2 else None
    for p in parts[1:-1]:
        if p.startswith('orig-') and p[5:] in levelsrc.SOURCES:
            return p[5:]
    return None


# --- conversion ----------------------------------------------------------------

def match_dos(games, dos_sets):
    """Assign the record lists of DOS Christmas demos to the Amiga demo of the
    same year: the one that shares at least one byte-identical level record.
    games: {src: GameFiles}; dos_sets: [(name, [records])]. -> {src: records}"""
    out = {}
    for name, recs in dos_sets:
        hit = None
        for src in ('xmas1991', 'xmas1992'):
            if src in games:
                try:
                    amiga_recs = games[src].records()
                except ImportError_:
                    continue
                if any(r in amiga_recs for r in recs):
                    hit = src
        if hit is None:
            warn('%s (DOS): its levels need the graphics of the Amiga demo of the same year;'
                 ' pass that disk too. Not converted.' % name)
        elif hit in out:
            warn('%s (DOS): a second DOS copy of %s, ignored' % (name, hit))
        else:
            out[hit] = recs
    return out


def add_music_line(c, tune):
    """$MUSIC after $ENGLISH (where Lix's editor writes it), noted in the report."""
    lines = c.text.split('\n')
    i = next(i for i, l in enumerate(lines) if l.startswith('$ENGLISH '))
    lines.insert(i + 1, '$MUSIC %s' % tune.music)
    c.text = '\n'.join(lines)
    c.report.append(('music', '$MUSIC %s: original plays tune %s in %s (%s)' % (
        tune.music, tune.name, tune.where, tune.rule)))


def convert(games, dos, opts):
    """games: {src: GameFiles}; dos: {src: [records]}.
    -> (files {root-relative path: bytes}, results, notes, sources converted)."""
    files = {}
    results = []
    notes = []
    srcinfo = {}
    done = []
    for src in levelsrc.SOURCES:
        if src not in games:
            continue
        gf = games[src]
        ok, msg = levelsrc.identify(gf)
        if ok and dos.get(src):
            msg += '; plus the DOS demo\'s levels'
        srcinfo[src] = msg
        if not ok:
            warn('%s levels: %s; not converted' % (src, msg))
            notes.append('%s: %s, not converted' % (src, msg))
            continue
        warnings = []
        levels = levelsrc.read_levels(gf, opts, notes, dos.get(src))
        music = {}
        if opts.music == 'on':
            try:
                music = levelsrc.tunes(gf)
            except ImportError_ as e:
                notes.append('%s: tunes unknown (%s), no $MUSIC lines' % (src, e))
                warn('%s: tunes unknown (%s); the levels get random music' % (src, e))
        levels.sort(key=lambda L: (L.kind != '2p', L.ident))
        if opts.only2p:
            levels = [L for L in levels if L.kind == '2p']
        sets = {}
        tiles = {}
        specials = {}

        def special_tiles(k):
            if k not in specials:
                pic = levelsrc.load_special(gf, k)
                name, piece, lut, png = levelconv.make_special(pic, k)
                files['images/' + name + '.png'] = png
                specials[k] = (name, piece, lut)
            return specials[k]

        title_seen = {}
        for L in sorted(levels, key=lambda L: L.ident):
            if L.kind == 'picture' and opts.special == 'skip':
                notes.append('%s %s: pre-drawn level skipped (D18 skip)' % (src, L.label))
                continue
            g = L.rec.gfx
            if g not in sets:
                sets[g] = levelsrc.GfxSet(gf, g, warnings)
                tiles[g] = levelconv.SetTiles(sets[g], src, opts)
            c = levelconv.convert_level(L, sets[g], tiles[g], opts, special_tiles, title_seen)
            tune = music.get(L.ident)
            if tune:
                add_music_line(c, tune)
            elif opts.music == 'on':
                c.report.append(('music', 'no $MUSIC: the original\'s play order does not reach this level, '
                                          'tune unknown (random music in Lix)'))
            files['levels/%s/%s.txt' % (c.folder, c.stem)] = c.text.encode('utf-8')
            for rel, data in c.files.items():
                files['images/' + rel] = data
            results.append(dict(L=L, c=c, set=g, music=tune))
        for t in tiles.values():
            for rel, data in t.files.items():
                files['images/' + rel] = data
        for w in sorted(set(warnings)):
            warn('%s: %s' % (src, w))
        done.append(src)
    rep_by_folder = {}
    for r in results:
        rep_by_folder.setdefault(r['c'].folder, []).append(r)
    for folder, rs in rep_by_folder.items():
        files['levels/%s/_conversion-report.X.txt' % folder] = report_text(folder, rs, opts, notes, srcinfo).encode()
    if results:
        files[PROVENANCE] = (
            'Converted from your own disks, do not share.\n\n'
            'Everything below images/orig/ and in levels/*/orig-*/ was made by\n'
            'tools/originals/lix-originals.py from your own copies of the games.\n'
            'It is derived from copyrighted games. Do not commit, upload or distribute it.\n').encode()
    return files, results, notes, done


def report_text(folder, rs, opts, notes, srcinfo):
    L = ['Conversion report for levels/%s' % folder,
         'Converted from your own disks, do not share.', '',
         'Rules: %s. Options:' % levelconv.RULES_VERSION]
    L += ['  %-20s %s' % kv for kv in opts.describe()]
    L.append('')
    L.append('Sources:')
    L += ['  %s: %s' % kv for kv in sorted(srcinfo.items())]
    L.append('')
    srcs = {r['L'].src for r in rs}
    sn = [n for n in notes if n.split(' ')[0].rstrip(':') in srcs]
    if sn:
        L.append('Not converted:')
        L += ['  ' + n for n in sn]
        L.append('')
    for r in sorted(rs, key=lambda r: r['c'].stem):
        Lv, c = r['L'], r['c']
        k = c.counts
        L.append('%s.txt  (%s %s, %s, set %d)  "%s"' % (c.stem, Lv.src, Lv.label, Lv.kind.upper(), r['set'], c.title))
        L.append('  objects in %d -> hatches %d, goals %d, traps %d, water %d, fire %d, decorations %d; dropped: '
                 'one-way %d, flags %d, decorations %d, entries>=16 %d, missing %d' % (
                     k['objects_in'], k['hatch'], k['goal'], k['trap'], k['water'], k['fire'], k['deco'],
                     k['dropped_oneway'], k['dropped_flag'], k['dropped_deco'], k['dropped_high'],
                     k['dropped_missing']))
        L.append('  terrain entries %d -> lines %d (junk %d, erase+noow %d); steel areas %d -> overlays %d (empty %d)' % (
            k['terrain_in'], k['terrain_lines'], k['junk'], k['erasenoow'], k['steel_in'], k['steel_lines'],
            k['steel_empty']))
        for cat, msg in c.report:
            L.append('  [%s] %s' % (cat, msg))
        L.append('')
    return '\n'.join(L)


# --- writing, manifest, clean -----------------------------------------------------

def _path(root, rel):
    return os.path.join(root, *rel.split('/'))


def read_manifest(root):
    p = _path(root, MANIFEST)
    if not os.path.exists(p):
        return []
    with open(p, encoding='utf-8') as f:
        return [l for l in f.read().split('\n') if l and not l.startswith('#')]


def remove_files(root, rels):
    dirs = set()
    n = 0
    for rel in rels:
        if rel.startswith('/') or '..' in rel.split('/') or rel.split('/')[0] not in TOPS:
            continue      # the manifest only ever lists files below images/, levels/, music/
        p = _path(root, rel)
        if os.path.isfile(p):
            os.remove(p)
            n += 1
        d = os.path.dirname(rel)
        while d:
            dirs.add(d)
            d = os.path.dirname(d)
    for d in sorted(dirs, key=lambda s: -s.count('/')):
        p = _path(root, d)
        if os.path.isdir(p) and not os.listdir(p) and d not in TOPS + (
                'levels/single', 'levels/network', 'levels/network/2p'):
            os.rmdir(p)
    return n


def write_manifest(root, rels):
    text = ('# Every file that lix-originals.py converted into this folder (paths relative to it).\n'
            '# `lix-originals.py clean` removes exactly these.\n' + '\n'.join(sorted(rels)) + '\n').encode()
    p = _path(root, MANIFEST)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, 'wb') as f:
        f.write(text)


def write_outputs(root, files, done, tops=('images', 'levels'), protect=False):
    """Write changed files; remove files of an earlier run of the same games
    below (tops) that this run no longer makes. Other files stay listed.
    protect: don't overwrite a file that the manifest doesn't list (e.g. the
    user's own); such files are returned in (skipped) and not listed."""
    old = set(read_manifest(root))
    stale = sorted(r for r in old - set(files) - {MANIFEST}
                   if r.split('/')[0] in tops and source_of(r) in done)
    keep = old - set(stale) - {MANIFEST}
    if stale:
        remove_files(root, stale)
    written, skipped = 0, []
    for rel in sorted(files):
        p = _path(root, rel)
        data = files[rel]
        if os.path.exists(p):
            if protect and rel not in old:
                skipped.append(rel)
                continue
            with open(p, 'rb') as f:
                if f.read() == data:
                    continue
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, 'wb') as f:
            f.write(data)
        written += 1
    write_manifest(root, keep | (set(files) - set(skipped)))
    if protect:
        return written, len(stale), skipped
    return written, len(stale)


def clean(root):
    rels = read_manifest(root)
    if not rels:
        say('Nothing converted in %s (no %s).' % (root, MANIFEST))
        return 0
    n = remove_files(root, rels + [MANIFEST])
    say('Removed %d converted files (levels, tiles, tunes) from %s.' % (n, root))
    return n


# --- sanity check ---------------------------------------------------------------

def check(root, files, results):
    """Every written level names only tiles that exist, has hatches and goals;
    two-player levels have two goals. Returns a list of problems."""
    problems = []
    for r in results:
        c = r['c']
        rel = 'levels/%s/%s.txt' % (c.folder, c.stem)
        p = _path(root, rel)
        if not os.path.isfile(p):
            problems.append('%s was not written' % rel)
            continue
        with open(p, encoding='utf-8') as f:
            lines = f.read().split('\n')
        hatches = goals = 0
        for line in lines:
            if not line.startswith(':'):
                continue
            name = line[1:].split(':', 1)[0]
            if not os.path.isfile(_path(root, 'images/' + name + '.png')):
                problems.append('%s: tile %s is missing' % (rel, name))
            hatches += name.endswith('.H')
            goals += name.endswith('.G')
        if not hatches or not goals:
            problems.append('%s: %d hatches, %d goals' % (rel, hatches, goals))
        if r['L'].kind == '2p' and (goals != 2 or '#INTENDED_NUMBER_OF_PLAYERS 2' not in lines):
            problems.append('%s: not a two-player level with two goals' % rel)
    for rel in files:
        if not os.path.isfile(_path(root, rel)):
            problems.append('%s was not written' % rel)
    return problems


def summary(results, done):
    """{src: {kind: count}} and the problems with the expected counts."""
    counts = {}
    for r in results:
        k = counts.setdefault(r['L'].src, {})
        k[r['L'].kind] = k.get(r['L'].kind, 0) + 1
    problems = []
    for src in done:
        amiga = sum(1 for r in results if r['L'].src == src and r['L'].origin != 'dos')
        if amiga != EXPECTED[src]:
            problems.append('%s: %d levels converted, expected %d' % (src, amiga, EXPECTED[src]))
    return counts, problems


TITLES = {'lemmings': 'Lemmings', 'ohno': 'Oh No! More Lemmings',
          'xmas1991': 'Xmas Lemmings 1991', 'xmas1992': 'Xmas Lemmings 1992'}


def run(root, games, dos, opts):
    """Convert, write, check. Returns (converted games, ok)."""
    files, results, notes, done = convert(games, dos, opts)
    if not done:
        return [], True
    written, stale = write_outputs(root, files, done)
    counts, problems = summary(results, done)
    problems += check(root, files, results)
    say('Levels: %d files in %s (%d written, %d unchanged, %d old ones removed)' % (
        len(files), root, written, len(files) - written, stale))
    for src in done:
        k = counts.get(src, {})
        parts = ['%d one-player' % (k.get('1p', 0) + k.get('picture', 0))]
        if k.get('2p'):
            parts.append('%d two-player' % k['2p'])
        dosn = sum(1 for r in results if r['L'].src == src and r['L'].origin == 'dos')
        say('    %-22s %s%s' % (TITLES[src] + ':', ', '.join(parts),
                                ' (%d of them from the DOS demo)' % dosn if dosn else ''))
    for p in problems:
        warn(p)
    return done, not problems
