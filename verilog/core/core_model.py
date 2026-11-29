#!/usr/bin/env python3
"""
core_model.py -- bit-true model of gsl_core

    fe_cond -> hb_dec2 (50 kHz) -> s1fe (Stage-1 events) -> evt_sched (jobs) -> gcc_engine (TDOAs)
            -> mb_decim (20 kHz MB stream)

Library
    m = run_core(src, cfg, host_jobs=())     # src: [n, 4] s16 frames
        returns dict(x, y, y_ts, events, tails, jobs, results)
    CFG (defaults, 100 kHz), CFG_KEYS (order of the testbench cfg file)

Time base: x sample i has x_ts = i - 4 (fe_cond latency). s1fe runs at 50 kHz on
z = hb_dec2(x); z sample m is centred on x sample 2m. run_core returns the s1fe
records already converted to x samples (indices, differences, rise and the
emission frame doubled), as gsl_core outputs them, so an event index k is at
x_ts k - 4. y sample s has y_ts = (sel[s] - 4) - 31 (mb_decim), i.e.
y_ts = 5 s + y_ts[0].
"""
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
for d in ('../frontend', '../detect', '../corr'):
    sys.path.insert(0, os.path.join(HERE, d))

import s1fe_model                                        # noqa: E402
from corr_model import engine, taper_step, load_weights  # noqa: E402

FS = 100000
FS_S1 = 50000                                            # s1fe sample rate (hb_dec2 output)
TS0 = -4                                                 # x_ts of x sample 0

# det_config.ini [tdoa] (method = xcorr) at 100 kHz, PILAR-V (aperture 0.356 m):
#   SW window -1.5 / +3 ms, MB window -5 / +30 ms, max lag 1.1 * 0.356 / 343 = 1.14 ms
CFG = dict(
    fe_gain=[16384] * 4, fe_offset=[0] * 4, fe_dtrim=[0] * 4, fe_dcblk_en=1,
    mode=1, job_en=3, mb_bands=3,
    sw_pre=150, sw_len=450, sw_maxlag=114, sw_tstep=taper_step(450),
    mb_pre=100, mb_len=700, mb_maxlag=23, mb_tstep=taper_step(700),
    lwext=16,
    sw_band_lo=0, sw_band_hi=1024, sw_floor=0, mb_band_lo=0, mb_band_hi=1024, mb_floor=0)

CFG_KEYS = ['mode', 'job_en', 'mb_bands', 'sw_pre', 'sw_len', 'sw_maxlag', 'sw_tstep',
            'mb_pre', 'mb_len', 'mb_maxlag', 'mb_tstep', 'lwext', 'sw_band_lo', 'sw_band_hi',
            'sw_floor', 'mb_band_lo', 'mb_band_hi', 'mb_floor']


def cfg_list(c):
    return c['fe_gain'] + c['fe_offset'] + c['fe_dtrim'] + [c['fe_dcblk_en']] + [c[k] for k in CFG_KEYS]


# ----------------------------------------------------------------------
# front end (fe_cond, mb_decim)
# ----------------------------------------------------------------------
def rconv(v, s):
    return (v + ((1 << (s - 1)) - 1) + ((v >> s) & 1)) >> s


def sat18(v):
    return np.clip(v, -131072, 131071)


def read_hex18(fn):
    out = []
    for line in open(fn):
        v = int(line.strip(), 16)
        out.append(v - (1 << 18) if v & 0x20000 else v)
    return out


def fe_cond_model(src, cfg):
    """src: [n, 4] int16 frames. Returns x [n, 4] (x_ts = i - 4)."""
    tab = read_hex18(os.path.join(HERE, '..', 'frontend', 'fe_fdelay.hex'))
    n = len(src)
    x = np.zeros((n, 4), dtype=np.int64)
    for c in range(4):
        a = src[:, c].astype(np.int64) + cfg['fe_offset'][c]
        g = sat18(rconv(a * cfg['fe_gain'][c], 14))
        d = cfg['fe_dtrim'][c]
        p = min(abs(d), 128)
        coef = [tab[p * 9 + (8 - k if d < 0 else k)] for k in range(9)]
        acc = np.convolve(g, np.array(coef, dtype=np.int64))[:n]
        y = sat18(rconv(acc, 16))
        if cfg['fe_dcblk_en']:
            z = np.zeros(n, dtype=np.int64)
            dacc, yp = 0, 0
            yl = y.tolist()
            for i in range(n):
                dacc = dacc + ((yl[i] - yp) << 13) - (dacc >> 13)
                yp = yl[i]
                t = (dacc + 4095 + ((dacc >> 13) & 1)) >> 13
                z[i] = max(-131072, min(131071, t))
            x[:, c] = z
        else:
            x[:, c] = y
    return x


def mb_decim_model(x):
    """x: [n, 4]. Returns y [m, 4], y_ts, source index."""
    h = np.array(read_hex18(os.path.join(HERE, '..', 'frontend', 'decim63.hex')), dtype=np.int64)
    n = len(x)
    cnt = np.arange(1, n + 1)
    sel = np.where((cnt % 5 == 0) & (cnt >= 63))[0]
    y = np.zeros((len(sel), 4), dtype=np.int64)
    for c in range(4):
        acc = np.convolve(x[:, c], h)[:n]
        y[:, c] = sat18(rconv(acc[sel], 17))
    return y, (sel - 4) - 31, sel


# hb_dec2: 23-tap half-band /2 (Q17, DC gain 1), non-zero taps by offset from the centre
HB = {0: 65536, 1: 40780, 3: -11286, 5: 4602, 7: -1765, 9: 539, 11: -102}


def hb_dec2_model(x):
    """x: [n, 4] s18 (fe_cond). Returns z [m, 4] s24, z[m] centred on x sample 2m:
    z[m] = sat24((sum_k h[k] x16[2m + 11 - k] + 2^8) >> 9), produced once x[2m + 11] exists."""
    x16 = ((np.asarray(x, dtype=np.int64) + 32768) & 0xFFFF) - 32768
    n = len(x16)
    m = (n - 12) // 2 + 1 if n >= 12 else 0
    h = np.zeros(23, dtype=np.int64)
    for o, v in HB.items():
        h[11 + o] = v
        h[11 - o] = v
    z = np.zeros((m, 4), dtype=np.int64)
    idx = 2 * np.arange(m) + 11
    for c in range(4):
        acc = np.convolve(x16[:, c], h)[:n]
        z[:, c] = np.clip((acc[idx] + 256) >> 9, -8388608, 8388607)
    return z


S1_TIME_KEYS = ('idx', 'idx_hf', 'idx_lf', 'sw_on', 'mb_pk', 'mb_on', 'rise')


def s1_to_x(events, tails):
    """s1fe records (50 kHz indices) -> x-sample units, as gsl_core converts them."""
    ev = []
    for e in events:
        e = dict(e)
        for k in S1_TIME_KEYS:
            e[k] = 2 * int(e[k])
        e['frame'] = 2 * int(e['frame']) + 11          # x frame of the z sample
        ev.append(e)
    tl = []
    for t in tails:
        t = dict(t)
        t['idx_hf'] = 2 * int(t['idx_hf'])
        t['tail'] = 2 * int(t['tail'])
        tl.append(t)
    return ev, tl


# ----------------------------------------------------------------------
# scheduler + engine
# ----------------------------------------------------------------------
def mb_index(t, y_ts0):
    """20 kHz sample nearest to x_ts time t (evt_sched)."""
    return (t - y_ts0 + 2) // 5


def make_jobs(events, cfg, y_ts0, host_jobs=()):
    """Jobs as evt_sched builds them: list of dicts keyed by (id, host, band)."""
    jobs = []
    for k, e in enumerate(events):
        if e['cls'] == 1 and cfg['job_en'] & 1:
            st = TS0 + e['sw_on'] - cfg['sw_pre']
            jobs.append(dict(id=k, host=0, band=0, type=0, st=st, len=cfg['sw_len'],
                             L=cfg['sw_maxlag'], tstep=cfg['sw_tstep']))
        if e['cls'] == 2 and cfg['job_en'] & 2:
            s = mb_index(TS0 + e['mb_on'] - 5 * cfg['mb_pre'], y_ts0)
            for band in (1, 2):
                if cfg['mb_bands'] & (1 << (band - 1)):
                    jobs.append(dict(id=k, host=0, band=band, type=1, st=s, len=cfg['mb_len'],
                                     L=cfg['mb_maxlag'], tstep=cfg['mb_tstep']))
    for h in host_jobs:
        typ, band, tag, start, ln, L, ts = h
        st = mb_index(start, y_ts0) if typ else start
        jobs.append(dict(id=tag, host=1, band=band, type=typ, st=st, len=ln, L=L, tstep=ts))
    return jobs


def job_window(j, x, y):
    if j['type'] == 0:
        i0 = j['st'] - TS0
        return [[int(v) for v in x[i0:i0 + j['len'], c]] for c in range(4)]
    return [[int(v) for v in y[j['st']:j['st'] + j['len'], c]] for c in range(4)]


def run_core(src, cfg=CFG, host_jobs=(), with_engine=True):
    x = fe_cond_model(src, cfg)
    y, y_ts, _ = mb_decim_model(x)
    s1 = s1fe_model.S1FE(FS_S1).run(hb_dec2_model(x))
    events, tails = s1_to_x(s1['events'], s1['tails'])
    jobs = make_jobs(events, cfg, int(y_ts[0]), host_jobs)
    results = {}
    if with_engine:
        w = load_weights(os.path.join(HERE, '..', 'corr', 'xcw_100k.hex'))
        for j in jobs:
            win = job_window(j, x, y)
            lo, hi, fl = ((cfg['sw_band_lo'], cfg['sw_band_hi'], cfg['sw_floor']) if j['type'] == 0 else
                          (cfg['mb_band_lo'], cfg['mb_band_hi'], cfg['mb_floor']))
            results[(j['id'], j['host'], j['band'])] = engine(
                win, j['L'], mode=cfg['mode'], bank=j['band'], tstep=j['tstep'], lo=lo, hi=hi,
                floor=fl, weights=w, E=cfg['lwext'])
    return dict(x=x, y=y, y_ts=y_ts, events=events, tails=tails, jobs=jobs, results=results)
