#!/usr/bin/env python3
"""s1fe_model.py -- bit-true model of the Stage-1 feature front end (verilog/detect).

Integer model of what the RTL computes, sample by sample, following python/gs_det_events.py
(Stage 1, method = classify): band filters, Hilbert envelopes, moving averages, streaming noise
floors, candidate peaks, and per-candidate features with the SW / MB? / - class. The RTL must
reproduce every record of this model exactly (see tb_s1fe.v and run_s1fe.py).

    python s1fe_model.py rec.wav [--fs-tag 51k2] [--dump out.txt]

Uses numba when available (about 100x faster); the pure-Python fallback gives the same numbers.

Number formats (see readme.md for the reasoning):
  input           s24 per channel, scaled << 5 into the filters (saturation +-2^30)
  biquads         Q3.29 coefficients, section y = g*(x - x2) - a1*y1 - a2*y2, rounded >> 29
  Hilbert         two chains of 4 allpass sections in z^-2 (Q3.29), chain A input delayed 1 sample
  magnitude       floor(sqrt(I^2 + Q^2)), summed over the 4 channels (not divided: scale-free)
  moving average  trailing sums (not divided)
  F16             unsigned pseudo-float {e[5:0], m[9:0]}: v < 1024 -> v; else e = msb - 9, m = next
                  10 bits (truncated). Unsigned compare of F16 codes = compare of values.
  L               log2 in units of 2^-10 octave: msb * 1024 + LOG_LUT[next 10 bits]
  noise floors    median trackers on L, state in 2^-20 octave
"""
import argparse
import math
import os
import sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import gen_s1fe as G  # noqa: E402

try:
    from numba import njit
except ImportError:              # pure Python fallback (slow)
    def njit(*a, **k):
        if a and callable(a[0]):
            return a[0]
        return lambda f: f

LOG_LUT = np.array(G.LOG_LUT, dtype=np.int64)
EXP_LUT = np.array(G.EXP_LUT, dtype=np.int64)
SAT = (1 << 30) - 1
NBAND = 4            # bb, hf, mb, tail
ENV_OF = (1, 2, 3)   # envelope bands: hf, mb, tail


# ------------------------------------------------------------------ scalar helpers (numba)
@njit(cache=True)
def sat30(v):
    if v > SAT:
        return SAT
    if v < -SAT - 1:
        return -SAT - 1
    return v


@njit(cache=True)
def bitlen(v):
    n = 0
    while v > 0:
        v >>= 1
        n += 1
    return n


@njit(cache=True)
def isqrt64(v):
    """floor(sqrt(v)) for 0 <= v < 2^62, bit-serial (as the RTL)."""
    res = 0
    bit = 1 << 62
    while bit > v:
        bit >>= 2
    while bit != 0:
        if v >= res + bit:
            v -= res + bit
            res = (res >> 1) + bit
        else:
            res >>= 1
        bit >>= 2
    return res


@njit(cache=True)
def f16(v):
    if v < 1024:
        return v
    p = bitlen(v) - 1
    return ((p - 9) << 10) | ((v >> (p - 10)) & 1023)


@njit(cache=True)
def lin(f):
    e = f >> 10
    m = f & 1023
    if e == 0:
        return m
    return (1024 + m) << (e - 1)


@njit(cache=True)
def log2q(v, lut):
    if v <= 0:
        return 0
    p = bitlen(v) - 1
    if p < 10:
        mant = (v << (10 - p)) & 1023
    else:
        mant = (v >> (p - 10)) & 1023
    return p * 1024 + lut[mant]


@njit(cache=True)
def sf16(v):
    """signed pseudo-float for broadband samples: {sign, e[4:0], m[9:0]}."""
    a = -v if v < 0 else v
    code = f16(a)
    return code | (32768 if v < 0 else 0)


@njit(cache=True)
def slin(c):
    v = lin(c & 32767)
    return -v if c & 32768 else v


def exp2q(nq):
    """2^(nq / 1024) as an integer (nq >= 0, units of 2^-10 octave)."""
    nq = max(0, nq)
    p, f = nq >> 10, nq & 1023
    return ((1024 + int(EXP_LUT[f])) << p) >> 10


# ------------------------------------------------------------------ streaming part
@njit(cache=True)
def _stream(x, bq, ap, W_HF, W5, W1, W10, lut, N_INIT, N_FAST, STEP_FAST, STEP_SLOW, L_QUIET):
    n, nch = x.shape
    # biquad states [band, sec, ch, (x1, x2, y1, y2)]
    sb = np.zeros((NBAND, 4, nch, 4), np.int64)
    # Hilbert states [env, chain, sec, ch, (x1, x2, y1, y2)] and the 1-sample delay [env, ch]
    sh = np.zeros((3, 2, 4, nch, 4), np.int64)
    dly = np.zeros((3, nch), np.int64)
    # moving-average histories
    h_hf = np.zeros(W_HF, np.int64)
    h_hf5 = np.zeros(W5, np.int64)
    h_lf5 = np.zeros(W5, np.int64)
    h_ec = np.zeros(W1, np.int64)
    h_bb = np.zeros(W10, np.int64)
    s_hf = 0
    s_hf5 = 0
    s_lf5 = 0
    s_ec = 0
    s_bb = 0
    o_hf = np.zeros(n, np.int64)
    o_hf5 = np.zeros(n, np.int64)
    o_lf5 = np.zeros(n, np.int64)
    o_ec = np.zeros(n, np.int64)
    o_bb = np.zeros(n, np.int64)
    o_raw = np.zeros((n, nch), np.int64)
    o_nt = np.zeros((n, 4), np.int64)       # trackers after this frame: hf5, lf5, ec, bb
    o_q = np.zeros(n, np.uint8)
    nt = np.zeros(4, np.int64)
    env = np.zeros(3, np.int64)
    io = np.zeros(2, np.int64)
    vals = np.zeros(4, np.int64)
    for t in range(n):
        env[:] = 0
        for c in range(nch):
            v = x[t, c] << 5
            for b in range(NBAND):
                u = v
                for s in range(4):
                    g = bq[b, s, 0]
                    a1 = bq[b, s, 1]
                    a2 = bq[b, s, 2]
                    acc = g * (u - sb[b, s, c, 1]) - a1 * sb[b, s, c, 2] - a2 * sb[b, s, c, 3]
                    y = sat30((acc + (1 << 28)) >> 29)
                    sb[b, s, c, 1] = sb[b, s, c, 0]
                    sb[b, s, c, 0] = u
                    sb[b, s, c, 3] = sb[b, s, c, 2]
                    sb[b, s, c, 2] = y
                    u = y
                if b == 0:
                    o_raw[t, c] = u
                else:
                    e = b - 1
                    for ch in range(2):               # chain A (input delayed) and chain B
                        w = dly[e, c] if ch == 0 else u
                        for s in range(4):
                            cc = ap[ch * 4 + s]
                            tt = (cc * (w + sh[e, ch, s, c, 3]) + (1 << 28)) >> 29
                            y = sat30(tt - sh[e, ch, s, c, 1])
                            sh[e, ch, s, c, 1] = sh[e, ch, s, c, 0]
                            sh[e, ch, s, c, 0] = w
                            sh[e, ch, s, c, 3] = sh[e, ch, s, c, 2]
                            sh[e, ch, s, c, 2] = y
                            w = y
                        io[ch] = w
                    dly[e, c] = u
                    env[e] += isqrt64(io[0] * io[0] + io[1] * io[1])
        # moving averages (trailing sums)
        k = t % W_HF
        s_hf += env[0] - h_hf[k]
        h_hf[k] = env[0]
        k = t % W5
        s_hf5 += s_hf - h_hf5[k]
        h_hf5[k] = s_hf
        s_lf5 += env[1] - h_lf5[k]
        h_lf5[k] = env[1]
        k = t % W1
        s_ec += env[1] - h_ec[k]
        h_ec[k] = env[1]
        k = t % W10
        s_bb += env[2] - h_bb[k]
        h_bb[k] = env[2]
        o_hf[t] = s_hf
        o_hf5[t] = s_hf5
        o_lf5[t] = s_lf5
        o_ec[t] = s_ec
        o_bb[t] = s_bb
        # noise-floor trackers (median of L), then the quiet flag
        vals[0] = s_hf5
        vals[1] = s_lf5
        vals[2] = s_ec
        vals[3] = s_bb
        for i in range(4):
            lx = log2q(vals[i], lut) << 10
            if t == N_INIT:
                nt[i] = lx
            elif t > N_INIT:
                st = STEP_FAST if t < N_FAST else STEP_SLOW
                if lx > nt[i]:
                    nt[i] += st
                elif lx < nt[i]:
                    nt[i] -= st
            o_nt[t, i] = nt[i]
        if t >= N_INIT and log2q(s_bb, lut) < (nt[3] >> 10) + L_QUIET:
            o_q[t] = 1
    return o_hf, o_hf5, o_lf5, o_ec, o_bb, o_raw, o_nt, o_q


@njit(cache=True)
def _f16_arr(v):
    out = np.zeros(len(v), np.int64)
    for i in range(len(v)):
        out[i] = f16(v[i])
    return out


@njit(cache=True)
def _lin_arr(f):
    out = np.zeros(len(f), np.int64)
    for i in range(len(f)):
        out[i] = lin(f[i])
    return out


@njit(cache=True)
def _sf16_arr(v):
    out = np.zeros(v.shape, np.int64)
    for i in range(v.shape[0]):
        for c in range(v.shape[1]):
            out[i, c] = slin(sf16(v[i, c]))
    return out


@njit(cache=True)
def _greedy(v, lo, hi, E, sel, n_sel):
    """peak_list's greedy selection on v[lo:hi]: repeatedly take the largest remaining value
    (first one on ties), then zero [p - E, p + E). Points already zeroed by earlier selections
    (sel[:n_sel]) are excluded first. Returns the selected positions in pick order."""
    m = hi - lo
    alive = np.ones(m, np.uint8)
    for i in range(n_sel):
        p = sel[i]
        for j in range(max(lo, p - E), min(hi, p + E)):
            alive[j - lo] = 0
    out = []
    while True:
        best = -1
        bv = -1
        for j in range(m):
            if alive[j] and v[lo + j] > bv:
                bv = v[lo + j]
                best = j
        if best < 0:
            break
        p = lo + best
        out.append(p)
        for j in range(max(lo, p - E), min(hi, p + E)):
            alive[j - lo] = 0
    return out


@njit(cache=True)
def _cand(hf5d, lf5d, ntf, lut, D_MAX, DEC, E_HF, E_LF, B, L_CAND, C_START, n):
    """Candidate peaks (s1_cand.v): the greedy selection of gs_det_events.peak_list, run on the
    decimated envelopes in blocks of B points. A block decides the points in [D, T - 3 E_LF), using
    the data up to T and the earlier selections; the margin covers the points a later, stronger
    peak could still exclude (the same margin for both envelopes keeps the candidates in index
    order). Rows (frame, idx, kind, n_hf5, n_lf5, n_ec); kind 0 = hf."""
    out = []
    sel_h = np.zeros(64, np.int64)
    sel_l = np.zeros(64, np.int64)
    nh = 0
    nl = 0
    dh = 0          # first undecided point
    dl = 0
    for t in range(n):
        an = t - D_MAX
        if an < 0 or an % DEC != 0:
            continue
        T = an // DEC + 1                    # decimated points [0, T) are available
        if T % B != 0:
            continue
        rows = []
        for kind in range(2):
            v = hf5d if kind == 0 else lf5d
            E = E_HF if kind == 0 else E_LF
            sel = sel_h if kind == 0 else sel_l
            ns = nh if kind == 0 else nl
            D = dh if kind == 0 else dl
            lim = T - 3 * E_LF                  # same for both kinds: candidates leave in index order
            if lim <= D:
                continue
            picks = _greedy(v, D, T, E, sel, ns)
            keep = [p for p in picks if p < lim]
            keep.sort()
            for p in keep:
                # remember the selection (only the last 64; older ones are > E away)
                if ns == 64:
                    for i in range(63):
                        sel[i] = sel[i + 1]
                    ns = 63
                sel[ns] = p
                ns += 1
                nt_i = 0 if kind == 0 else 1
                if log2q(lin(v[p]), lut) - (ntf[t, nt_i] >> 10) >= L_CAND and p * DEC >= C_START:
                    rows.append((p, kind))
            if kind == 0:
                nh = ns
                dh = lim
            else:
                nl = ns
                dl = lim
        # index order; at the same index hf first (cand.setdefault)
        rows.sort()
        last = -1
        for p, kind in rows:
            if p == last:
                continue
            last = p
            out.append((t, p * DEC, kind, ntf[t, 0], ntf[t, 1], ntf[t, 2]))
    return out


# ------------------------------------------------------------------ the model
class S1FE:
    def __init__(self, fs, tag=None):
        self.c = G.make_cfg(fs)
        c = self.c
        self.bq = np.array([c["sos"][n] for n, _, _ in G.BANDS], dtype=np.int64)   # [band, sec, 3]
        self.ap = np.array(c["ap"], dtype=np.int64)

    def run(self, x):
        """x: int array (n, 4) of s24 samples. Returns dict with events, tails, stats."""
        c = self.c
        x = np.ascontiguousarray(np.asarray(x, dtype=np.int64))
        hf, hf5, lf5, ec, bb, raw, nt, q = _stream(
            x, self.bq, self.ap, c["W_HF"], c["W5"], c["W1"], c["W10"], LOG_LUT, c["N_INIT"],
            c["N_FAST"], c["STEP_FAST"], c["STEP_SLOW"], c["L_QUIET"])
        n = len(x)
        self.n = n
        self.nt = nt
        # aligned rings (index = Python sample index): stream value of frame t -> index t - D
        A = lambda v, d: v[d:]
        self.HF = _f16_arr(A(hf, c["D_HF"]))
        self.HF5 = _f16_arr(A(hf5, c["D_HF5"]))
        self.LF5 = _f16_arr(A(lf5, c["D_LF5"]))
        self.EC = _f16_arr(A(ec, c["D_EC"]))
        self.Q = A(q, c["D_BBQ"])
        self.BB = _sf16_arr(A(raw, c["D_BBR"]))      # linear values of the stored signed F16
        self.HFl, self.HF5l = _lin_arr(self.HF), _lin_arr(self.HF5)
        self.LF5l, self.ECl = _lin_arr(self.LF5), _lin_arr(self.EC)
        dec = c["DEC"]
        self.HF5D = self.HF5[::dec].copy()
        self.LF5D = self.LF5[::dec].copy()
        cands = _cand(self.HF5D, self.LF5D, nt, LOG_LUT, c["D_MAX"], dec, c["E_HF"], c["E_LF"], c["B_CAND"],
                      c["L_CAND"], c["C_START"], n)
        self.cands = cands
        events, tails = [], []
        self.recent = []          # idx_hf of the last 4 emitted events
        self.recent_sw = []       # idx_hf of the last 4 emitted SW events
        self.stats = dict(min_back=10 ** 9, clamped=0)
        last = n - 1 - c["D_MAX"]                    # newest index present in every ring
        for row in cands:
            if row[1] + c["L_F"] > last:              # the RTL never gets to these
                continue
            ev = self.feature(row)
            if ev is None:
                continue
            events.append(ev)
            if ev["cls"] == 1:
                tl = self.tail(ev)
                if tl["cap"] != 2:                      # cap 2: recording ended first
                    tails.append(tl)
        return dict(events=events, tails=tails, cands=cands, nt=nt, cfg=c)

    # ---- per-candidate feature engine (s1_feat.v)
    def _hi(self, a, b, hi):
        if b > hi + 1:
            self._clamp = True
            b = hi + 1
        return a, b

    def _argmax(self, arr, a, b, hi):
        a, b = self._hi(a, b, hi)
        self.stats["min_back"] = min(self.stats["min_back"], self._top - a)
        seg = arr[a:b]
        return a + int(np.argmax(seg))           # first maximum

    def at(self, idx, lf_origin, nh, nl, hi):
        c = self.c
        if lf_origin:
            pl0 = self._argmax(self.LF5, idx - c["T10"], idx + c["T10"], hi)
            a, b = pl0 - c["T8"], pl0 + c["T3"]
        else:
            a, b = idx - c["T10"], idx + c["T20"]
        ph = self._argmax(self.HF, a, b, hi)
        a2, b2 = self._hi(a, b, hi)
        hf5max = int(self.HF5[a2:b2].max())
        snr_h = log2q(lin(hf5max), LOG_LUT) - (nh >> 10)
        la, lb = (ph - c["T3"], ph + c["T12"]) if lf_origin else (a, b)
        pl = self._argmax(self.LF5, la, lb, hi)
        snr_l = log2q(int(self.LF5l[pl]), LOG_LUT) - (nl >> 10)
        # prominence background: lower median of the decimated MB envelope 250..50 ms before
        dec = c["DEC"]
        j0 = max(0, -(-(pl - c["T250"]) // dec))
        j1 = -(-max(1, pl - c["T50"]) // dec)
        vals = np.sort(self.LF5D[j0:j1])
        bg = int(vals[(len(vals) - 1) // 2]) if len(vals) else 0
        self.stats["min_back"] = min(self.stats["min_back"], self._top - j0 * dec)
        # crest: hf[ph] / mean(hf[ph-5ms : ph+15ms])
        w0, w1 = self._hi(ph - c["T5"], ph + c["T15"], hi)
        s = int(self.HFl[w0:w1].sum())
        crest = log2q(int(self.HFl[ph]) * (w1 - w0), LOG_LUT) - log2q(s, LOG_LUT)
        rise = self.rise(ph, hi)
        prom = log2q(int(self.LF5l[pl]), LOG_LUT) - log2q(lin(bg), LOG_LUT)
        return dict(idx_hf=ph, idx_lf=pl, snr_h=snr_h, snr_l=snr_l, crest=crest, rise=rise,
                    hfx=snr_h - snr_l, prom=prom)

    def rise(self, ph, hi):
        """_rise_ms in samples: returns r1 + r2 (the two middle channel values of 4)."""
        c = self.c
        out = []
        w0, w1 = self._hi(ph - c["T1"], ph + c["T1"], hi)
        for ch in range(self.BB.shape[1]):
            s = self.BB[:, ch]
            a = np.abs(s[w0:w1])
            amax = int(a.max())
            first = w0 + int(np.flatnonzero(2 * a >= amax)[0])
            q1 = min(w1, first + c["TQ"] + 1)
            sg = int(np.sign(s[first]))
            p = first + int(np.argmax(sg * s[first:q1]))
            v = int(s[p])
            sg2 = int(np.sign(v))
            p0 = p - c["T5"]
            self.stats["min_back"] = min(self.stats["min_back"], self._top - p0)
            seg = sg2 * s[p0:p + 1]
            av = abs(v)
            lo = np.flatnonzero(10 * seg < av)
            i10 = int(lo[-1]) if lo.size else 0
            i90 = i10 + int(np.flatnonzero(10 * seg[i10:] >= 9 * av)[0])
            out.append(i90 - i10)
        out.sort()
        return out[1] + out[2]

    def feature(self, row):
        c = self.c
        t, idx, kind, nh, nl, ne = row
        hi = idx + c["L_F"]
        self._top = hi
        lf_origin = kind == 1
        self._clamp = False
        f = self.at(idx, lf_origin, nh, nl, hi)
        nrec = 0
        if self._clamp:
            self.stats["clamped"] += 1
        stop = False
        if not lf_origin:
            i = idx
            for _ in range(3):
                if f["idx_hf"] == i:
                    break
                i = f["idx_hf"]
                self._clamp = False
                f2 = self.at(i, False, nh, nl, hi)
                if self._clamp:
                    stop = True
                    break
                f = f2
                nrec += 1
        ph = f["idx_hf"]
        if any(abs(ph - e) < c["T3"] for e in self.recent):
            return None
        snr_h, crest, rise = f["snr_h"], f["crest"], f["rise"]
        if snr_h >= c["L_SW_SNR"] and crest >= c["L_SW_CREST"] and rise <= c["RISE2_MAX"]:
            cls = 1
        elif f["snr_l"] >= c["L_MB_SNR"] and f["hfx"] <= c["L_MB_HFX"] and f["prom"] >= c["L_MB_PROM"]:
            cls = 2
        else:
            cls = 0
        # SW onset: onset(hf, ph, 2 ms, 0.3)
        a = ph - c["T2"]
        ref = 3 * int(self.HFl[ph])
        sw_on = a
        for j in range(ph, a - 1, -1):
            if 10 * int(self.HFl[j]) < ref:
                sw_on = j + 1
                break
        # MB peak / onset: onset_sustained on the causal 1 ms envelope
        pl = f["idx_lf"]
        self._clamp = False
        pk = self._argmax(self.EC, pl - c["T10"], pl + c["T20"], hi)
        back = c["T10"] + (pk - pl)
        prev = [e for e in self.recent_sw if e < pk]
        if prev:
            back = max(c["T1"], min(back, pk - max(prev) - c["T3"]))
        a = pk - back
        self.stats["min_back"] = min(self.stats["min_back"], self._top - a)
        floor = exp2q(int(ne) >> 10)
        epk = int(self.ECl[pk])
        thr10 = 10 * floor + 3 * max(epk - floor, 0)
        w = min(c["HOLD"], pk - a + 1)
        mb_on = pk
        run = 0
        for j in range(a, pk + 1):
            run = run + 1 if 10 * int(self.ECl[j]) >= thr10 else 0
            if run >= w:
                mb_on = j - w + 1
                break
        ev = dict(idx=idx, kind=kind, idx_hf=ph, idx_lf=pl, snr_h=snr_h, snr_l=f["snr_l"], crest=crest,
                  rise=rise, hfx=f["hfx"], prom=f["prom"], cls=cls, sw_on=sw_on, mb_pk=pk, mb_on=mb_on,
                  nrec=nrec, stop=int(stop), frame=t)
        self.recent = (self.recent + [ph])[-4:]
        if cls == 1:
            self.recent_sw = (self.recent_sw + [ph])[-4:]
        return ev

    def tail(self, ev):
        """End of the SW echo tail (detect_shots: first 2 ms step from idx_hf + 10 ms after which
        the 50 Hz-4 kHz envelope stays quiet for 30 ms), capped at TAIL_MAX."""
        c = self.c
        k0 = ev["idx_hf"] + c["T10"]
        k = k0
        Q = self.Q
        cap = 0
        while True:
            if k - k0 > c["TAIL_MAX"]:
                cap = 1
                break
            if k + c["T30"] > len(Q):
                cap = 2
                break
            if Q[k:k + c["T30"]].all():
                break
            k += c["T2"]
        return dict(idx_hf=ev["idx_hf"], tail=k, cap=cap)


# ------------------------------------------------------------------ I/O helpers
def load_wav_s24(path, peak=0.5):
    """Read a recording and scale it to s24 (common gain: largest |x| -> peak * full scale)."""
    from scipy.io import wavfile
    fs, d = wavfile.read(path)
    d = np.asarray(d, dtype=float)
    if d.ndim == 1:
        d = d[:, None]
    g = peak * (1 << 23) / max(np.abs(d).max(), 1e-30)
    return fs, np.round(d * g).astype(np.int64), d


CLS = {0: "-", 1: "SW", 2: "MB?"}
EV_FIELDS = ["idx", "kind", "idx_hf", "idx_lf", "snr_h", "snr_l", "crest", "rise", "hfx", "prom", "cls",
             "sw_on", "mb_pk", "mb_on", "nrec", "stop"]


def format_event(e):
    return "EV " + " ".join(str(int(e[k])) for k in EV_FIELDS)


def format_tail(t):
    return f"TL {t['idx_hf']} {t['tail']} {t['cap']}"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("wav")
    ap.add_argument("--dump", default=None, help="write EV / TL lines (the RTL log format)")
    a = ap.parse_args()
    fs, x, _ = load_wav_s24(a.wav)
    m = S1FE(fs)
    r = m.run(x[:, :4])
    k = 20 * math.log10(2) / 1024
    for e in r["events"]:
        print(f"{e['idx_hf'] / fs:8.4f} s  {CLS[e['cls']]:3s}  HF {e['snr_h'] * k:5.1f}  LF {e['snr_l'] * k:5.1f}  "
              f"crest {e['crest'] * k:5.1f}  rise {e['rise'] / 2 / fs * 1e3:6.3f} ms  HF-LF {e['hfx'] * k:+6.1f}  "
              f"prom {e['prom'] * k:5.1f}")
    for t in r["tails"]:
        print(f"tail {t['idx_hf'] / fs:.4f} -> {t['tail'] / fs:.4f} s")
    if a.dump:
        with open(a.dump, "w") as f:
            for e in r["events"]:
                f.write(format_event(e) + "\n")
            for t in r["tails"]:
                f.write(format_tail(t) + "\n")


if __name__ == "__main__":
    main()
