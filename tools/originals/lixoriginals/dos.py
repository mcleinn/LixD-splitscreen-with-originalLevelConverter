"""DOS side: the main-menu graphics in main.dat, via modlem.

modlem runs in a temporary copy of the game's .DAT files; we read its BMPs.
We never run anything that came with the game.
"""
import shutil
import subprocess
import tempfile
from pathlib import Path

from .util import ImportError_, read_bmp, say

MENU_BMPS = ('menu_background', 'menu_logo', 'menu_sndbutton', 'menu_rating',
             'menuanim_menufont')


def find_main_dat(folder):
    for p in Path(folder).rglob('*'):
        if p.is_file() and p.name.lower() == 'main.dat':
            return p
    return None


def is_xmas(game_dir):
    """The Christmas demos have one level file and no oddtable.dat."""
    names = {p.name.lower() for p in game_dir.iterdir() if p.is_file()}
    levels = [n for n in names if n.startswith('level') and n.endswith('.dat')]
    return 'oddtable.dat' not in names and len(levels) <= 1


def run_modlem(modlem, args, cwd):
    r = subprocess.run([str(modlem)] + args, cwd=str(cwd), capture_output=True, timeout=300)
    if r.returncode != 0:
        raise ImportError_('modlem %s failed: %s' % (' '.join(args),
                           (r.stderr or r.stdout).decode('latin1', 'replace').strip()[:300]))


def menu_bitmaps(modlem, game_dir):
    """{name: (w, h, pal, rows)} of the DOS menu graphics, and level sections."""
    main = find_main_dat(game_dir)
    if main is None:
        raise ImportError_('no main.dat in %s' % game_dir)
    game_dir = main.parent
    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp)
        for p in game_dir.iterdir():
            if p.is_file() and p.suffix.lower() == '.dat':
                shutil.copyfile(p, stage / p.name.lower())
        run_modlem(modlem, ['extract-dat', 'main'], stage)
        run_modlem(modlem, ['extract-main'] + (['--xmas'] if is_xmas(game_dir) else []), stage)
        out = {}
        for name in MENU_BMPS:
            f = stage / (name + '.bmp')
            if f.is_file():
                out[name] = read_bmp(f)
        levels = []
        for lvl in sorted(stage.glob('level*.dat')):
            try:
                run_modlem(modlem, ['extract-dat', lvl.stem], stage)
            except ImportError_ as e:
                say('    %s' % e)
                continue
            for sec in sorted(stage.glob(lvl.stem + '.[0-9][0-9][0-9]')):
                data = sec.read_bytes()
                if len(data) == 2048:
                    levels.append(('%s_%s' % (lvl.stem, sec.suffix[1:]), data))
    return out, levels, is_xmas(game_dir)
