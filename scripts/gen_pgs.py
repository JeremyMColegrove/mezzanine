#!/usr/bin/env python3
"""Write a tiny HDMV PGS (.sup) subtitle stream.

FFmpeg can decode PGS but cannot encode it, so this script builds one from scratch
instead of shipping a third-party sample. It draws a white "PGS" on a dark box,
shown from --start to --end seconds.

Format reference: segment header = "PG", PTS(4), DTS(4), type(1), size(2).
Segments per display set: PCS (0x16), WDS (0x17), PDS (0x14), ODS (0x15), END (0x80).

Usage: gen_pgs.py OUT.sup [--width 1280 --height 720 --start 0.2 --end 1.8]
"""
import argparse
import struct

FONT = {  # 5x7 bitmap glyphs, '#' = ink
    "P": ["####.", "#...#", "#...#", "####.", "#....", "#....", "#...."],
    "G": [".###.", "#...#", "#....", "#.###", "#...#", "#...#", ".###."],
    "S": [".####", "#....", "#....", ".###.", "....#", "....#", "####."],
}
SCALE, PAD = 8, 16


def segment(seg_type, payload, pts):
    ticks = int(pts * 90_000)
    return b"PG" + struct.pack(">IIBH", ticks, 0, seg_type, len(payload)) + payload


def bitmap(text):
    glyph_w, glyph_h = 5 * SCALE, 7 * SCALE
    w = len(text) * glyph_w + (len(text) - 1) * SCALE + 2 * PAD
    h = glyph_h + 2 * PAD
    rows = [[1] * w for _ in range(h)]  # palette 1 = dark box
    for i, ch in enumerate(text):
        x0 = PAD + i * (glyph_w + SCALE)
        for gy, line in enumerate(FONT[ch]):
            for gx, cell in enumerate(line):
                if cell == "#":
                    for dy in range(SCALE):
                        for dx in range(SCALE):
                            rows[PAD + gy * SCALE + dy][x0 + gx * SCALE + dx] = 2  # white
    return w, h, rows


def rle(rows):
    out = bytearray()
    for row in rows:
        i = 0
        while i < len(row):
            color, run = row[i], 1
            while i + run < len(row) and row[i + run] == color and run < 16383:
                run += 1
            if color != 0 and run <= 2:
                out += bytes([color]) * run
            elif color == 0:
                out += bytes([0, run]) if run < 64 else bytes([0, 0x40 | (run >> 8), run & 0xFF])
            else:
                out += bytes([0, 0x80 | run, color]) if run < 64 else bytes([0, 0xC0 | (run >> 8), run & 0xFF, color])
            i += run
        out += b"\x00\x00"  # end of line
    return bytes(out)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("out")
    p.add_argument("--width", type=int, default=1280)
    p.add_argument("--height", type=int, default=720)
    p.add_argument("--start", type=float, default=0.2)
    p.add_argument("--end", type=float, default=1.8)
    a = p.parse_args()

    w, h, rows = bitmap("PGS")
    x, y = (a.width - w) // 2, a.height - h - 60
    data = rle(rows)

    pcs_show = struct.pack(">HHBHBBBB", a.width, a.height, 0x10, 0, 0x80, 0, 0, 1) + struct.pack(">HBBHH", 0, 0, 0, x, y)
    wds = struct.pack(">BBHHHH", 1, 0, x, y, w, h)
    # Palette entries: id, Y, Cr, Cb, alpha. 0 = transparent, 1 = dark box, 2 = white.
    pds = bytes([0, 0]) + bytes([0, 16, 128, 128, 0, 1, 16, 128, 128, 200, 2, 235, 128, 128, 255])
    ods_len = len(data) + 4
    ods = struct.pack(">HBB", 0, 0, 0xC0) + ods_len.to_bytes(3, "big") + struct.pack(">HH", w, h) + data
    if len(ods) > 0xFFFF:
        raise SystemExit("bitmap too large for a single ODS segment")
    pcs_clear = struct.pack(">HHBHBBBB", a.width, a.height, 0x10, 1, 0x00, 0, 0, 0)

    with open(a.out, "wb") as f:
        for seg_type, payload in ((0x16, pcs_show), (0x17, wds), (0x14, pds), (0x15, ods), (0x80, b"")):
            f.write(segment(seg_type, payload, a.start))
        for seg_type, payload in ((0x16, pcs_clear), (0x17, wds), (0x80, b"")):
            f.write(segment(seg_type, payload, a.end))


if __name__ == "__main__":
    main()
