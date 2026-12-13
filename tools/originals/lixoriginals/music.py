"""Music: convert the tunes of the identified Amiga games and write them to
local/music/orig-<game>/<tune>.it, the names that the converted levels'
$MUSIC lines use. Inputs, all from the game's disks:

    tune files           named in leveldata's tune table (e.g. cancan, tune1)
    instruments          the 8SVX files named in leveldata's instrument table,
                         unpacked with the games' packer where packed
    tune table offset    from the game code's music routine (levelsrc.read_code)
    intro (Lemmings)     the tune inside disk 1's `main', instruments from the
                         sample bank that `main' loads (`noises')

Standard library only.
"""
import os
import time

from . import levels, levelsrc, tuneconv, tunefmt
from .util import ImportError_, say, warn

LABEL = {'lemmings': 'lemmings', 'ohno': 'ohno', 'xmas1991': 'xmas', 'xmas1992': 'xmas'}
RECORDING_EXTS = ('.ogg', '.opus', '.flac', '.wav', '.mp3')


def tune_table(gf):
    code = levelsrc.read_code(levelsrc.game_code(gf))
    ld = gf.get('leveldata')
    t1 = code['table1'] - (code['order'] - levelsrc.ORDER_OFFSET)
    return tunefmt.read_tune_tables(ld, t1)


def convert_game(gf, notes):
    """{tune name: .it bytes} for one game; problems go to notes."""
    out = {}
    _, entries = tune_table(gf)
    label = LABEL[gf.src]
    names = []
    for e in entries:
        if e.name and e.name not in names and gf.has(e.name):
            names.append(e.name)
    for name in names:
        entry = tunefmt.find_tune_entry(entries, name)
        try:
            if entry is None:
                raise tunefmt.FormatError('%s: instruments not in the tables' % name)
            tune = tunefmt.Tune(gf.get(name), name)
            slots = {}
            for i, sname in enumerate(entry.slots, 1):
                if not gf.has(sname):
                    raise tunefmt.FormatError('%s: instrument file %s missing' % (name, sname))
                slots[i] = tunefmt.instrument_from_file(gf.get(sname), sname)
            out[name], _ = tuneconv.convert_tune(tune, slots, '%s: %s' % (label, name))
        except ImportError_ as e:
            notes.append(str(e))
    if gf.src == 'lemmings' and gf.has('main') and gf.has('noises'):
        try:
            main = gf.get('main', unpack=False)

            def bank(n):
                if not gf.has(n):
                    raise tunefmt.FormatError('intro: sample bank %s missing' % n)
                return gf.get(n, unpack=False)
            off, insts = tunefmt.intro_instruments(main, bank)
            tune = tunefmt.Tune(main[off:], 'intro')
            slots = {i: inst for i, inst in enumerate(insts, 1)}
            out['intro'], _ = tuneconv.convert_tune(tune, slots, '%s: intro (main)' % label)
        except ImportError_ as e:
            notes.append(str(e))
    return out


def run(root, games, opts=None):
    """Convert and write the tunes of the identified games. -> (games done, ok)."""
    files, done, counts = {}, [], {}
    t0 = time.time()
    for src in levelsrc.SOURCES:
        if src not in games:
            continue
        gf = games[src]
        ok, msg = levelsrc.identify(gf)
        if not ok:
            continue            # reported by the level conversion
        notes = []
        try:
            tunes = convert_game(gf, notes)
        except ImportError_ as e:
            warn('%s tunes: %s; not converted' % (src, e))
            continue
        for n in notes:
            warn('%s tunes: %s' % (src, n))
        folder = levelsrc.TUNE_FOLDER[src]
        for name, data in tunes.items():
            rel = 'music/%s/%s.it' % (folder, name)
            if rel in files and files[rel] != data:
                warn('%s: differs between the two Christmas demos; the 1992 version is kept' % rel)
            files[rel] = data
        counts[src] = (folder, len(tunes))
        done.append(src)
    if not files:
        return done, True
    written, stale, skipped = levels.write_outputs(root, files, done, tops=('music',), protect=True)
    say('Tunes: %d modules in %s (%d written, %d unchanged, %d old ones removed, %.0f s)' % (
        len(files), os.path.join(root, 'music'), written, len(files) - written - len(skipped), stale,
        time.time() - t0))
    for src in done:
        folder, n = counts[src]
        say('    %-22s %d tunes in music/%s/' % (levels.TITLES[src] + ':', n, folder))
    for rel in skipped:
        warn('%s exists and was not written by this tool; kept, not replaced' % rel)
    shadowed = [rel for rel in files if any(
        os.path.exists(os.path.join(root, *(rel[:-3] + ext).split('/'))) for ext in RECORDING_EXTS)]
    if shadowed:
        say('    %d tunes have a recording of the same name next to them, which Lix plays instead'
            % len(shadowed))
    return done, True
