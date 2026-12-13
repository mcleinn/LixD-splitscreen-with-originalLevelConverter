"""Optional external tools, found or installed on request.

The Amiga import needs nothing but Python. The DOS import uses modlem
(https://davidgow.net/hacks/modlem.html, by David Gow, GPL), a Rust program
that unpacks the DOS games' main.dat. We never download or run anything
without asking. We install only into the Lix folder's local/, never system-wide.
"""
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from pathlib import Path

from .util import ImportError_, ask, say, warn

MIN_PYTHON = (3, 8)
BUILD_TIMEOUT = 30 * 60  # seconds


def check_python():
    if sys.version_info < MIN_PYTHON:
        raise SystemExit('Python %d.%d or newer is required, this is %s.'
                         % (MIN_PYTHON + (sys.version.split()[0],)))


def tools_dir(lix):
    return lix / 'local' / 'originals' / 'tools'


def _exe(name):
    return name + ('.exe' if os.name == 'nt' else '')


def _works(path):
    try:
        r = subprocess.run([str(path)], capture_output=True, timeout=30)
        text = (r.stdout + r.stderr).decode('latin1', 'replace').lower()
        return 'extract-dat' in text or 'usage' in text
    except (OSError, subprocess.SubprocessError):
        return False


def find_modlem(lix, explicit=None):
    """Path of a working modlem, or None. Order: --modlem, $LIX_MODLEM,
    local/originals/tools/bin/, PATH."""
    for cand in (explicit, os.environ.get('LIX_MODLEM'),
                 tools_dir(lix) / 'bin' / _exe('modlem'), shutil.which('modlem')):
        if cand and Path(cand).is_file() and _works(cand):
            return Path(cand)
    return None


def find_cargo():
    cargo = shutil.which('cargo')
    if cargo:
        return cargo
    home = Path(os.environ.get('CARGO_HOME', Path.home() / '.cargo')) / 'bin' / _exe('cargo')
    return str(home) if home.is_file() else None


def _safe_extract(archive, dest):
    """Unpack a source archive without letting paths escape (dest)."""
    dest = dest.resolve()
    if zipfile.is_zipfile(archive):
        with zipfile.ZipFile(archive) as z:
            for m in z.infolist():
                target = (dest / m.filename).resolve()
                if dest not in target.parents and target != dest:
                    raise ImportError_('unsafe path in archive: %s' % m.filename)
            z.extractall(dest)
    elif tarfile.is_tarfile(archive):
        with tarfile.open(archive) as t:
            for m in t.getmembers():
                target = (dest / m.name).resolve()
                if (dest not in target.parents and target != dest) or m.issym() or m.islnk():
                    raise ImportError_('unsafe entry in archive: %s' % m.name)
            t.extractall(dest)
    else:
        raise ImportError_('%s is neither a folder nor a .zip/.tar.gz archive' % archive)


def ensure_modlem(lix, explicit=None, source=None):
    """A working modlem, installed on request; None if unavailable."""
    found = find_modlem(lix, explicit)
    if found:
        return found
    say('The DOS import needs modlem, a free tool by David Gow that unpacks')
    say('the DOS games\' main.dat. It is not installed.')
    say('  Get its source from https://davidgow.net/hacks/modlem.html')
    if source is None:
        say('  Then run this again with --modlem-source <folder or archive>,')
        say('  or put a built modlem on your PATH, or set LIX_MODLEM.')
        return None
    source = Path(source)
    cargo = find_cargo()
    if not cargo:
        say('Building modlem needs Rust (cargo), which is not installed.')
        say('  Install Rust from https://rustup.rs, open a new terminal,')
        say('  and run this again.')
        return None
    dest = tools_dir(lix)
    if not ask('Build modlem from %s with %s and install it into %s?'
               % (source, cargo, dest / 'bin')):
        return None
    dest.mkdir(parents=True, exist_ok=True)
    log = dest / 'modlem-build.log'
    with tempfile.TemporaryDirectory(dir=dest) as tmp:
        src = Path(tmp) / 'src'
        if source.is_dir():
            shutil.copytree(source, src, ignore=shutil.ignore_patterns('target', '.git'))
        else:
            src.mkdir()
            _safe_extract(source, src)
        manifests = sorted(src.rglob('Cargo.toml'), key=lambda p: len(p.parts))
        if not manifests:
            warn('No Cargo.toml in %s' % source)
            return None
        say('Building modlem, this may take a few minutes. Log: %s' % log)
        try:
            with open(log, 'wb') as lf:
                subprocess.run([cargo, 'build', '--release', '--manifest-path',
                                str(manifests[0]), '--target-dir', str(dest / 'build')],
                               stdout=lf, stderr=subprocess.STDOUT, check=True,
                               timeout=BUILD_TIMEOUT)
        except (OSError, subprocess.SubprocessError) as e:
            warn('Building modlem failed (%s). See %s' % (e, log))
            return None
    built = dest / 'build' / 'release' / _exe('modlem')
    if not built.is_file():
        warn('The build produced no %s. See %s' % (built.name, log))
        return None
    (dest / 'bin').mkdir(exist_ok=True)
    shutil.copy2(built, dest / 'bin' / built.name)
    found = find_modlem(lix)
    if found:
        say('Installed modlem: %s' % found)
    else:
        warn('modlem was built but does not run. See %s' % log)
    return found


def doctor(lix, explicit_modlem=None):
    """Print what is available."""
    say('Python %s: OK (need %d.%d+)' % ((sys.version.split()[0],) + MIN_PYTHON))
    say('Lix folder: %s %s' % (lix, 'OK' if (lix / 'data').is_dir() else '(no data/ folder?)'))
    say('Amiga import (IPF, ADF): built in, nothing to install.')
    m = find_modlem(lix, explicit_modlem)
    say('DOS import, modlem: %s' % (m or 'not found (optional, see --modlem-source)'))
    if not m:
        say('Rust/cargo, to build modlem: %s' % (find_cargo() or 'not found (https://rustup.rs)'))
