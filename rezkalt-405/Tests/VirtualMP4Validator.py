#!/usr/bin/env python3
"""Structural validator for the virtual MP4 MatroskaRemux generates.

Usage: VirtualMP4Validator.py <file.mp4> [expected_duration_seconds]

Checks the invariants AVFoundation is strict about and ffmpeg is not:
box nesting/sizes, stts sum == mdhd duration, constant AAC/AC-3/MP3
sample durations (1024/1536/1152), chunk offsets inside mdat in
decode order, stsz/stsc/co64 consistency, ctts >= 0, esds bitrates
non-zero, avcC SPS/PPS present. Exit 1 with FAIL lines on violation.
"""
import struct
import sys

FAIL = []


def check(cond, msg):
    if not cond:
        FAIL.append(msg)


def boxes(data, start, end, path=""):
    pos = start
    while pos + 8 <= end:
        size, typ = struct.unpack(">I4s", data[pos:pos + 8])
        typ = typ.decode("latin1")
        hdr = 8
        if size == 1:
            size = struct.unpack(">Q", data[pos + 8:pos + 16])[0]
            hdr = 16
        elif size == 0:
            size = end - pos
        check(8 <= size <= end - pos, f"{path}/{typ} bad size {size} at {pos}")
        if size < 8:
            return
        yield path + "/" + typ, pos, size, hdr
        if typ in ("moov", "trak", "mdia", "minf", "stbl", "dinf", "edts"):
            yield from boxes(data, pos + hdr, pos + size, path + "/" + typ)
        pos += size
    check(pos == end, f"{path} trailing {end - pos} bytes")


def u32(data, at):
    return struct.unpack(">I", data[at:at + 4])[0]


def main():
    data = open(sys.argv[1], "rb").read()
    expected = float(sys.argv[2]) if len(sys.argv) > 2 else None
    top = list(boxes(data, 0, len(data)))
    kinds = [p.split("/")[-1] for p, *_ in top if p.count("/") == 1]
    check(kinds[:2] == ["ftyp", "moov"], f"fast-start order {kinds}")
    mdat = next(((pos, size, hdr) for p, pos, size, hdr in top
                 if p == "/mdat"), None)
    check(mdat is not None, "no mdat")
    if mdat is None:
        return report()
    mdat_start, mdat_end = mdat[0] + mdat[2], mdat[0] + mdat[1]

    traks = {}
    for path, pos, size, hdr in top:
        if "/trak" in path:
            traks.setdefault(path.split("/trak")[0] + "/trak" +
                             path.split("/trak")[1].split("/")[0], []).append(
                                 (path, pos, size, hdr))
    # Group by trak occurrence order instead: walk moov children.
    moov = next((pos, size, hdr) for p, pos, size, hdr in top if p == "/moov")
    trak_list = [(pos, size) for p, pos, size, hdr in
                 boxes(data, moov[0] + moov[2], moov[0] + moov[1])
                 if p.endswith("/trak")]
    check(len(trak_list) >= 1, "no trak")
    for ti, (tpos, tsize) in enumerate(trak_list):
        inner = {p.split("/")[-1]: (pos, size, hdr) for p, pos, size, hdr in
                 boxes(data, tpos + 8, tpos + tsize)}
        mdhd = inner["mdhd"][0]
        timescale, duration_ts = u32(data, mdhd + 20), u32(data, mdhd + 24)
        check(timescale > 0 and duration_ts > 0,
              f"trak{ti} mdhd timescale/duration {timescale}/{duration_ts}")
        if expected:
            secs = duration_ts / timescale
            check(abs(secs - expected) < 0.5,
                  f"trak{ti} duration {secs:.3f}s != {expected}s")
        stts = inner["stts"][0]
        entries = u32(data, stts + 12)
        total, count = 0, 0
        durations = []
        for i in range(entries):
            n, delta = u32(data, stts + 16 + i * 8), u32(data, stts + 20 + i * 8)
            check(delta > 0, f"trak{ti} stts delta 0")
            total += n * delta
            count += n
            durations += [delta] * min(n, 4)
        check(total == duration_ts,
              f"trak{ti} stts sum {total} != mdhd duration {duration_ts}")
        stsz = inner["stsz"][0]
        sample_count = u32(data, stsz + 16)
        check(sample_count == count,
              f"trak{ti} stsz count {sample_count} != stts count {count}")
        sizes = [u32(data, stsz + 20 + i * 4) for i in range(sample_count)]
        check(all(s > 0 for s in sizes), f"trak{ti} zero sample size")
        # Chunk offsets + stsc must tile samples inside mdat exactly.
        stsc = inner["stsc"][0]
        sc_entries = u32(data, stsc + 12)
        sc = [(u32(data, stsc + 16 + i * 12), u32(data, stsc + 20 + i * 12))
              for i in range(sc_entries)]
        if "co64" in inner:
            co = inner["co64"][0]
            nchunks = u32(data, co + 12)
            offsets = [struct.unpack(">Q", data[co + 16 + i * 8:co + 24 + i * 8])[0]
                       for i in range(nchunks)]
        else:
            co = inner["stco"][0]
            nchunks = u32(data, co + 12)
            offsets = [u32(data, co + 16 + i * 4) for i in range(nchunks)]
        sample_i = 0
        for ci, off in enumerate(offsets):
            per = [p for first, p in sc if first <= ci + 1][-1]
            chunk_bytes = sum(sizes[sample_i:sample_i + per])
            check(mdat_start <= off and off + chunk_bytes <= mdat_end,
                  f"trak{ti} chunk {ci} @{off}+{chunk_bytes} outside mdat")
            sample_i += per
        check(sample_i == sample_count,
              f"trak{ti} stsc tiles {sample_i} != {sample_count} samples")
        if "ctts" in inner:
            ctts = inner["ctts"][0]
            version = data[ctts + 8]
            n = u32(data, ctts + 12)
            for i in range(n):
                off = u32(data, ctts + 20 + i * 8)
                if version == 0:
                    check(off < 0x80000000, f"trak{ti} ctts v0 negative offset")
        stsd = data[inner["stsd"][0]:inner["stsd"][0] + inner["stsd"][1]]
        if b"mp4a" in stsd:
            # AAC frames are always 1024 samples; variable stts deltas
            # from container ms rounding stall AVPlayer readiness.
            check(all(d in (1024, 1536, 1152) for d in durations),
                  f"trak{ti} audio stts deltas not constant-frame: {durations[:4]}")
            esds_at = stsd.find(b"esds")
            check(esds_at > 0, f"trak{ti} mp4a without esds")
            if esds_at > 0:
                blob = stsd[esds_at:]
                # decoderConfigDescriptor: objectType, streamType,
                # bufferSizeDB(3), maxBitrate(4), avgBitrate(4)
                at = blob.find(bytes([0x40, 0x15]))
                if at >= 0:
                    max_rate = u32(blob, at + 5)
                    avg_rate = u32(blob, at + 9)
                    check(max_rate > 0 and avg_rate > 0,
                          f"trak{ti} esds zero bitrates {max_rate}/{avg_rate}")
        if b"avc1" in stsd:
            avcc = stsd.find(b"avcC")
            check(avcc > 0 and stsd[avcc + 4] == 1,
                  f"trak{ti} avcC missing/bad version")
    return report()


def report():
    if FAIL:
        for msg in FAIL:
            print("FAIL", msg)
        return 1
    print("PASS virtual MP4 structure")
    return 0


if __name__ == "__main__":
    sys.exit(main())
