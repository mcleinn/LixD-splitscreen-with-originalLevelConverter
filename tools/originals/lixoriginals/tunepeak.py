"""Music: the peak level of one loop of a tune, from a model of the original
replay routine and of Paula's four DMA voices. The converter sets each
module's mix volume from it, so that all tunes play about equally loud.

The model steps the routine's sub-steps per tick:
  1. per voice: unless 'hold', write the loop part (or the 2-byte silence
     buffer) to AUDxLC/AUDxLEN; step the volume slide
  2. per voice: if a note is pending, write AUDxLC/LEN/VOL/PER, DMA on
  3. row counter: a row is processed every 6th tick
  4. on a row tick, per voice: advance the track unless waiting, read (note,
     instrument, command); a note switches DMA off and prepares the start;
     then the command runs
Paula latches LC/LEN when DMA goes on and again whenever a block ends. The
output is the 8-bit sample times volume/64, resampled by linear
interpolation; voices 0 and 3 left, 1 and 2 right.

Rendering every output sample in Python is slow. The peak is exact anyway:
each tick first gets a cheap upper bound (the largest sample byte that the
tick reads, times its volume); only ticks whose bound can beat the largest
exact value found so far are rendered sample by sample, with the same
floating-point operations in the same order as a full render.

Standard library only.
"""
import math

from .tunefmt import CIA_CLOCK, DMA_START_LATENCY, PAULA_CLOCK, PERIODS

SILENCE = ('silence', 0)
RATE = 22050
_ABS = bytes(b if b < 128 else 256 - b for b in range(256))


class _Track:
    def __init__(self, start):
        self.ptr = start
        self.ret = start
        self.start = start
        self.count = 0xFF
        self.wait = 0


class _Voice:
    def __init__(self):
        self.ptr = SILENCE
        self.len = 0
        self.period = 0
        self.vol = 0
        self.track = None
        self.sample = None
        self.loop_ptr = SILENCE
        self.loop_len = 0
        self.note = 0
        self.ins = 0
        self.cmd = 0
        self.hold = False
        self.slide_down = False
        self.slide_speed = 0
        self.slide_cnt = 0
        self.fade_lock = False


class _Paula:
    __slots__ = ('lc', 'len', 'vol', 'per', 'dma', 'cur', 'pos')

    def __init__(self):
        self.lc = SILENCE
        self.len = 1
        self.vol = 0
        self.per = 428
        self.dma = False
        self.cur = None
        self.pos = 0.0

    def copy(self):
        c = _Paula()
        for k in _Paula.__slots__:
            setattr(c, k, getattr(self, k))
        return c


class Player:
    def __init__(self, tune, slots):
        """tune: bytes (header + rows). slots: dict 1..16 -> Instrument."""
        self.tune = tune
        self.timer = tune[0] | tune[1] << 8
        self.mask = tune[2]
        self.buffers = {'silence': b'\0\0\0\0'}
        self.samples = {}
        for n, inst in slots.items():
            key = 'slot%d' % n
            self.buffers[key] = inst.body + b'\0' * 4
            self.samples[n] = dict(ptr=(key, 0), len=inst.one_shot >> 1,
                                   loop_ptr=(key, inst.one_shot), loop_len=inst.repeat >> 1)
        self.abs = {k: v.translate(_ABS) for k, v in self.buffers.items()}
        self.voices = [_Voice() for _ in range(4)]
        self.paula = [_Paula() for _ in range(4)]
        self.counter = 0
        for v in range(4):
            if self.mask >> v & 1:
                self.voices[v].track = _Track(-1)

    def cell(self, row, v):
        off = 3 + 12 * row + 3 * v
        return self.tune[off], self.tune[off + 1], self.tune[off + 2]

    def tick(self):
        for v, vc in enumerate(self.voices):
            pv = self.paula[v]
            if not vc.hold:
                if vc.loop_len:
                    pv.lc, pv.len = vc.loop_ptr, vc.loop_len
                else:
                    pv.lc, pv.len = SILENCE, 1
            if vc.slide_speed:
                vc.slide_cnt = (vc.slide_cnt - 1) & 0xFF
                if vc.slide_cnt == 0:
                    vc.slide_cnt = vc.slide_speed
                    if vc.slide_down:
                        if vc.vol == 0:
                            vc.slide_speed = 0
                        else:
                            vc.vol -= 1
                            pv.vol = vc.vol
                    else:
                        if vc.vol == 0x3F:
                            vc.slide_speed = 0
                        else:
                            vc.vol += 1
                            pv.vol = vc.vol
        for v, vc in enumerate(self.voices):
            if vc.len:
                pv = self.paula[v]
                pv.lc, pv.len, pv.vol, pv.per = vc.ptr, vc.len, vc.vol, vc.period
                was = pv.dma
                pv.dma = True
                if not was:
                    pv.cur = (pv.lc, pv.len)
                    pv.pos = -DMA_START_LATENCY * PAULA_CLOCK / pv.per
                vc.len = 0
        if self.counter == 0:
            self.counter = 5
            row_tick = False
        else:
            self.counter -= 1
            row_tick = self.counter == 0
        if row_tick:
            self.row()

    def row(self):
        for vc in self.voices:
            tr = vc.track
            if tr is None:
                continue
            if tr.wait:
                tr.wait -= 1
                if tr.wait:
                    continue
            tr.ptr += 1
        for v, vc in enumerate(self.voices):
            tr = vc.track
            if tr is None or tr.wait:
                continue
            vc.note, vc.ins, vc.cmd = self.cell(tr.ptr, v)
        for v, vc in enumerate(self.voices):
            if vc.note:
                self.paula[v].dma = False
                vc.period = PERIODS[vc.note - 1]
                s = self.samples[vc.ins]
                vc.sample = vc.ins
                vc.ptr, vc.len = s['ptr'], s['len']
                vc.loop_ptr, vc.loop_len = s['loop_ptr'], s['loop_len']
                vc.note = 0
        for v, vc in enumerate(self.voices):
            c = vc.cmd
            vc.cmd = 0
            tr = vc.track
            if 3 <= c <= 0x42:
                if not vc.fade_lock:
                    vc.vol = c - 3
                    self.paula[v].vol = vc.vol
            elif c == 0x43:
                self.paula[v].dma = False
            elif 0x57 <= c <= 0x89:
                if tr.wait == 0:
                    tr.wait = c - 0x56
            elif 0xA7 <= c <= 0xB0:
                vc.slide_down, vc.slide_speed = False, c - 0xA6
                vc.slide_cnt = vc.slide_speed
            elif 0xB1 <= c <= 0xBA:
                vc.slide_down, vc.slide_speed = True, c - 0xB0
                vc.slide_cnt = vc.slide_speed
            elif c == 0xCF:
                vc.hold = True
            elif c == 0xD0:
                vc.hold = False
            elif 0xD2 <= c <= 0xDB:
                if tr.count == 0xFF:
                    tr.ret, tr.count = tr.ptr, c - 0xD1
            elif c == 0xDC:
                if tr.count == 0:
                    tr.count = 0xFF
                else:
                    tr.count -= 1
                    tr.ptr = tr.ret
            elif c == 0xDD:
                tr.ptr -= 1
            elif c == 0xDE:
                tr.ptr = tr.start

    # ---- Paula output of one voice for one tick
    def render_tick(self, pv, nsamp, rate, exact):
        """Advance pv by nsamp output samples. exact: return the list of output
        values (before the final /128); else return an upper bound of their
        absolute values."""
        if not pv.dma or nsamp <= 0:
            return [0.0] * nsamp if exact else 0.0
        step = PAULA_CLOCK / pv.per / rate
        if pv.pos < 0:
            k = min(nsamp, int(math.ceil(-pv.pos / step)))
            pv.pos += k * step
            rest = self.render_tick(pv, nsamp - k, rate, exact)
            return [0.0] * k + rest if exact else rest
        pos = pv.pos
        (buf, off), words = pv.cur
        first = 2 * words
        lbuf, loff = pv.lc
        rlen = 2 * pv.len
        need = pos + step * nsamp + 2
        if exact:
            stream = self.buffers[buf][off:off + first].ljust(first, b'\0')
            reload = self.buffers[lbuf][loff:loff + rlen].ljust(rlen, b'\0')
            if first < need:
                stream += reload * int(math.ceil((need - first) / rlen))
            st = [b - 256 if b > 127 else b for b in stream]
            last = len(st) - 1
            vol = pv.vol / 64.0
            out = []
            for j in range(nsamp):
                x = pos + step * j
                i = int(math.floor(x))
                fr = x - i
                out.append((float(st[min(i, last)]) * (1 - fr) + float(st[min(i + 1, last)]) * fr) * vol)
            result = out
        else:
            # bytes read: indices floor(pos) .. floor(pos + step * (nsamp - 1)) + 1 of
            # the stream = first block, then the reload block repeated
            lo = max(0, int(math.floor(pos)) - 1)
            hi = int(math.floor(pos + step * (nsamp - 1))) + 2
            m = 0
            if lo < first:
                seg = self.abs[buf][off + lo:off + min(hi + 1, first)]
                if seg:
                    m = max(seg)
            if hi >= first and rlen:
                a, b = max(lo, first) - first, hi - first
                rabs = self.abs[lbuf][loff:loff + rlen]
                if b - a + 1 >= rlen:
                    seg = rabs
                else:
                    a, b = a % rlen, b % rlen
                    seg = rabs[a:b + 1] if a <= b else rabs[a:] + rabs[:b + 1]
                if seg:
                    m = max(m, max(seg))
            result = m * (pv.vol / 64.0) * (1 + 1e-9) + 1e-12
        end = pos + step * nsamp
        if end < first:
            pv.pos = end
        else:
            n = int((end - first) // rlen)
            pv.cur = (pv.lc, pv.len)
            pv.pos = (end - first) - n * rlen
        return result


def loop_peak(tune_bytes, slots, rows):
    """Peak of the louder stereo side over one loop of the tune (plus a few
    ticks), in units of one voice at full scale and volume 64 = 1.0."""
    p = Player(tune_bytes, slots)
    tick_s = p.timer / CIA_CLOCK
    seconds = (6 + rows * 6 + 1) * (p.timer / CIA_CLOCK)
    nticks = int(math.ceil(seconds / tick_s))
    rate = RATE
    done = 0.0
    snaps, bounds = [], []
    for k in range(nticks):
        p.tick()
        t_end = (k + 1) * tick_s * rate
        n = int(round(t_end - done))
        snaps.append((n, [pv.copy() for pv in p.paula]))
        b = [p.render_tick(pv, n, rate, False) for pv in p.paula]
        bounds.append(((b[0] + b[3]) / 128.0, k, (0, 3)))
        bounds.append(((b[1] + b[2]) / 128.0, k, (1, 2)))
        done += n
    bounds.sort(key=lambda t: -t[0])
    best = 0.0
    for bound, k, (va, vb) in bounds:
        if bound * (1 + 1e-9) < best or bound == 0:
            break
        n, states = snaps[k]
        xa = p.render_tick(states[va].copy(), n, rate, True)
        xb = p.render_tick(states[vb].copy(), n, rate, True)
        for a, b in zip(xa, xb):
            s = abs(a / 128.0 + b / 128.0)
            if s > best:
                best = s
    return best
