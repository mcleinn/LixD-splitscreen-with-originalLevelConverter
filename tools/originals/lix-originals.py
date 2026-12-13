#!/usr/bin/env python3
"""Import from your own copies of the original Lemmings games into Lix.

    python tools/originals/lix-originals.py doctor
    python tools/originals/lix-originals.py import <disk images, zips, folders>...
    python tools/originals/lix-originals.py clean

See README.txt next to this script. Everything is written below local/ in
the Lix folder, which git ignores: menu themes into local/themes/<game>/,
converted levels into local/levels/ with their tiles in local/images/orig/,
the games' tunes as modules into local/music/orig-<game>/,
the games' files and raw level records into local/originals/<game>/.
"""
import argparse
import sys
import tempfile
import traceback
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from lixoriginals import amiga, deps, dos, levelconv, levels, levelsrc, menutheme, music  # noqa: E402
from lixoriginals.util import ImportError_, say, set_assume_yes, warn  # noqa: E402

# Amiga games: which file names identify a disk, and where the menu font is.
AMIGA_GAMES = [
    # key, title, marker files (any), required with them (all), font info
    ('lemmings', 'Lemmings (Amiga)', {'tim1', 'introanim', 'noises'}, set(), (84740, 35328, 1)),
    ('ohno', 'Oh No! More Lemmings (Amiga)', {'tune1'}, set(), (85372, 35722, 3)),
    ('xmas1992', 'Xmas Lemmings 1992 demo (Amiga)', {'jb'}, {'rudi'}, None),
    ('xmas1991', 'Xmas Lemmings 1991 demo (Amiga)', {'rudi'}, set(), None),
]
MAX_INPUT = 64 * 1024 * 1024


def identify(files):
    names = set(files)
    for key, title, markers, required, font in AMIGA_GAMES:
        if names & markers and required <= names:
            return key, title, font
    return None


def amiga_disks_from(path, data, label):
    """Yield (label, files) for an IPF or ADF image given as bytes."""
    if data[:4] == b'CAPS':
        files, damaged = amiga.dma_files_from_blocks(amiga.dma_blocks_from_ipf(data))
        if damaged:
            warn('%s: checksum errors in %s' % (label, ', '.join(damaged)))
        yield label, files
    elif len(data) == amiga.ADF_SIZE:
        ofs = None
        if data[:4] == b'DOS\0':
            try:
                ofs = amiga.ofs_files_from_adf(data)
            except ImportError_:
                pass    # a copy of a custom-format disk with an AmigaDOS boot block
        if ofs is not None:
            yield label, ofs
        else:
            warn('%s: a sector copy (ADF) of a custom-format disk; such copies are'
                 ' often modified. An IPF image is better if you have one.' % label)
            yield label, amiga.dma_files_from_adf(data)
    else:
        raise ImportError_('%s: neither an IPF nor an ADF image' % label)


def collect(inputs):
    """Sort the inputs: Amiga disks -> [(label, files)], DOS game folders."""
    disks, dos_dirs, temps = [], [], []
    for inp in inputs:
        p = Path(inp)
        try:
            if p.is_dir():
                if dos.find_main_dat(p):
                    generic = ('extracted', 'files', 'game', 'dos', 'lemmings')
                    name = p.name if p.name.lower() not in generic else (
                        p.resolve().parent.name + '-' + p.name)
                    dos_dirs.append((name, p))
                    continue
                found = [f for f in sorted(p.rglob('*'))
                         if f.suffix.lower() in ('.ipf', '.adf', '.zip')]
                if not found:
                    raise ImportError_('%s: no disk images, zips or main.dat inside' % p)
                d, dd, t = collect(found)
                disks += d
                dos_dirs += dd
                temps += t
            elif p.suffix.lower() == '.zip':
                with zipfile.ZipFile(p) as z:
                    members = [m for m in z.infolist() if not m.is_dir()]
                    if any(m.filename.lower().endswith('main.dat') for m in members):
                        tmp = tempfile.TemporaryDirectory()
                        temps.append(tmp)
                        root = Path(tmp.name).resolve()
                        for m in members:
                            target = (root / m.filename).resolve()
                            if root not in target.parents or m.file_size > MAX_INPUT:
                                raise ImportError_('%s: unsafe entry %s' % (p, m.filename))
                        z.extractall(root)
                        dos_dirs.append((p.stem, root))
                        continue
                    images = [m for m in members
                              if m.filename.lower().endswith(('.ipf', '.adf'))]
                    if not images:
                        raise ImportError_('%s: no disk images or main.dat inside' % p)
                    for m in images:
                        if m.file_size > MAX_INPUT:
                            raise ImportError_('%s: %s is too large' % (p, m.filename))
                        disks += list(amiga_disks_from(p, z.read(m), '%s:%s' % (p.name, m.filename)))
            elif p.is_file():
                if p.stat().st_size > MAX_INPUT:
                    raise ImportError_('%s: too large for a disk image' % p)
                disks += list(amiga_disks_from(p, p.read_bytes(), p.name))
            else:
                raise ImportError_('%s: not found' % p)
        except NotImplementedError:
            warn('%s: Python can\'t unpack this old zip format. Unpack it with'
                 ' another program, then pass the folder.' % p)
        except (ImportError_, zipfile.BadZipFile, OSError) as e:
            warn(str(e))
    return disks, dos_dirs, temps


def unpacked(data):
    u = amiga.depack(data)
    return u if u is not None else data


def import_amiga(lix, disks):
    games = {}
    for label, files in disks:
        g = identify(files)
        if g is None:
            warn('%s: not a disk of a game that this tool knows' % label)
            continue
        say('%s: %s, %d files' % (label, g[1], len(files)))
        games.setdefault(g, {}).update(files)
    done = []
    for (key, title, font_info), files in games.items():
        say('%s:' % title)
        base = lix / 'local' / 'originals' / key
        (base / 'files').mkdir(parents=True, exist_ok=True)
        for name, data in files.items():
            if '/' not in name and '\\' not in name and name not in ('.', '..'):
                (base / 'files' / name).write_bytes(data)
        # Raw level records: 2048 bytes each, 4 per LevelNNN file.
        lv = base / 'levels'
        n = 0
        for name in sorted(f for f in files if f.lower().startswith('level')):
            data = unpacked(files[name])
            if len(data) % 2048 == 0:
                lv.mkdir(exist_ok=True)
                for i in range(len(data) // 2048):
                    (lv / ('%s_%d.lvl' % (name.lower(), i))).write_bytes(
                        data[i * 2048:(i + 1) * 2048])
                    n += 1
        if n:
            say('    %d raw level records in %s' % (n, lv))
        if 'Icons' not in files:
            warn('%s: no `Icons\' picture; add the disk that has it' % title)
            continue
        icons = amiga.find_ilbm(unpacked(files['Icons']))
        code = unpacked(files['Code']) if 'Code' in files else None
        if font_info and code is None:
            warn('%s: no `Code\'; add the disk that has it for the menu font' % title)
        banks = {b: amiga.read_8svx_bank(unpacked(files[b]))
                 for b in ('BasicFX', 'FullFX') if b in files}
        if menutheme.amiga_theme(lix / 'local' / 'themes' / key, title, 'Amiga disks',
                                 icons, code, font_info, banks):
            done.append(key)
    return done, {key: files for (key, _, _), files in games.items()}


def import_dos(lix, dos_dirs, args):
    """Themes made, and [(name, level records)] of the DOS Christmas demos."""
    done, xmas_levels = [], []
    if not dos_dirs:
        return done, xmas_levels
    modlem = deps.ensure_modlem(lix, args.modlem, args.modlem_source)
    if modlem is None:
        warn('Skipping the DOS games: %s' % ', '.join(n for n, _ in dos_dirs))
        return done, xmas_levels
    for name, folder in dos_dirs:
        say('%s (DOS):' % name)
        try:
            bmps, levels, xmas = dos.menu_bitmaps(modlem, folder)
        except (ImportError_, OSError) as e:
            warn(str(e))
            continue
        key = ''.join(c if c.isalnum() else '-' for c in name.lower()).strip('-')
        key = key if key.startswith('dos') else 'dos-' + key
        while key in done:
            key += '-2'
        title = ('Xmas Lemmings demo (DOS, %s)' if xmas else 'Lemmings (DOS, %s)') % name
        if levels:
            lv = lix / 'local' / 'originals' / key / 'levels'
            lv.mkdir(parents=True, exist_ok=True)
            for lname, data in levels:
                (lv / (lname + '.lvl')).write_bytes(data)
            say('    %d raw level records in %s' % (len(levels), lv))
            if xmas:
                xmas_levels.append((name, [data for _, data in levels]))
        if menutheme.dos_theme(lix / 'local' / 'themes' / key, title, 'DOS files', bmps):
            done.append(key)
    return done, xmas_levels


def level_options(args):
    o = levelconv.Options()
    o.overtime = str(args.overtime)
    o.count2p = args.count_2p
    o.release2p = args.release_2p
    o.nuke2p = args.nuke_2p
    o.oneway = args.oneway
    o.music = 'off' if args.no_level_music else 'on'
    return o


def import_levels(lix, amiga_games, xmas_dos, args):
    """Convert the levels and tunes of the identified Amiga games.
    Returns (games with levels, games with tunes, ok)."""
    games = {key: levelsrc.GameFiles(key, files) for key, files in amiga_games.items()
             if key in levelsrc.SOURCES}
    lv, mu, ok = [], [], True
    if not games:
        return lv, mu, ok
    if not args.no_levels:
        say()
        say('Converting levels:')
        dos_recs = levels.match_dos(games, xmas_dos)
        lv, ok = levels.run(str(lix / 'local'), games, dos_recs, level_options(args))
    if not args.no_music:
        say()
        say('Converting tunes:')
        mu, mok = music.run(str(lix / 'local'), games)
        ok = ok and mok
    return lv, mu, ok


def main():
    deps.check_python()
    default_lix = Path(__file__).resolve().parents[2]
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--lix', type=Path, default=default_lix,
                    help='Lix folder (default: %(default)s)')
    ap.add_argument('--yes', action='store_true', help='agree to all questions')
    ap.add_argument('--modlem', help='path of a modlem program for DOS files')
    ap.add_argument('--modlem-source', help='modlem source folder or archive to build')
    sub = ap.add_subparsers(dest='cmd')
    sub.add_parser('doctor', help='show which inputs this computer can import')
    imp = sub.add_parser('import', help='import disk images, zips or game folders')
    imp.add_argument('inputs', nargs='+')
    imp.add_argument('--no-levels', action='store_true',
                     help='make the menu themes only, do not convert levels')
    imp.add_argument('--overtime', type=int, default=60, metavar='SECONDS',
                     help='two-player levels: overtime in seconds, #SECONDS in'
                          ' doc/formats/level.txt (default: %(default)s)')
    imp.add_argument('--count-2p', default='original', choices=['original', 'level', 'total', 'per-player'],
                     help='two-player levels: lix per player (default: %(default)s, see README.txt)')
    imp.add_argument('--release-2p', default='turns', choices=['turns', 'shared-only', 'simultaneous'],
                     help='two-player levels: how the hatches release (default: %(default)s)')
    imp.add_argument('--nuke-2p', default='all', choices=['all', 'lix'],
                     help='two-player levels: all = the nuke needs both players (default: %(default)s)')
    imp.add_argument('--oneway', default='drop', choices=['drop', 'overlay'],
                     help='one-way walls: drop, or draw their arrows without effect (default: %(default)s)')
    imp.add_argument('--no-level-music', action='store_true',
                     help='do not write the original tune into the levels ($MUSIC)')
    imp.add_argument('--no-music', action='store_true',
                     help='do not convert the tunes into modules (local/music/)')
    sub.add_parser('clean', help='remove the converted levels, tiles and tunes from local/')
    args = ap.parse_args()
    set_assume_yes(args.yes)
    lix = args.lix.resolve()
    if args.cmd == 'doctor':
        deps.doctor(lix, args.modlem)
        return 0
    if args.cmd not in ('import', 'clean'):
        ap.print_help()
        return 2
    if not (lix / 'data').is_dir():
        warn('%s does not look like a Lix folder (no data/), use --lix' % lix)
        return 2
    if args.cmd == 'clean':
        levels.clean(str(lix / 'local'))
        return 0
    if args.overtime <= 0:
        warn('--overtime must be more than 0 seconds')
        return 2
    disks, dos_dirs, temps = collect(args.inputs)
    try:
        themes, amiga_games = import_amiga(lix, disks)
        dos_themes, xmas_dos = import_dos(lix, dos_dirs, args)
        themes += dos_themes
        converted, tunes, levels_ok = import_levels(lix, amiga_games, xmas_dos, args)
    finally:
        for t in temps:
            t.cleanup()
    if not themes and not converted and not tunes:
        warn('No theme was made and nothing was converted.')
        return 1
    say()
    if themes:
        say('Menu themes: %s' % ', '.join(themes))
        say('    In Lix: Options -> Graphics -> Menu theme, or start: lix --theme=%s' % themes[0])
    if converted:
        say('Levels: %s' % ', '.join(levels.TITLES[s] for s in converted))
        say('    In Lix: Single player -> orig-<game>; two-player levels: Local Battle -> orig-<game>')
    if tunes:
        say('Tunes: %s' % ', '.join(levels.TITLES[s] for s in tunes))
        say('    Each converted level plays its original tune.')
    say('These files come from your own copy of the games. Keep them local.')
    if not levels_ok:
        warn('Some levels failed the check above; please report it.')
        return 1
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
    except Exception:  # Report, don't just die, and say where to look.
        traceback.print_exc()
        print('\nUnexpected error. Please report it with the text above.', file=sys.stderr)
        sys.exit(1)
