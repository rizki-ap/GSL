#!/usr/bin/env python3
"""
core_check.py -- gsl_core verification (det + evt_sched + xc_engine)

  python3 core_check.py prepare WAV [WAV ...] [--t0 S] [--dur S] [--peak 0.5]
      Each recording -> 100 kHz (resampled if needed), s16 with the largest |x|
      at peak * full scale. Writes core_<name>.hex, core_<name>_hj.txt
      (processor jobs: an MB retry with half the window for every MB? event and
      one flat-band SW job, as the processor would request them), core_cfg.txt,
      core_list.txt.
  python3 core_check.py check
      Reads the testbench logs core_<name>_{x,y,ev}.txt and checks, per recording:
        1. filt_cond x stream and filt_mb_dec5 y stream     (bit-exact)
        2. det event and tail records, event ids     (bit-exact vs det_model)
        3. jobs (window start, type, band)             (exact)
        4. engine results + lag windows                 (bit-exact vs xc_model)
        5. health: no underflow, late job, overflow, det late candidate
        6. TDOA of every job (refined as on the processor) vs gs_det_tdoa.xcorr_tdoa
           on the same window of the band-passed signal (informational, us)
"""
import argparse
import json
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, '..', 'model'))     # bit-true models, ROM generators
import core_model as CM                                         # noqa: E402
from xc_model import refine, xcorr_repo, bandpass, PAIRS, taper_step  # noqa: E402

SW_BAND, MB_BANDS = (1000.0, 8000.0), [(300.0, 3000.0), (150.0, 1000.0)]   # det_config [tdoa]
TOL = 50e-6                                                                    # mb_closure_tol_s


def load_wav_s16(path, t0=0.0, dur=0.0, peak=0.5):
    from math import gcd
    from scipy.io import wavfile
    from scipy.signal import resample_poly
    fs, d = wavfile.read(path)
    d = np.asarray(d, dtype=float)
    if d.ndim == 1:
        d = d[:, None]
    i0 = int(t0 * fs)
    i1 = len(d) if dur <= 0 else min(len(d), i0 + int(dur * fs))
    d = d[i0:i1, :4]
    if fs != CM.FS:
        g = gcd(CM.FS, fs)
        d = resample_poly(d, CM.FS // g, fs // g, axis=0)
    d *= peak * 32767 / max(np.abs(d).max(), 1e-30)
    return np.round(d).astype(np.int64)


def write_stim(fn, x):
    with open(fn, 'w') as f:
        for row in x:
            v = 0
            for c in row:
                v = (v << 16) | (int(c) & 0xFFFF)
            f.write(format(v, '016X') + '\n')


def load_stim(fn, n):
    out = np.zeros((n, 4), dtype=np.int64)
    for i, line in enumerate(open(fn)):
        if i >= n:
            break
        v = int(line.strip(), 16)
        for c in range(4):
            w = (v >> (48 - 16 * c)) & 0xFFFF
            out[i, c] = w - 65536 if w & 0x8000 else w
    return out


def host_jobs_for(events, cfg):
    """Processor jobs: half-window MB retry (band A) per MB? event, one flat SW job."""
    hj, sw_done = [], False
    for k, e in enumerate(events):
        if e['cls'] == 2 and len(hj) < 15:
            ln = cfg['mb_len'] // 2
            hj.append((e['frame'] + 2000, 1, 1, 0x8000 + k, CM.TS0 + e['mb_on'] - 5 * cfg['mb_pre'],
                       ln, cfg['mb_maxlag'], taper_step(ln)))
        if e['cls'] == 1 and not sw_done:
            sw_done = True
            hj.append((e['frame'] + 100, 0, 3, 0x9000 + k, CM.TS0 + e['sw_on'] - cfg['sw_pre'],
                       cfg['sw_len'], cfg['sw_maxlag'], cfg['sw_tstep']))
    return sorted(hj)


def prepare(a):
    names = []
    for w in a.wav:
        name = os.path.splitext(os.path.basename(w))[0]
        src = load_wav_s16(w, a.t0, a.dur, a.peak)
        write_stim(os.path.join(HERE, f'core_{name}.hex'), src)
        m = CM.run_core(src, CM.CFG, with_engine=False)
        hj = host_jobs_for(m['events'], CM.CFG)
        # a request after the end of the recording is never issued by the testbench: drop it
        nlate = sum(1 for h in hj if h[0] > len(src) - 64)
        hj = [h for h in hj if h[0] <= len(src) - 64]
        with open(os.path.join(HERE, f'core_{name}_hj.txt'), 'w') as f:
            for h in hj:
                f.write(" ".join(str(int(v)) for v in h) + "\n")
        names.append((name, len(src)))
        print(f"{name}: {len(src)} frames, {len(m['events'])} events, {len(m['jobs'])} jobs, "
              f"{len(hj)} processor jobs" + (f" ({nlate} dropped: requested after the end)" if nlate else ""))
    with open(os.path.join(HERE, 'core_cfg.txt'), 'w') as f:
        f.write(" ".join(str(v) for v in CM.cfg_list(CM.CFG)) + "\n")
    with open(os.path.join(HERE, 'core_list.txt'), 'w') as f:
        for n, nf in names:
            f.write(f"{n} {nf}\n")


def parse_ev(fn):
    V, T, J, X, R, Lw, E = [], [], {}, [], {}, {}, None
    for line in open(fn):
        t = line.split()
        if not t:
            continue
        v = list(map(int, t[1:]))
        if t[0] == 'V':
            V.append(v)
        elif t[0] == 'T':
            T.append(v)
        elif t[0] == 'J':
            J[(v[0], v[1], v[2])] = dict(type=v[3], start=v[4])
        elif t[0] == 'X':
            X.append(v)
        elif t[0] == 'L':
            Lw.setdefault((v[0], v[1], v[2]), {})[v[3]] = v[4:10]
        elif t[0] == 'R':
            R[(v[0], v[1], v[2])] = dict(type=v[3], err=v[4], ez=(v[5], v[6]), er=v[7:10],
                                         lag=v[10:16], pk=v[16:22], side=v[22:28], sh=v[28:34])
        elif t[0] == 'E':
            E = dict(underflow=v[0], late=v[1], ovf=v[2], s1_cf_ovf=v[3], s1_tl_drop=v[4],
                     s1_trig_lost=v[5], s1_late=v[6], frames=v[7], cycles=v[8])
    return V, T, J, X, R, Lw, E


def check(only=None):
    names = [l.split() for l in open(os.path.join(HERE, 'core_list.txt')) if l.strip()]
    all_ok, summary = True, []
    cfg = CM.CFG
    for name, nfr in names:
        if only and name not in only:
            continue
        nfr = int(nfr)
        pfx = os.path.join(HERE, f'core_{name}')
        src = load_stim(pfx + '.hex', nfr)
        hj = [tuple(map(int, l.split()))[1:] for l in open(pfx + '_hj.txt') if l.strip()]
        print(f"\n=== {name}: {nfr} frames ({nfr / CM.FS:.2f} s), {len(hj)} processor jobs")
        m = CM.run_core(src, cfg, hj)
        x, y, y_ts = m['x'], m['y'], m['y_ts']
        ok = True

        # 1. streams
        rx = np.loadtxt(pfx + '_x.txt', dtype=np.int64, ndmin=2)
        x_ok = len(rx) == len(x) and np.array_equal(rx[:, 0], np.arange(len(x)) + CM.TS0) \
            and np.array_equal(rx[:, 1:], x)
        ry = np.loadtxt(pfx + '_y.txt', dtype=np.int64, ndmin=2)
        y_ok = len(ry) == len(y) and np.array_equal(ry[:, 0], y_ts) \
            and np.array_equal(ry[:, 1], np.arange(len(y))) and np.array_equal(ry[:, 2:], y)
        print(f"  filt_cond / filt_mb_dec5 streams ({len(x)} / {len(y)} samples): "
              f"{'BIT-EXACT' if x_ok and y_ok else 'MISMATCH'}")
        ok &= x_ok and y_ok

        # 2. events / tails
        V, T, J, X, R, Lw, E = parse_ev(pfx + '_ev.txt')
        ev_ref = []
        for k, e in enumerate(m['events']):
            h = e['idx_hf']
            ev_ref.append([k, CM.TS0 + h, e['idx'] - h, e['idx_lf'] - h, e['sw_on'] - h, e['mb_pk'] - h,
                           e['mb_on'] - h, e['kind'], e['cls'], e['nrec'], e['stop'], e['snr_h'],
                           e['snr_l'], e['crest'], e['rise'], e['hfx'], e['prom']])
        tl_ref = [[CM.TS0 + t['idx_hf'], t['tail'] - t['idx_hf'], t['cap']] for t in m['tails']]
        ev_ok = [list(map(int, r)) for r in ev_ref] == V and sorted(map(list, tl_ref)) == sorted(T)
        ncls = [sum(e['cls'] == c for e in m['events']) for c in (1, 2)]
        print(f"  det records: {len(V)} events ({ncls[0]} SW, {ncls[1]} MB?), {len(T)} tails: "
              f"{'BIT-EXACT' if ev_ok else 'MISMATCH'}")
        if not ev_ok:
            print(f"    model {len(ev_ref)} events / {len(tl_ref)} tails")
        ok &= ev_ok

        # 3. jobs
        jref = {(j['id'], j['host'], j['band']): j for j in m['jobs']}
        j_ok = set(jref) == set(J) and all(
            J[k]['type'] == j['type'] and J[k]['start'] == j['st'] % (8192 if j['type'] == 0 else 4096)
            for k, j in jref.items() if k in J)
        print(f"  evt_sched jobs: {len(J)} ({sum(k[1] for k in J)} from the processor): "
              f"{'EXACT' if j_ok else 'MISMATCH'}")
        ok &= j_ok

        # 4. engine
        r_ok = set(R) == set(jref)
        for k, mr in m['results'].items():
            r = R.get(k)
            if r is None:
                continue
            L, Ex = jref[k]['L'], cfg['lwext']
            lw = Lw.get(k, {})
            lw_rtl = [[lw.get(i, [None] * 6)[p] for i in range(2 * (L + Ex) + 1)] for p in range(6)]
            same = (r['lag'], r['pk'], r['side'], r['sh'], tuple(r['ez']), list(r['er']), r['err']) == \
                (mr['lag'], mr['pk'], mr['side'], mr['sh'], tuple(mr['exp_z']), list(mr['exp_r']), 0) \
                and lw_rtl == mr['lw']
            r_ok &= same
            jref[k]['lw'] = lw_rtl
        print(f"  xc_engine results ({len(R)}): {'BIT-EXACT' if r_ok else 'MISMATCH'}")
        ok &= r_ok

        # 5. health
        h_ok = E is not None and E['underflow'] == 0 and E['late'] == 0 and E['ovf'] == 0 \
            and not X and E['s1_late'] == 0 and E['s1_cf_ovf'] == 0
        print(f"  underflow {E['underflow']}, late {E['late']}, overflow {E['ovf']}, det late "
              f"{E['s1_late']} / FIFO overflow {E['s1_cf_ovf']}  ({E['cycles'] / 1e8:.2f} s at 100 MHz)")
        ok &= h_ok

        # 6. TDOAs vs gs_det_tdoa.xcorr_tdoa on the same windows (informational)
        def closure(t):
            return max(abs(t[PAIRS.index((a_, b_))] - (t[PAIRS.index((0, b_))] - t[PAIRS.index((0, a_))]))
                       for (a_, b_) in PAIRS if a_ != 0)
        xf, yf = x.astype(float), y.astype(float)
        cache, groups = {}, {}
        for k, j in sorted(jref.items()):
            if 'lw' not in j or None in j['lw'][0]:
                continue
            fs = CM.FS if j['type'] == 0 else CM.FS // 5
            base = xf if j['type'] == 0 else yf
            if j['band'] == 3:
                sig = base
            else:
                bd = SW_BAND if j['type'] == 0 else MB_BANDS[j['band'] - 1]
                key = (j['type'], j['band'])
                if key not in cache:
                    cache[key] = np.stack([bandpass(base[:, c], fs, bd) for c in range(4)], axis=1)
                sig = cache[key]
            i0 = j['st'] - CM.TS0 if j['type'] == 0 else j['st']
            seg = sig[i0:i0 + j['len']]
            tf = [refine(j['lw'][p], j['L'], cfg['lwext']) / fs for p in range(6)]
            tr = [xcorr_repo(seg[:, a_], seg[:, b_], fs, 16, j['L'] / fs) for (a_, b_) in PAIRS]
            j['tau'] = tf
            g = ('SW' if j['type'] == 0 else 'MB') + ('' if j['band'] == 0 else
                                                       ' flat' if j['band'] == 3 else
                                                       ' band A' if j['band'] == 1 else ' band B') + \
                (f" {j['len']}" if j['host'] else '')
            groups.setdefault(g, []).append((max(abs(a - b) for a, b in zip(tf, tr)), closure(tf), closure(tr)))
        if groups:
            print("  TDOA vs gs_det_tdoa.xcorr_tdoa on the same windows (refined as on the processor), jobs whose"
                  f" Python closure <= {TOL * 1e6:.0f} us (mb_closure_tol_s):")
            for g, v in groups.items():
                u = [r for r in v if r[2] <= TOL]
                if not u:
                    print(f"    {g:14s}   0 of {len(v):2d} jobs usable")
                    continue
                d, cf_, cp = (np.array([r[i] for r in u]) * 1e6 for i in range(3))
                print(f"    {g:14s} {len(u):3d} of {len(v):2d} jobs: |FPGA - Python| median {np.median(d):5.1f}"
                      f" max {d.max():5.1f} us; closure FPGA {np.median(cf_):5.1f} / Python {np.median(cp):5.1f} us"
                      " (median)")
        # MB band choice (smallest worst closure), as the processor does it
        for kk in sorted({k[0] for k in jref if k[1] == 0 and k[2] in (1, 2)}):
            A, B = jref.get((kk, 0, 1), {}), jref.get((kk, 0, 2), {})
            if 'tau' in A and 'tau' in B:
                ca, cb = closure(A['tau']), closure(B['tau'])
                print(f"    event {kk}: MB closure band A {ca * 1e6:5.1f} us, band B {cb * 1e6:5.1f} us"
                      f" -> {'A' if ca <= cb else 'B'}")
        print(f"  -> {'PASS' if ok else 'FAIL'}")
        summary.append((name, ok))
        all_ok &= ok
    print("\n============================================================")
    for n, o in summary:
        print(f"  {n:20s} {'PASS' if o else 'FAIL'}")
    print(f" gsl_core: {'PASSED' if all_ok else 'FAILED'}")
    print("============================================================")
    return all_ok


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('cmd', choices=['prepare', 'check'])
    ap.add_argument('wav', nargs='*')
    ap.add_argument('--t0', type=float, default=0.0)
    ap.add_argument('--dur', type=float, default=0.0)
    ap.add_argument('--peak', type=float, default=0.5)
    ap.add_argument('--only', nargs='*', default=None)
    a = ap.parse_args()
    if a.cmd == 'prepare':
        prepare(a)
    else:
        sys.exit(0 if check(a.only) else 1)
