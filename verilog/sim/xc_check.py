#!/usr/bin/env python3
"""
xc_check.py -- correlation engine (xc_engine) unit test

  python3 xc_check.py prepare   synthetic jobs -> cj_jobs.txt, cj_ring_<id>.hex
  python3 xc_check.py check     cj_out_<id>.txt (tb_xc_engine) vs xc_model.py

Jobs: SW N-waves (100 kHz, sw_ring 8192) and MB Friedlander blasts (20 kHz,
mb_ring 4096) arriving on the 4 mics of the PILAR-V array (tetrahedral, 0.30 m
edge) from a known direction, with noise; windows that wrap the ring; XCORR
mode with each weight bank, taper on and off, a quiet input (shift choice),
a dead channel, and one PHAT job.

Check per job:
  1. RTL vs xc_model.engine: lags, peaks, sidelobes, exponents, shifts and
     the lag-window stream (must be bit-exact)
  2. XCORR jobs: TDOA from the RTL lag window (refined as on the processor)
     vs gs_det_tdoa.xcorr_tdoa on the band-passed signal, and vs the truth
"""
import json
import math
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, '..', 'model'))     # bit-true models, ROM generators
from xc_model import (engine, refine, xcorr_repo, bandpass, load_weights,   # noqa: E402
                        taper_step, PAIRS, N)

FS = 100000
C = 343.0
LWEXT = 16
SW_BAND, MB_BANDS = (1000.0, 8000.0), [(300.0, 3000.0), (150.0, 1000.0)]
# tetrahedron, 0.30 m edge (det_config default geometry for the milestones)
E = 0.30
MICS = np.array([[0, 0, 0], [E, 0, 0], [E / 2, E * math.sqrt(3) / 2, 0],
                 [E / 2, E * math.sqrt(3) / 6, E * math.sqrt(2.0 / 3.0)]])


def arrivals(az_deg, el_deg, t0):
    az, el = math.radians(az_deg), math.radians(el_deg)
    u = np.array([math.cos(el) * math.cos(az), math.cos(el) * math.sin(az), math.sin(el)])
    return [t0 - float(MICS[c] @ u) / C for c in range(4)]


def nwave(t, amp=1.0, dur=300e-6, rise=8e-6):
    s = lambda x: 0.5 * (1 + np.tanh(x / rise))         # noqa: E731
    return amp * (s(t) - s(t - dur)) * (1 - 2 * np.clip(t / dur, 0, 1)) - amp * 0 * t


def friedlander(t, amp=1.0, tpos=2e-3, rise=0.25e-3):
    s = 0.5 * (1 + np.tanh(t / rise))
    tt = np.maximum(t, 0)
    return amp * s * (1 - tt / tpos) * np.exp(-tt / tpos)


def make(kind, az, el, amp, noise, fs, n, t0, seed, dead=None):
    rng = np.random.default_rng(seed)
    tt = np.arange(n) / fs
    arr = arrivals(az, el, t0)
    f = nwave if kind == 'sw' else friedlander
    x = np.stack([f(tt - arr[c], amp) for c in range(4)], axis=1)
    x += rng.normal(0, noise, x.shape)
    if dead is not None:
        x[:, dead] = 0
    return np.clip(np.round(x), -32767, 32767).astype(np.int64), arr


JOBS = [
    # id kind az  el  amp    noise mode band taper wrap  len  L    note
    (1, 'sw', 30, 10, 12000, 30, 1, 0, True, True, 450, 114, 'SW xcorr, taper, ring wrap'),
    (2, 'sw', 200, 5, 12000, 30, 1, 0, False, False, 450, 114, 'SW xcorr, no taper'),
    (3, 'sw', 120, 20, 40, 3, 1, 0, True, False, 450, 114, 'SW xcorr, quiet input'),
    (4, 'sw', 300, 0, 12000, 30, 0, 0, False, False, 450, 114, 'SW PHAT (gcc_phat mode)'),
    (5, 'mb', 75, 3, 9000, 20, 1, 1, True, True, 700, 23, 'MB xcorr band A, ring wrap'),
    (6, 'mb', 75, 3, 9000, 20, 1, 2, True, False, 700, 23, 'MB xcorr band B'),
    (7, 'mb', 250, 8, 9000, 20, 1, 1, True, False, 350, 23, 'MB xcorr band A, 1/2 window'),
    (8, 'mb', 160, 0, 9000, 20, 1, 3, True, False, 700, 23, 'MB xcorr flat bank'),
    (9, 'mb', 10, 15, 9000, 20, 1, 1, True, False, 700, 23, 'MB xcorr, dead channel 2'),
]


def job_window(j):
    jid, kind, az, el, amp, noise, mode, band, taper, wrap, ln, L, note = j
    fs = FS if kind == 'sw' else FS // 5
    depth = 8192 if kind == 'sw' else 4096
    n = depth
    pre = 150 if kind == 'sw' else 100
    t0 = 0.6 * n / fs
    x, arr = make(kind, az, el, amp, noise, fs, n, t0, jid, dead=2 if jid == 9 else None)
    on = int(round(min(arr) * fs))
    s = on - pre
    shift = (depth - s - ln // 2) if wrap else 0       # put the window across the ring end
    x = np.roll(x, shift, axis=0)
    start = (s + shift) % depth
    arr = [a + shift / fs for a in arr]
    return x, start, fs, depth, arr, shift


def prepare():
    with open(os.path.join(HERE, 'cj_jobs.txt'), 'w') as jf:
        jf.write(f"{len(JOBS)}\n")
        meta = {}
        for j in JOBS:
            jid, kind, az, el, amp, noise, mode, band, taper, wrap, ln, L, note = j
            x, start, fs, depth, arr, _ = job_window(j)
            with open(os.path.join(HERE, f'cj_ring_{jid}.hex'), 'w') as f:
                for r in x:
                    w = 0
                    for c in range(4):
                        w = (w << 18) | (int(r[c]) & 0x3FFFF)
                    f.write(f"{w:018X}\n")
            ts = taper_step(ln) if taper else 0
            jf.write(f"{jid} {0 if kind == 'sw' else 1} {band} {start} {ln} {L} {LWEXT} {ts} {mode} 0 1024 0\n")
            meta[jid] = dict(start=start, arr=arr, tstep=ts)
        json.dump(meta, open(os.path.join(HERE, 'cj_prep.json'), 'w'))
    print(f"prepared {len(JOBS)} jobs")


def parse(fn):
    out = dict(P=[], W=[])
    for line in open(fn):
        t = line.split()
        if t[0] == 'C':
            out['C'] = list(map(int, t[1:]))
        elif t[0] == 'E':
            out['E'] = list(map(int, t[1:]))
        elif t[0] == 'P':
            out['P'].append(list(map(int, t[1:])))
        elif t[0] == 'W':
            out['W'].append(list(map(int, t[1:])))
    return out


def check():
    meta = json.load(open(os.path.join(HERE, 'cj_prep.json')))
    weights = load_weights()
    ok = True
    print(" id  job                            cycles  bit-exact   worst TDOA: FPGA vs repo / FPGA vs truth (us)")
    for j in JOBS:
        jid, kind, az, el, amp, noise, mode, band, taper, wrap, ln, L, note = j
        x, start, fs, depth, arr, shift = job_window(j)
        m = meta[str(jid)]
        idx = [(start + n) % depth for n in range(ln)]
        win = [[int(x[i, c]) for i in idx] for c in range(4)]
        mdl = engine(win, L, mode=mode, bank=band, tstep=m['tstep'], weights=weights, E=LWEXT)
        r = parse(os.path.join(HERE, f'cj_out_{jid}.txt'))
        lw_rtl = [[row[p] for row in r['W']] for p in range(6)]
        be = (r['C'][1] == 0 and r['C'][2] == jid and r['C'][5] == 2 * (L + LWEXT) + 1
              and r['E'] == [mdl['exp_z'][0], mdl['exp_z'][1]] + list(mdl['exp_r'])
              and [p[0] for p in r['P']] == mdl['lag'] and [p[1] for p in r['P']] == mdl['pk']
              and [p[2] for p in r['P']] == mdl['side'] and [p[3] for p in r['P']] == mdl['sh']
              and lw_rtl == mdl['lw'])
        ok &= be
        acc = ''
        if mode == 1:
            # reference on the un-wrapped recording (the Python code filters the whole signal)
            sig = np.roll(x, -shift, axis=0).astype(float)
            idx = [(start - shift) % depth + n for n in range(ln)]
            if band < 3:
                bd = SW_BAND if kind == 'sw' else MB_BANDS[band - 1]
                sig = np.stack([bandpass(sig[:, c], fs, bd) for c in range(4)], axis=1)
            wr, wt = 0.0, 0.0
            for p, (a, b) in enumerate(PAIRS):
                if jid == 9 and 2 in (a, b):
                    continue
                t_f = refine(lw_rtl[p], L, LWEXT) / fs
                t_r = xcorr_repo(sig[idx, a], sig[idx, b], fs, 16, L / fs)
                tru = arr[b] - arr[a]
                wr, wt = max(wr, abs(t_f - t_r)), max(wt, abs(t_f - tru))
            acc = f"{wr * 1e6:6.2f} / {wt * 1e6:6.2f}"
            # budget: 1/16 sample grid of both + 1 us
            ok &= wr <= 2.0 / (16 * fs) + 1e-6
        print(f" {jid:2d}  {note:30s} {r['C'][0]:6d}  {'BIT-EXACT' if be else 'MISMATCH '}   {acc}"
              f"   sh {mdl['sh']}")
    print("ALL CHECKS PASSED" if ok else "CHECKS FAILED")
    return ok


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] == 'prepare':
        prepare()
    elif len(sys.argv) > 1 and sys.argv[1] == 'check':
        sys.exit(0 if check() else 1)
    else:
        print(__doc__)
