"""Tiny CBOR decoder: enough for QuestieDB's packed fields (ints, floats, strings, arrays, maps, null)."""
import struct


def decode(data):
    value, _ = _item(data, 0)
    return value


def _length(data, pos, info):
    if info < 24:
        return info, pos
    size = {24: 1, 25: 2, 26: 4, 27: 8}[info]
    return int.from_bytes(data[pos:pos + size], "big"), pos + size


def _item(data, pos):
    head = data[pos]
    pos += 1
    major, info = head >> 5, head & 31
    if major == 7:
        if info == 20: return False, pos
        if info == 21: return True, pos
        if info in (22, 23): return None, pos
        if info == 25: return _half(data[pos:pos + 2]), pos + 2
        if info == 26: return struct.unpack(">f", data[pos:pos + 4])[0], pos + 4
        if info == 27: return struct.unpack(">d", data[pos:pos + 8])[0], pos + 8
        raise ValueError("simple value %d" % info)
    n, pos = _length(data, pos, info)
    if major == 0: return n, pos
    if major == 1: return -1 - n, pos
    if major == 2: return bytes(data[pos:pos + n]), pos + n
    if major == 3: return data[pos:pos + n].decode("utf-8"), pos + n
    if major == 4:
        out = []
        for _ in range(n):
            v, pos = _item(data, pos)
            out.append(v)
        return out, pos
    if major == 5:
        out = {}
        for _ in range(n):
            k, pos = _item(data, pos)
            v, pos = _item(data, pos)
            out[k] = v
        return out, pos
    if major == 6:
        return _item(data, pos)  # ignore tags
    raise ValueError("major type %d" % major)


def _half(b):
    h = int.from_bytes(b, "big")
    s, e, f = h >> 15, (h >> 10) & 31, h & 1023
    if e == 0: v = f * 2 ** -24
    elif e == 31: v = float("inf") if f == 0 else float("nan")
    else: v = (1 + f / 1024) * 2 ** (e - 15)
    return -v if s else v
