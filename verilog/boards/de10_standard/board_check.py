#!/usr/bin/env python3
"""GSL board check (gsl_mm v2: det events + xcorr engine).

  python3 board_check.py prepare [name ...]   recordings for SDRAM: ../../sim/core_<name>.hex
                                              -> rec/core_<name>.bin (all of core_list.txt if none given)
  python3 board_check.py check <name> [log]   compare a board log (default log/<name>.bin,
                                              saved by gsl_wait_dump) with the core simulation
  python3 board_check.py selftest <raw.txt> <name>
                                              test this script on raw mailbox words
                                              (tb_gsl_mm +raw=...), no board needed

Pass criterion for `check`: every event, tail, job, result and lag window the board
produced is identical to the gsl_core simulation (../../sim/core_<name>_ev.txt), with
no late jobs, overflows, mailbox drops, underflows, result errors or det late
candidates. The bring-up program submits no processor jobs, so the simulation's
processor-job lines (host flag 1) are left out of the comparison.
"""
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CORE = os.path.normpath(os.path.join(HERE, '..', '..', 'sim'))
LOG_MAGIC = 0x47534C4C


def s(v, bits):
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


def prepare(names):
    lst = os.path.join(CORE, 'core_list.txt')
    if not names:
        if not os.path.exists(lst):
            sys.exit("../../sim/core_list.txt not found: run `make core-prepare` in verilog/sim")
        names = [l.split()[0] for l in open(lst) if l.strip()]
    os.makedirs(os.path.join(HERE, 'rec'), exist_ok=True)
    for n in names:
        frames = [int(l, 16) for l in open(os.path.join(CORE, f'core_{n}.hex')) if l.strip()]
        with open(os.path.join(HERE, 'rec', f'core_{n}.bin'), 'wb') as f:
            f.write(b''.join(struct.pack('<Q', v) for v in frames))   # low word first
        print(f"  {n:16s} {len(frames):7d} frames -> rec/core_{n}.bin ({8 * len(frames) / 1e6:.1f} MB)")


def messages_to_lines(words):
    """Rebuild the gsl_core testbench log lines (V / T / J / X / L / R) from mailbox words."""
    out, i, bad = [], 0, 0
    while i < len(words):
        h = words[i]
        typ, ln, mid = h >> 28, (h >> 16) & 0xFFF, h & 0xFFFF
        if ln == 0 or i + ln > len(words):
            bad += 1
            break
        m = words[i:i + ln]
        if typ == 1:
            f = m[3]
            out.append(f"V {mid} {s(m[1] | (m[2] << 32), 64)} " +
                       ' '.join(str(s(m[k], 32)) for k in range(4, 9)) +
                       f" {(f >> 4) & 1} {f & 3} {(f >> 8) & 3} {(f >> 12) & 1} " +
                       ' '.join(str(s(m[k], 32)) for k in (9, 10, 11)) + f" {m[14] & 0xFFFF} " +
                       ' '.join(str(s(m[k], 32)) for k in (12, 13)))
        elif typ == 2:
            out.append(f"T {s(m[1] | (m[2] << 32), 64)} {s(m[3], 32)} {m[4] & 3}")
        elif typ == 3:
            out.append(f"J {mid} {(m[1] >> 30) & 1} {(m[1] >> 28) & 3} {m[1] >> 31} {m[1] & 0x1FFF}")
        elif typ == 4:
            out.append(f"X {mid} {(m[1] >> 30) & 1} {(m[1] >> 28) & 3} {m[1] >> 31}")
        elif typ == 5:
            w1 = m[1]
            host, band, L, E = (w1 >> 29) & 1, (w1 >> 27) & 3, w1 & 0x7F, (w1 >> 16) & 31
            for k in range(2 * (L + E) + 1):
                out.append(f"L {mid} {host} {band} {k} " +
                           ' '.join(str(s(m[19 + 6 * k + j], 32)) for j in range(6)))
            e = m[2]
            line = (f"R {mid} {host} {band} {w1 >> 31} {(w1 >> 30) & 1} {e & 31} {(e >> 5) & 31} "
                    f"{(e >> 10) & 31} {(e >> 15) & 31} {(e >> 20) & 31}")
            lags = [s(m[3] >> (8 * j), 8) for j in range(4)] + [s(m[4] >> (8 * j), 8) for j in range(2)]
            line += ''.join(f" {v}" for v in lags)
            line += ''.join(f" {s(m[5 + j], 32)}" for j in range(6))
            line += ''.join(f" {m[11 + j]}" for j in range(6))
            line += ''.join(f" {(m[17] >> (6 * j)) & 63}" for j in range(4))
            line += ''.join(f" {(m[18] >> (6 * j)) & 63}" for j in range(2))
            out.append(line)
        else:
            bad += 1
        i += ln
    return out, bad


def is_host(line):
    t = line.split()
    return t[0] in ('J', 'X', 'L', 'R') and t[2] == '1'


def compare(name, words, hdr=None, keep_host=False):
    ref_path = os.path.join(CORE, f'core_{name}_ev.txt')
    if not os.path.exists(ref_path):
        sys.exit(f"{ref_path} not found: run `make core` in verilog/sim")
    ref = [l.rstrip('\n') for l in open(ref_path) if l.strip() and not l.startswith('E ')]
    got, bad = messages_to_lines(words)
    if not keep_host:
        ref = [l for l in ref if not is_host(l)]
        got = [l for l in got if not is_host(l)]
    ok = sorted(got) == sorted(ref) and bad == 0
    print(f"  {len(words)} words, {len(got)} log lines ({len(ref)} expected)"
          + (", same order" if got == ref else ""))
    if hdr:
        st, late, ovf, drops, ev, res, pos, nfr, s1 = hdr
        print(f"  board: events {ev & 0xFFFF}, tails {ev >> 16}, results {res}; frames {pos}/{nfr}; "
              f"late {late}, overflow {ovf}, mailbox drops {drops}, det late {s1 >> 24}; STATUS 0x{st:02X}")
        if late or ovf or drops or (st & 0x13) or (s1 >> 24) or pos != nfr:
            ok = False
            print("  FAIL: errors reported by the board (or not every frame replayed)")
    if not ok:
        for l in sorted(set(ref) - set(got))[:3]:
            print("  missing:", l[:100])
        for l in sorted(set(got) - set(ref))[:3]:
            print("  unexpected:", l[:100])
        if bad:
            print(f"  {bad} malformed message(s)")
    print(f" {name}: {'PASS - identical to simulation' if ok else 'FAIL'}")
    return ok


def check(name, path):
    raw = open(path, 'rb').read()
    w = struct.unpack(f'<{len(raw) // 4}I', raw[:len(raw) // 4 * 4])
    if w[0] != LOG_MAGIC:
        sys.exit(f"{path}: not a GSL log (magic 0x{w[0]:08X})")
    nw = w[1]
    words = list(w[16:16 + nw])
    if len(words) != nw:
        sys.exit(f"{path}: truncated ({len(words)} of {nw} words)")
    return compare(name, words, hdr=(w[2], w[3], w[4], w[5], w[6], w[7], w[8], w[9], w[10]))


def main():
    a = sys.argv[1:]
    if not a:
        sys.exit(__doc__)
    if a[0] == 'prepare':
        prepare(a[1:])
    elif a[0] == 'check' and len(a) >= 2:
        sys.exit(0 if check(a[1], a[2] if len(a) > 2 else os.path.join(HERE, 'log', f'{a[1]}.bin')) else 1)
    elif a[0] == 'selftest' and len(a) == 3:
        words = [int(l, 16) for l in open(a[1]) if l.strip()]
        sys.exit(0 if compare(a[2], words, keep_host=True) else 1)
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main()
