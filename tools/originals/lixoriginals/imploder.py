"""AmigaDOS executables crunched with the Imploder, as on the Christmas
Lemmings demo disks. Needed only to find the demos' music rule in their code.

Two exploders occur:
  * 1991 `demo`: a stub hunk calls explode.library; its parameters follow the
    library call in the stub.
  * 1992 `Demo`: a 512-byte exploder in its own hunk, parameters and tables
    inside it.

File layout: [stub hunk(s)] [BSS hunks of the original program] [crunched data
hunk] [BSS buffer hunk]. The crunched data is read backwards from its end. The
exploded stream S (S[n] = S[n - offset] for matches) is a list of big-endian
longs, for each original hunk in turn:
    n > 0            n longs of hunk contents follow
    bit 30 set       relocations: {count, target hunk, count offset deltas} ...
                     terminated by count 0
    bit 31 set       end of this hunk

Standard library only. Format knowledge, no game data.
"""
import struct

from .util import ImportError_

LIT_BASE = bytes([6, 10, 10, 18])
LIT_BITS = bytes([2, 3, 3, 4, 4, 5, 7])       # the 8th entry comes from the parameters
BITREAD = bytes.fromhex('d20166041220d301')    # the exploder's inlined bit-read sequence

# Offset bit widths of the Imploder's nine modes, 12 per mode (bit 7: one whole
# byte is read first). Format constants of the Imploder.
OFF_BITS = bytes.fromhex(
    '050505050505050506060606' '050607070606060607070606' '050607070707070780808080'
    '050607800707808080818181' '060707800780818180818282' '060707800781818280828383'
    '060707800781818280828484' '060707800781828280838485' '060707800781828380838586')


class NotImploded(ImportError_):
    pass


def hunks(data):
    """[(kind, size from header, file offset or None, length)] of a hunk file."""
    st = [0]

    def long():
        st[0] += 4
        if st[0] > len(data):
            raise NotImploded('truncated hunk file')
        return struct.unpack_from('>I', data, st[0] - 4)[0]

    if len(data) < 24 or long() != 0x3f3 or long() != 0:
        raise NotImploded('not a hunk executable')
    count, _first, _last = long(), long(), long()
    sizes = [(long() & 0x3fffffff) * 4 for _ in range(count)]
    out = []
    while st[0] < len(data) and len(out) <= count:
        kind = long() & 0x3fffffff
        if kind in (0x3e9, 0x3ea):
            length = long() * 4
            out.append([kind, sizes[len(out)], st[0], length])
            st[0] += length
        elif kind == 0x3eb:
            long()
            out.append([kind, sizes[len(out)], None, 0])
        elif kind == 0x3ec:
            while True:
                n = long()
                if not n:
                    break
                st[0] += 4 + 4 * n
        elif kind != 0x3f2:
            raise NotImploded('unexpected hunk type %#x' % kind)
    if len(out) != count:
        raise NotImploded('hunk count mismatch')
    return out


def explode(src, end, literals, bitbuf, tokens, lit_base, lit_bits, off_bits):
    base = [1 << (b & 0x7f) + (8 if b & 0x80 else 0) for b in off_bits[:8]]
    off_base = [0] * 4 + base[:4] + [base[i] + base[4 + i] for i in range(4)]
    st = [end, bitbuf]
    out = bytearray()

    def byte():
        st[0] -= 1
        if st[0] < 0:
            raise NotImploded('ran out of input')
        return src[st[0]]

    def bit():
        b = st[1] << 1
        if b & 0xff == 0:
            b = byte() << 1 | 1
        st[1] = b & 0xff
        return b >> 8

    def bits(n, value=0):
        for _ in range(n):
            value = value << 1 | bit()
        return value

    while True:
        for _ in range(literals):
            out.append(byte())
        tokens -= 1
        if tokens == 0:
            return bytes(out), st[0]
        if not bit():
            length, sel = 2, 0
        elif not bit():
            length, sel = 3, 1
        elif not bit():
            length, sel = 4, 2
        elif not bit():
            length, sel = 5, 3
        elif not bit():
            length, sel = bits(3) + 6, 3
        else:
            length, sel = byte(), 3
        if not bit():
            literals = bit()
        elif not bit():
            literals = 2 + bits(lit_bits[sel])
        else:
            literals = lit_base[sel] + bits(lit_bits[sel + 4])
        idx = sel
        if bit():
            idx = sel + (8 if bit() else 4)
        code = off_bits[idx]
        value = 0
        if code & 0x80:
            value = byte()
        offset = off_base[idx] + bits(code & 0x7f, value) + 1
        if offset > len(out):
            raise NotImploded('match before start of output')
        if length == 0:
            length = 256
        for _ in range(length):
            out.append(out[-offset])


def parameters(data, hs):
    """(data hunk index, end offset in it, explode() arguments, range of original hunks)."""
    code = data[hs[0][2]:hs[0][2] + hs[0][3]] if hs[0][2] is not None else b''
    call = code.find(bytes.fromhex('4eaeffe2'))
    if b'explode.library' in code and call >= 0 and len(hs) > 2:
        # jsr -$1e(a6), then: mode byte, bit buffer, literal count (word), token count (long)
        mode, bitbuf, literals, tokens = struct.unpack_from('>BBHI', code, call + 4)
        off_bits = OFF_BITS[(mode & 15) * 12:(mode & 15) * 12 + 12]
        if len(off_bits) != 12:
            raise NotImploded('unknown Imploder mode %d' % (mode & 15))
        index = len(hs) - 2
        end = hs[index][3]
        if code[5]:                        # moveq #n,d0: odd bytes in the last long
            end = end - 4 | code[5]
        lit_bits = LIT_BITS + bytes([mode >> 4])
        return index, end, (literals, bitbuf, tokens & 0x7fffffff, LIT_BASE, lit_bits, off_bits), (0, index)
    for index, h in enumerate(hs):
        if h[0] != 0x3e9 or h[3] != 512:
            continue
        code = data[h[2]:h[2] + 512]
        if code.count(BITREAD) < 10 or code[6:8] != bytes.fromhex('d3fc'):
            continue
        end = struct.unpack_from('>I', code, 8)[0]
        literals, bitbuf, pending, tokens = struct.unpack_from('>HBBI', code, 0x1e6)
        if pending:
            raise NotImploded('unexpected exploder state')
        args = (literals, bitbuf, tokens, code[0x136:0x13a], code[0x13a:0x142], code[0x198:0x1a4])
        return index + 1, end, args, (1, index)
    raise NotImploded('no exploder found')


def unpack_executable(data):
    """[contents of each original hunk, padded with zeros to its size]."""
    hs = hunks(data)
    index, end, args, (first, stop) = parameters(data, hs)
    src = data[hs[index][2]:hs[index][2] + hs[index][3]]
    stream, _left = explode(src, end, *args)
    if len(stream) % 4:
        raise NotImploded('exploded length %d not a multiple of 4' % len(stream))
    longs = struct.unpack('>%dI' % (len(stream) // 4), stream)
    pos = 0
    result = []
    try:
        for h in hs[first:stop]:
            content = b''
            while True:
                value = longs[pos]
                pos += 1
                if value & 0x80000000:
                    break
                if value & 0x40000000:
                    while longs[pos]:
                        pos += 2 + longs[pos]
                    pos += 1
                elif value:
                    if content or value * 4 > h[1]:
                        raise NotImploded('unexpected hunk contents')
                    content = stream[pos * 4:(pos + value) * 4]
                    pos += value
            result.append(content.ljust(h[1], b'\0'))
    except IndexError:
        raise NotImploded('exploded stream ends early')
    if pos != len(longs):
        raise NotImploded('exploded stream has extra data')
    return result
