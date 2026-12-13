"""Music, input side: DMA Design's SoundPlayer tunes, their 8SVX instruments,
the instrument and tune tables in `leveldata`, and the intro tune inside
Lemmings' `main`.

Tune layout (bytes):
    0, 1  CIA-A timer A latch for the tick interrupt (low byte first)
    2     voice mask (bit n = Paula voice n plays this tune)
    3...  rows of 12 bytes: 4 voices x (note, instrument, command)
Each voice walks its own column with its own position: a voice that waits
doesn't consume rows. A row is processed every 6th tick.

Standard library only. Format knowledge, no game data. Nothing from the disks
is executed.
"""
import struct
from collections import namedtuple
from math import gcd

from .util import ImportError_

# Paula (PAL): period p plays 3546895 / p bytes per second.
PAULA_CLOCK = 3546895
# CIA E clock (PAL): the player's tick timer counts this.
CIA_CLOCK = 709379
# Amiga note periods (the ProTracker values, octaves 0-3) that the player
# uses, indexed by note - 1. Notes 1-3 are G#0, A-0, A#0; notes 4-39 are C-1
# to B-3. These are the standard Amiga tuning constants.
PERIODS = (1076, 1016, 960, 856, 808, 762, 720, 678, 640, 604, 570, 538, 508, 480, 453,
           428, 404, 381, 360, 339, 320, 302, 285, 269, 254, 240, 226, 214, 202, 190, 180,
           170, 160, 151, 143, 135, 127, 120, 113)
TICKS_PER_ROW = 6
# The tick routine rewrites all four voices' loop registers first and only then
# starts the pending notes; on the next tick it rewrites the loop registers
# first again. So a note's one-shot window is a little shorter than one tick.
# This delay decides how often a very short one-shot part repeats when it
# lasts almost exactly one tick.
DMA_START_LATENCY = 50e-6

# Offsets in the unpacked `leveldata`: the instrument table (12-byte entries:
# 11-byte name, byte 11 = $FF if the file is packed). The tune table follows
# it; its offset comes from the game code (levelsrc.read_code): 28-byte
# entries of a 12-byte name and 16 instrument-table indices (1-based, 0 =
# same as the previous slot). The table for the special levels follows the
# tune table at +$1DC.
SAMPLE_TABLE = 0x1D38
TABLE2_OFFSET = 0x1DC
TABLE1_ENTRIES = 17
TABLE2_ENTRIES = 8


class FormatError(ImportError_):
    pass


# --- 8SVX ----------------------------------------------------------------------

class Instrument:
    """One 8SVX instrument as the player loads it: only VHDR's oneShotHiSamples
    and repeatHiSamples count, each halved into a Paula word count; the loop
    starts at BODY + oneShotHiSamples. The 8SVX sample rate is ignored."""

    def __init__(self, name, body, one_shot, repeat):
        self.name = name
        self.body = body                 # signed 8-bit, as bytes
        self.one_shot = one_shot         # VHDR value, bytes
        self.repeat = repeat             # VHDR value, bytes
        self.len_words = one_shot >> 1
        self.loop_words = repeat >> 1
        # Paula ignores address bit 0, so an odd one-shot moves the loop start down by one.
        self.loop_start = one_shot & ~1

    def one_shot_bytes(self):
        return self.body[:2 * self.len_words].ljust(2 * self.len_words, b'\0')

    def loop_bytes(self):
        if not self.loop_words:
            return b''
        return self.body[self.loop_start:self.loop_start + 2 * self.loop_words].ljust(
            2 * self.loop_words, b'\0')


def _iff_chunks(data, pos, end):
    while pos + 8 <= end:
        tag, size = struct.unpack_from('>4sI', data, pos)
        yield pos, tag, data[pos + 8:min(pos + 8 + size, end)]
        pos += 8 + size + (size & 1)


def parse_8svx(form, name):
    if form[:4] != b'FORM' or form[8:12] != b'8SVX':
        raise FormatError('%s: not an 8SVX FORM' % name)
    size = struct.unpack_from('>I', form, 4)[0]
    parts = {}
    for _, tag, body in _iff_chunks(form, 12, min(len(form), 8 + size)):
        parts.setdefault(tag, body)
    if b'VHDR' not in parts or b'BODY' not in parts:
        raise FormatError('%s: 8SVX without VHDR or BODY' % name)
    one_shot, repeat = struct.unpack_from('>II', parts[b'VHDR'], 0)
    octaves, compression = parts[b'VHDR'][14], parts[b'VHDR'][15]
    if octaves != 1 or compression:
        raise FormatError('%s: multi-octave or compressed 8SVX is not supported' % name)
    return Instrument(name, bytes(parts[b'BODY']), one_shot, repeat)


def split_forms(data):
    """Offsets and bytes of consecutive FORMs in a bank file (e.g. `noises`)."""
    out, pos = [], 0
    while pos + 8 <= len(data) and data[pos:pos + 4] == b'FORM':
        size = struct.unpack_from('>I', data, pos + 4)[0]
        out.append((pos, data[pos:pos + 8 + size]))
        pos += 8 + size + (size & 1)
    return out


def instrument_from_file(data, name):
    forms = split_forms(data)
    if not forms:
        raise FormatError('instrument %s: no 8SVX data' % name)
    return parse_8svx(forms[0][1], name)


# --- leveldata ---------------------------------------------------------------------

class TuneEntry:
    def __init__(self, name, indices, slots, table, index):
        self.name = name
        self.indices = indices    # raw 16 bytes
        self.slots = slots        # slot 1..16 -> instrument name (None: not resolvable)
        self.table = table        # 1 = normal levels, 2 = special levels
        self.index = index


def read_tune_tables(ld, table1):
    """Instrument names and tune entries of an unpacked leveldata; table1 is
    the offset of the tune table in it."""
    if not SAMPLE_TABLE < table1 <= len(ld) - 28:
        raise FormatError('tune table outside leveldata')
    names = []
    for off in range(SAMPLE_TABLE, table1, 12):
        names.append(ld[off:off + 11].split(b'\0')[0].decode('latin1'))
    entries = []
    for table, base, count in ((1, table1, TABLE1_ENTRIES), (2, table1 + TABLE2_OFFSET, TABLE2_ENTRIES)):
        for i in range(count):
            e = ld[base + 28 * i: base + 28 * i + 28]
            if len(e) < 28:
                break
            name = e[:12].split(b'\0')[0].decode('latin1')
            idx = list(e[12:28])
            slots, prev = [], None
            for x in idx:
                if x:
                    prev = names[x - 1] if x - 1 < len(names) else None
                slots.append(prev)
            entries.append(TuneEntry(name, idx, slots, table, i))
    return names, entries


def find_tune_entry(entries, tune_name):
    for e in entries:
        if e.name == tune_name and all(s is not None for s in e.slots):
            return e
    return None


# --- the intro tune in Lemmings' main ------------------------------------------------

def find_intro(main):
    """main contains: lea list(pc),a0 ; jsr 8(a1)  (sample pointer list), then
    lea tune(pc),a2 ; moveq #1,d0 ; jsr $c(a1); before that the bank file is
    loaded with lea name(pc),a0 ; lea base.l,a1.
    Returns (tune_offset, list_offset, bank_name, bank_base) or None."""
    pat = bytes.fromhex('70014ea9000c')
    for pos in range(0, len(main) - 8, 2):
        if main[pos:pos + 2] == b'\x45\xfa' and main[pos + 4:pos + 10] == pat:
            tune = pos + 2 + struct.unpack_from('>h', main, pos + 2)[0]
            lst = None
            for q in range(pos - 2, max(0, pos - 64), -2):
                if main[q:q + 2] == b'\x41\xfa' and main[q + 4:q + 8] == bytes.fromhex('4ea90008'):
                    lst = q + 2 + struct.unpack_from('>h', main, q + 2)[0]
                    break
            bank = None
            for q in range(pos - 2, max(0, pos - 0x200), -2):
                if main[q:q + 2] == b'\x41\xfa' and main[q + 4:q + 6] == b'\x43\xf9':
                    nm = q + 2 + struct.unpack_from('>h', main, q + 2)[0]
                    base = struct.unpack_from('>I', main, q + 6)[0]
                    bank = (main[nm:nm + 16].split(b'\0')[0].decode('latin1'), base)
                    break
            if lst is not None and bank is not None:
                return tune, lst, bank[0], bank[1]
    return None


def intro_instruments(main, bank_files):
    """(tune offset in main, [Instrument]) for the intro. bank_files(name) ->
    bytes of the bank file that main loads (`noises`). Every pointer of the
    list must hit the start of a FORM in that file."""
    found = find_intro(main)
    if not found:
        raise FormatError('intro tune not found in `main\'')
    tune_off, list_off, bank_name, base = found
    bank = bank_files(bank_name)
    forms = {off: form for off, form in split_forms(bank)}
    slots = []
    pos = list_off
    while True:
        ptr = struct.unpack_from('>I', main, pos)[0]
        pos += 4
        if ptr == 0:
            break
        off = ptr - base
        if off not in forms:
            raise FormatError('intro sample pointer $%X is not a FORM start in %s' % (ptr, bank_name))
        slots.append(parse_8svx(forms[off], '%s#%02d' % (bank_name, len(slots) + 1)))
    return tune_off, slots


# --- tune decoding: per-voice event streams -> row timeline ----------------------------

Event = namedtuple('Event', 'row voice kind value')
# kinds: 'note' (value = (note, instrument)), 'vol' (0..63), 'cut', 'slide' ((dir, speed)),
#        'filter' (True = filter on), 'hold' (bool), 'adk' (cmd byte)

MAX_STEPS = 200000


def classify(cmd):
    if cmd == 0:
        return 'nop', None
    if cmd == 1:
        return 'filter', False
    if cmd == 2:
        return 'filter', True
    if 3 <= cmd <= 0x42:
        return 'vol', cmd - 3
    if cmd == 0x43:
        return 'cut', None
    if 0x57 <= cmd <= 0x89:
        return 'wait', cmd - 0x56
    if 0xA7 <= cmd <= 0xB0:
        return 'slide', ('up', cmd - 0xA6)
    if 0xB1 <= cmd <= 0xBA:
        return 'slide', ('down', cmd - 0xB0)
    if 0xBB <= cmd <= 0xCE:
        return 'flag', cmd - 0xBB
    if cmd == 0xCF:
        return 'hold', True
    if cmd == 0xD0:
        return 'hold', False
    if cmd == 0xD1:
        return 'flag', 'clear-all'
    if 0xD2 <= cmd <= 0xDB:
        return 'loopstart', cmd - 0xD1
    if cmd == 0xDC:
        return 'loopend', None
    if cmd == 0xDD:
        return 'halt', None
    if cmd == 0xDE:
        return 'restart', None
    if 0xDF <= cmd <= 0xE4 or 0xF9 <= cmd <= 0xFD:
        return 'adk', cmd
    if 0xE5 <= cmd <= 0xF8:
        return 'flag', -(cmd - 0xE5)
    return 'nop', None     # $44-$56, $8A-$A6, $FE, $FF: no effect


class Tune:
    def __init__(self, data, name):
        if len(data) < 15:
            raise FormatError('%s: too short' % name)
        self.name = name
        self.data = data
        self.timer = data[0] | data[1] << 8
        self.mask = data[2]
        if self.timer == 0 or self.timer == 0xFFFF:
            raise FormatError('%s: no tick timer in the header' % name)

    def cell(self, pos, voice):
        off = 3 + 12 * pos + 3 * voice
        if off + 3 > len(self.data):
            raise FormatError('%s: voice %d reads past the end (row %d)' % (self.name, voice, pos))
        return self.data[off], self.data[off + 1], self.data[off + 2]

    def voice_stream(self, voice):
        """Walk one voice like the player does: (events, length_rows, end, info);
        events are (row_time, kind, value); end is 'restart' or 'halt'."""
        events, info = [], {'rows_read': 0, 'max_pos': 0}
        pos, t = 0, 0
        loop_count, loop_ret = 0xFF, None
        for _ in range(MAX_STEPS):
            note, ins, cmd = self.cell(pos, voice)
            info['rows_read'] += 1
            info['max_pos'] = max(info['max_pos'], pos)
            kind, val = classify(cmd)
            if note:
                if not 1 <= note <= len(PERIODS):
                    raise FormatError('%s: voice %d row %d: note %d is outside the period table'
                                      % (self.name, voice, pos, note))
                if not 1 <= ins <= 16:
                    raise FormatError('%s: voice %d row %d: instrument %d' % (self.name, voice, pos, ins))
                events.append((t, 'note', (note, ins)))
            dur = 1
            if kind == 'wait':
                dur = val
            elif kind in ('vol', 'slide', 'filter', 'hold', 'adk'):
                events.append((t, kind, val))
            elif kind == 'cut':
                # The note set-up of the same row runs first and leaves a pending start,
                # which the next tick performs anyway: a cut in a note row has no effect.
                if not note:
                    events.append((t, 'cut', None))
            elif kind == 'loopstart':
                if loop_count == 0xFF:
                    loop_ret, loop_count = pos, val
            elif kind == 'loopend':
                if loop_count == 0:
                    loop_count = 0xFF
                elif loop_ret is not None:
                    loop_count -= 1
                    pos = loop_ret
            elif kind == 'halt':
                return events, t + 1, 'halt', info
            elif kind == 'restart':
                return events, t + 1, 'restart', info
            t += dur
            pos += 1
        raise FormatError('%s: voice %d does not end' % (self.name, voice))

    def timeline(self):
        """(events sorted by row, song_rows, loops, per_voice_info) over one
        period of the whole song: if voices restart after different lengths,
        the period is their least common multiple."""
        streams = {}
        for v in range(4):
            if self.mask >> v & 1:
                streams[v] = self.voice_stream(v)
        if not streams:
            raise FormatError('%s: no voice enabled' % self.name)
        lengths = [s[1] for s in streams.values()]
        loops = all(s[2] == 'restart' for s in streams.values())
        if loops:
            total = 1
            for n in lengths:
                total = total * n // gcd(total, n)
        else:
            total = max(lengths)
        events = []
        for v, (evs, length, end, _) in streams.items():
            reps = total // length if end == 'restart' else 1
            for r in range(reps):
                for t, kind, val in evs:
                    events.append(Event(r * length + t, v, kind, val))
        events.sort(key=lambda e: (e.row, e.voice))
        info = {v: dict(length=s[1], end=s[2], **s[3]) for v, s in streams.items()}
        return events, total, loops, info
