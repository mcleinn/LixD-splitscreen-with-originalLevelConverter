"""Music: the original games' tunes -> Impulse Tracker modules (.it) that Lix
plays, one per tune, named as the game names it, in local/music/orig-<game>/.

Pitch: Paula plays period p at 3546895 / p bytes per second; each player note
gets the IT note of its semitone and a C5Speed that sounds at exactly Paula's
rate. Time: the module's tempo follows the player's CIA tick timer, dithered
per row so that the module keeps the original's time. Samples: stored 4 times
linearly upsampled as 16-bit, so that band-limiting players (like Lix's)
sound like the linear interpolation of PC players of Amiga music.
Loudness: each module's mix volume comes from the peak of a model of the
original player (tunepeak.py).

Standard library only. Format knowledge, no game data.
"""
import math
import sys
from collections import defaultdict

from . import tunepeak
from .itfile import CMD_S, CMD_T, ITSample, check_it, it_bytes
from .tunefmt import CIA_CLOCK, DMA_START_LATENCY, PAULA_CLOCK, PERIODS, TICKS_PER_ROW, FormatError

IT_C5 = 60                   # IT note C-5; the player's C-2 (period 428) is mapped onto it
CHANNELS = 5                 # 4 Paula voices + 1 control channel (tempo)
CONTROL = 4
VOICE_SIDE = {0: 'L', 1: 'R', 2: 'R', 3: 'L'}   # Paula: voices 0 and 3 left, 1 and 2 right


def semitone_of(period):
    """Semitones above ProTracker C-2 (period 428)."""
    return round(12 * math.log2(428 / period))


def pitch_mapping():
    """IT note and exact C5Speed per player note.

    Paula plays period p at 3546895/p bytes per second (PAL). With linear slides an IT
    sample plays note N at C5Speed * 2^((N-60)/12). Each player note k gets the IT note of
    its ProTracker semitone, and the C5Speed that makes that note sound at exactly Paula's
    rate. The period table is not equal-tempered (ProTracker rounding), so different notes
    need slightly different C5Speeds (spread +-4 cents); convert_tune groups them.
    """
    semis = [semitone_of(p) for p in PERIODS]
    if len(set(semis)) != len(semis):
        raise FormatError('period table maps two notes to one semitone')
    notes, c5 = {}, {}
    for k, (p, s) in enumerate(zip(PERIODS, semis), 1):
        notes[k] = IT_C5 + s
        c5[k] = PAULA_CLOCK / p / 2 ** (s / 12)
    return notes, c5


def group_by_c5(notes, c5, tol_cents):
    """Greedy groups of notes whose exact C5Speeds lie within tol_cents of each other."""
    groups, cur = [], []
    for k in sorted(notes, key=lambda k: c5[k]):
        if cur and 1200 * math.log2(c5[k] / c5[cur[0]]) > tol_cents:
            groups.append(cur)
            cur = []
        cur.append(k)
    if cur:
        groups.append(cur)
    out = []
    for g in groups:
        hz = round(math.sqrt(c5[g[0]] * c5[g[-1]]))
        out.append((hz, g, max(abs(1200 * math.log2(hz / c5[k])) for k in g)))
    return out


class Options:
    separation = 100
    tempo_dither = True
    rows_per_pattern = 64
    mix_rate = 44100       # rate the dither assumes; 0 = ideal (unquantised) ticks
    pitch_tolerance = 0.5  # cents: notes of one sample share a copy within this spread
    oversample = 4         # store samples K times linearly upsampled (1 = off), see below


# Decoder output peak per unit of model peak (one voice at full scale and volume 64 = 1.0)
# at IT mix volume 48, as measured through Lix's Allegro/libopenmpt decoder: 0.51-0.69.
# Rounded up so that no tune clips. A calibration of the decoder, not of the games.
OPENMPT_PER_MODEL_UNIT_AT_MV48 = 0.7
TARGET_PEAK = 0.85


def mix_volume_for(tune, slots, rows):
    """IT mix volume (MV, linear in libopenmpt) so the louder stereo side of one loop
    peaks near TARGET_PEAK, from the model's peak (tunepeak)."""
    peak = tunepeak.loop_peak(tune.data, slots, rows)
    if peak <= 0:
        return 48, 0.0
    mv = int(48 * TARGET_PEAK / (OPENMPT_PER_MODEL_UNIT_AT_MV48 * peak))
    return max(16, min(128, mv)), float(peak)


def module_tick_seconds(bpm, rate):
    """Tick length as libopenmpt plays a module: it truncates each tick to whole output
    samples (measured: 48 kHz, tempo 122 -> 983 samples, not 983.6)."""
    if not rate:
        return 2.5 / bpm
    return math.floor(rate * 2.5 / bpm) / rate


def tempo_plan(tune, rows):
    """Module speed and per-row BPM so that the module's time follows the CIA timer."""
    tick = tune.timer / CIA_CLOCK
    bpm_exact = 2.5 / tick
    if bpm_exact <= 255:
        speed, tick_factor = 6, 1
    else:
        speed, tick_factor = 3, 2            # one module tick = two player ticks
    target = bpm_exact / tick_factor
    if not 32 <= target <= 255:
        raise FormatError(f'{tune.name}: tempo {bpm_exact:.2f} BPM cannot be expressed')
    row_s = TICKS_PER_ROW * tick
    plan, t_mod = [], 0.0
    lo = math.floor(target)
    cands = sorted({max(32, min(255, b)) for b in (lo - 1, lo, lo + 1, lo + 2)})
    rate = Options.mix_rate
    for r in range(rows):
        if Options.tempo_dither:
            b = min(cands, key=lambda b: abs(t_mod + speed * module_tick_seconds(b, rate)
                                             - (r + 1) * row_s))
        else:
            b = max(32, min(255, round(target)))
        plan.append(b)
        t_mod += speed * module_tick_seconds(b, rate)
    return dict(speed=speed, tick_factor=tick_factor, bpm_exact=bpm_exact, plan=plan,
                module_seconds=t_mod, exact_seconds=rows * row_s, tick_seconds=tick,
                mix_rate=rate)


def repeats_before_loop(inst, period, tick_s):
    """How often Paula plays the one-shot part before the player's loop registers arrive.

    The player starts DMA at tick T+1 with location/length = one-shot part and only writes
    the loop part (or its silent 2-byte buffer) at tick T+2. Each time the one-shot block
    ends before that, Paula reloads the still-unchanged registers and plays it again.
    """
    l1 = 2 * inst.len_words
    if l1 == 0:
        return 0
    x = (tick_s - DMA_START_LATENCY) * (PAULA_CLOCK / period) / l1
    return max(1, math.ceil(x - 1e-9))


def oversampled(data, loop_start, loop_len, k):
    """Sample data upsampled k times by linear interpolation, as 16-bit (value * 256).

    Players of Amiga music on PCs interpolate linearly between sample bytes. Lix's libopenmpt interpolates
    with a windowed sinc and so removes the treble that linear interpolation keeps
    (measured: up to 6 dB less at 8 kHz, 10-30 dB less above). Linear interpolation equals
    "upsample linearly, then play band-limited", so storing the linearly upsampled data
    makes any band-limiting player reproduce the linear-interpolation sound. The last
    frame interpolates towards the loop start (looped) or towards 0 (one-shot).
    Returns (bytes, loop_start * k, loop_len * k)."""
    if k <= 1:
        return data, loop_start, loop_len, False
    import array
    x = [b - 256 if b > 127 else b for b in data]
    nxt = x[loop_start] if loop_len else 0
    out = array.array('h')
    for i, v in enumerate(x):
        w = x[i + 1] if i + 1 < len(x) else nxt
        for j in range(k):
            out.append((v * (k - j) + w * j) * 256 // k)
    if out.itemsize != 2:
        raise FormatError('no 16-bit array type')
    if sys.byteorder != 'little':
        out.byteswap()
    return out.tobytes(), loop_start * k, loop_len * k, True


def build_samples(tune, slots, events, tp, approx, counts):
    """One IT sample per (slot, one-shot repeat count, C5Speed group)."""
    notes_map, c5 = pitch_mapping()
    usage = defaultdict(set)
    for e in events:
        if e.kind == 'note':
            note, slot = e.value
            if slot not in slots:
                raise FormatError(f'{tune.name}: instrument slot {slot} has no sample')
            usage[slot].add(note)
    tol = Options.pitch_tolerance
    while True:
        plan = []
        for slot in sorted(usage):
            src = slots[slot]
            by_n = defaultdict(list)
            for note in usage[slot]:
                by_n[repeats_before_loop(src, PERIODS[note - 1], tp['tick_seconds'])].append(note)
            if 0 in by_n:
                approx.append(f'slot {slot} ({src.name}) has an empty one-shot part: the player '
                              'never starts it; those notes only silence the voice')
            for n in sorted(k for k in by_n if k > 0):
                for hz, group, err in group_by_c5(by_n[n], c5, tol):
                    plan.append((slot, n, hz, group, err))
        if len(plan) <= 99:
            break
        tol *= 2
    if tol != Options.pitch_tolerance:
        approx.append(f'more than 99 sample copies needed; pitch tolerance widened to {tol} cents')
    samples, which, report = [], {}, []
    for slot, n, hz, group, err in plan:
        src = slots[slot]
        one, loop = src.one_shot_bytes(), src.loop_bytes()
        k = Options.oversample
        data, ls, ll, b16 = oversampled(one * n + loop, len(one) * n, len(loop), k)
        samples.append(ITSample(f'{slot:02d} {src.name}' + (f' x{n}' if n > 1 else '') + f' {hz}',
                                data, hz * max(1, k), loop_start=ls, loop_len=ll, bits16=b16))
        for k in group:
            which[(slot, k)] = len(samples)
        report.append(dict(it=len(samples), slot=slot, sample=src.name, one_shot=src.one_shot,
                           repeat=src.repeat, oneshot_plays=n, c5speed=hz, notes=group,
                           max_pitch_error_cents=err))
        if n > 1:
            counts['oneshot_repeat_variants'] += 1
    return samples, which, report, notes_map, tol


def convert_tune(tune, slots, label):
    """slots: dict slot -> Instrument. Returns (.it bytes, report dict)."""
    events, rows, loops, info = tune.timeline()
    tp = tempo_plan(tune, rows)
    sep = max(0, min(100, Options.separation)) / 100
    pan = {'L': round(32 - 32 * sep), 'R': round(32 + 32 * sep)}
    approx = []
    counts = defaultdict(int)
    samples, which, smp_report, notes_map, tol = build_samples(tune, slots, events, tp, approx,
                                                               counts)

    # --- cells: (note, sample, volume, command, parameter)
    cells = [[[None, 0, None, 0, 0] for _ in range(CHANNELS)] for _ in range(rows)]
    cut_rows = set()                    # (row, voice): Paula DMA goes off at this row tick
    vol = {v: 0 for v in range(4)}      # the player clears the voice volume when a song starts
    sounding = {v: False for v in range(4)}
    by_cell = defaultdict(list)
    for e in events:
        by_cell[(e.row, e.voice)].append(e)
    for (r, v) in sorted(by_cell):
        evs = by_cell[(r, v)]
        for e in evs:
            if e.kind == 'vol':
                vol[v] = e.value
            elif e.kind == 'slide':
                counts['slides'] += 1
            elif e.kind == 'filter':
                counts['filter_on' if e.value else 'filter_off'] += 1
            elif e.kind in ('hold', 'adk'):
                counts[e.kind] += 1
        note_ev = next((e for e in evs if e.kind == 'note'), None)
        cell = cells[r][v]
        if note_ev:
            note, slot = note_ev.value
            cut_rows.add((r, v))
            if (slot, note) not in which:          # empty one-shot: DMA off, nothing starts
                sounding[v] = False
            else:
                cell[0] = notes_map[note]
                cell[1] = which[(slot, note)]
                cell[2] = vol[v]
                sounding[v] = True
                counts['notes'] += 1
        elif any(e.kind == 'cut' for e in evs):
            cut_rows.add((r, v))
            sounding[v] = False
            counts['cuts'] += 1
        elif any(e.kind == 'vol' for e in evs):
            if sounding[v]:
                counts['vol_without_note'] += 1
                cell[2] = vol[v]
    cut_param = 0xC5 if tp['speed'] == 6 else 0xC2
    for (r, v) in cut_rows:
        q = r - 1
        if q < 0:
            if not loops:
                continue
            q = rows - 1
        cells[q][v][3], cells[q][v][4] = CMD_S, cut_param
    # control channel: tempo
    prev = None
    for r, b in enumerate(tp['plan']):
        if b != prev or r == 0:
            cells[r][CONTROL][3], cells[r][CONTROL][4] = CMD_T, b
            prev = b

    # --- patterns and orders
    rpp = Options.rows_per_pattern
    patterns, orders, seen = [], [], {}
    for start in range(0, rows, rpp):
        chunk = [[tuple(c) for c in row] for row in cells[start:start + rpp]]
        key = tuple(tuple(row) for row in chunk)
        if key not in seen:
            seen[key] = len(patterns)
            patterns.append(chunk)
        orders.append(seen[key])
    title = f'{label}'
    pans = [pan[VOICE_SIDE[v]] for v in range(4)] + [32]
    mix_volume, model_peak = mix_volume_for(tune, slots, rows)
    data = it_bytes(title, pans, [64] * CHANNELS, patterns, orders, tp['speed'],
                    tp['plan'][0], samples, mix_volume=mix_volume)
    summary = check_it(data)

    # --- approximations specific to this tune
    if tp['tick_factor'] == 2:
        approx.append(f'tempo {tp["bpm_exact"]:.2f} BPM is above the format\'s 255: module runs speed 3 '
                      f'at ~{tp["bpm_exact"] / 2:.2f} BPM (one module tick = two player ticks); '
                      'note cuts and the 1-tick gap before each note land 1 player tick early '
                      f'({1000 * tp["tick_seconds"]:.1f} ms)')
    if counts['vol_without_note']:
        approx.append(f'{counts["vol_without_note"]} volume command(s) without a note: applied at '
                      'module tick 0 of the row = 1 player tick later than the player '
                      '(only audible if a note is sounding)')
    if counts['slides']:
        approx.append(f'{counts["slides"]} volume slide(s): NOT converted exactly')
    if counts['filter_on']:
        approx.append('LED filter switched on: module players have no LED filter')
    if counts['hold'] or counts['adk']:
        approx.append(f'hold ({counts["hold"]}) / ADKCON modulation ({counts["adk"]}) commands '
                      'ignored')
    if not loops:
        approx.append('the tune halts instead of restarting; the module ends there')
    used_notes = sorted({e.value[0] for e in events if e.kind == 'note'})
    tempo_dev_ppm = 1e6 * (tp['module_seconds'] / tp['exact_seconds'] - 1)
    rep = dict(
        tune=tune.name, title=title, bytes=len(data), it=summary,
        timer=tune.timer, mask=tune.mask, voices=[v for v in range(4) if tune.mask >> v & 1],
        rows=rows, loops=loops, voice_info={str(k): v for k, v in info.items()},
        tick_ms=1000 * tp['tick_seconds'], bpm_exact=tp['bpm_exact'], speed=tp['speed'],
        bpm_used=sorted(set(tp['plan'])), seconds_per_loop=tp['exact_seconds'],
        dither_rate=tp['mix_rate'],
        module_seconds_per_loop=tp['module_seconds'], tempo_deviation_ppm=tempo_dev_ppm,
        notes_used=used_notes, pitch_tolerance_cents=tol, mix_volume=mix_volume,
        model_peak=model_peak,
        max_pitch_error_cents=max((x['max_pitch_error_cents'] for x in smp_report), default=0),
        samples=smp_report, counts=dict(counts), approximations=approx,
        slots={str(k): v.name for k, v in sorted(slots.items())})
    return data, rep
