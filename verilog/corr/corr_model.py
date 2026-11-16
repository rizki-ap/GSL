#!/usr/bin/env python3
"""
corr_model.py
Bit-true model of the correlation engine (gcc_engine: gcc_loader -> fft2048 x2
-> xspec -> fft2048 IFFT x3 -> peak_search), plus the float references used to
score it against python/gs_det_tdoa.py.

Library
    job = engine(win, L, mode=1, bank=0, tstep=..., lo=0, hi=1024, floor=0, E=16)
        win: 4 lists of ring samples (window length = len(win[0]))
        returns dict(lag, pk, side, lw, exp_z, exp_r, sh, x, W, R)
    t = refine(lw_of_one_pair, L, E)       # HPS / Nios sub-sample refinement (samples)
    t = xcorr_repo(x1, x2, fs, 16, max_lag_s)   # gs_det_tdoa.xcorr_tdoa, verbatim

Modes: 0 PHAT (gs_det_tdoa.gcc_phat), 1 XCORR (gs_det_tdoa.xcorr_tdoa, the default
of det_config [tdoa] method = xcorr). See xspec.v and gen_corr_rom.py.
"""
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from fft2048_model import fft2048, N          # noqa: E402
from gen_rsqrt_rom import rsqrt_rom           # noqa: E402
from gen_corr_rom import taper_rom, taper_step  # noqa: E402,F401

HALF = N // 2
OMAX = 32767
ROM = rsqrt_rom()
TAPER = taper_rom()
PAIRS = [(0, 1), (0, 2), (0, 3), (1, 2), (1, 3), (2, 3)]
MASK36 = (1 << 36) - 1
MASK53 = (1 << 53) - 1


def read_hex(fn, signed_bits=None):
    out = []
    with open(fn) as f:
        for line in f:
            line = line.strip()
            if line:
                v = int(line, 16)
                if signed_bits and v >= 1 << (signed_bits - 1):
                    v -= 1 << signed_bits
                out.append(v)
    return out


def load_weights(fn=os.path.join(HERE, "xcw_100k.hex")):
    w = read_hex(fn)
    return [w[b * HALF:(b + 1) * HALF] for b in range(4)]


# ----------------------------------------------------------------------
# gcc_loader: taper, pad
# ----------------------------------------------------------------------
def taper_q15(n, length, tstep):
    if tstep == 0:
        return 32768
    p = min(n, length - 1 - n)
    pi = p * tstep
    if pi >> 24:
        return 32768
    return TAPER[(pi >> 16) & 255]


def loader(win, tstep):
    """4 channel windows (ints) -> tapered, zero-padded to N."""
    length = len(win[0])
    t = [taper_q15(n, length, tstep) for n in range(length)]
    return [[(int(v) * t[n] + 16384) >> 15 for n, v in enumerate(ch)] + [0] * (N - length)
            for ch in win]


# ----------------------------------------------------------------------
# xspec
# ----------------------------------------------------------------------
def half_rnd(s):
    return (s + 1) >> 1


def unpack(zk, zm):
    zr, zi = zk
    mr, mi = zm
    xa = (half_rnd(zr + mr), half_rnd(zi - mi))
    xb = (half_rnd(zi + mi), half_rnd(mr - zr))
    return xa, xb


def _mag1(v):
    return (v if v >= 0 else ~v) & MASK36


def _rnd_clamp(x, s):
    t = x + ((1 << (s - 1)) - 1) + ((x >> s) & 1)
    t >>= s
    return max(-OMAX, min(OMAX, t))


def phat(xa, xb, esum=0, floor=0):
    """G = Xb * conj(Xa), normalised to ~32767. Mirrors xspec_unit.v mode 0."""
    ar, ai = xa
    br, bi = xb
    gr = br * ar + bi * ai
    gi = bi * ar - br * ai
    mor = _mag1(gr) | _mag1(gi)
    m = mor.bit_length() - 1 if mor else 0
    if (gr == 0 and gi == 0) or (m + esum < floor):
        return 0, 0
    if m >= 16:
        nr, ni = gr >> (m - 16), gi >> (m - 16)
    else:
        nr, ni = gr << (16 - m), gi << (16 - m)
    q = nr * nr + ni * ni
    if q >= (1 << 35):
        q = (1 << 35) - 1
    e17 = (q >> 34) & 1
    idx = ((q >> 26) if e17 else (q >> 24)) & 0x3FF
    y = ROM[idx]
    return _rnd_clamp(nr * y, 18 + e17), _rnd_clamp(ni * y, 18 + e17)


def _magp(v):
    return (v if v >= 0 else ~v) & MASK53


def _rnd_sh(x, s):
    t = x
    if s:
        t = (x + ((1 << (s - 1)) - 1) + ((x >> s) & 1)) >> s
    return max(-OMAX, min(OMAX, t))


def _cross(xa, xb):
    ar, ai = xa
    br, bi = xb
    return br * ar + bi * ai, bi * ar - br * ai


def sh_of(v):
    m = v.bit_length() - 1 if v else 0
    return m - 14 if m > 14 else 0


def xspec(Z0, Z1, lo=0, hi=HALF, e0=0, e1=0, floor=0, mode=0, wbank=None):
    """Return (W0..W2 as lists of (re, im) in NATURAL order, shifts[6])."""
    bins = []
    for k in range(HALF + 1):
        km = (N - k) % N
        x0, x1 = unpack(Z0[k], Z0[km])
        x2, x3 = unpack(Z1[k], Z1[km])
        bins.append((k, km, [x0, x1, x2, x3]))
    sh = [0] * 6
    if mode:
        mor = [0] * 6
        for k, km, X in bins:
            if not (lo <= k <= hi):
                continue
            w = wbank[k] if k < HALF else 0
            for j, (a, b) in enumerate(PAIRS):
                gr, gi = _cross(X[a], X[b])
                mor[j] |= _magp(gr * w) | _magp(gi * w)
        sh = [sh_of(v) for v in mor]
    W = [[(0, 0)] * N for _ in range(3)]
    es = [e0 + e0, e0 + e1, e0 + e1, e0 + e1, e0 + e1, e1 + e1]
    for k, km, X in bins:
        if lo <= k <= hi:
            if mode:
                w = wbank[k] if k < HALF else 0
                G = []
                for j, (a, b) in enumerate(PAIRS):
                    gr, gi = _cross(X[a], X[b])
                    G.append((_rnd_sh(gr * w, sh[j]), _rnd_sh(gi * w, sh[j])))
            else:
                G = [phat(X[a], X[b], es[j], floor) for j, (a, b) in enumerate(PAIRS)]
        else:
            G = [(0, 0)] * 6
        for p in range(3):
            (gar, gai), (gbr, gbi) = G[2 * p], G[2 * p + 1]
            W[p][k] = (gar - gbi, gai + gbr)
            W[p][km] = (gar + gbi, gbr - gai)      # written last, like the RTL
    return W, sh


# ----------------------------------------------------------------------
# Peaks
# ----------------------------------------------------------------------
def lag_window(r, L, E=0):
    """Correlation samples for lags -(L+E)..L+E (what the HPS / Nios receives)."""
    return [r[(m + N) % N] for m in range(-L - E, L + E + 1)]


def peaks(r, L, E=0):
    """peak_search: first maximum over lags -L..L, its value, the largest |r| over
    -L..L more than 2 lags away (sidelobe), and the lag window -(L+E)..L+E."""
    lw = lag_window(r, L, E)
    v = lambda m: lw[m + L + E]                     # noqa: E731
    best = max(v(m) for m in range(-L, L + 1))
    lag = next(m for m in range(-L, L + 1) if v(m) == best)
    side = max([abs(v(m)) for m in range(-L, L + 1) if abs(m - lag) > 2] + [0])
    return lag, best, side, lw


def refine(win, L, E=0, up=16, taps=16):
    """Windowed-sinc refinement around the coarse peak, as the HPS / Nios does:
    peak searched over -L..L, interpolated on a 1/up grid within +/-1 sample using
    the window -(L+E)..L+E. Returns lag in samples (float)."""
    LE = L + E
    c = max(range(-L, L + 1), key=lambda m: win[m + LE])
    best_t, best_v = float(c), -1e300
    for i in range(-up, up + 1):
        t = c + i / up
        if abs(t) > L:
            continue
        v = 0.0
        for m in range(max(-LE, c - taps), min(LE, c + taps) + 1):
            d = t - m
            w = 0.5 * (1 + math.cos(math.pi * d / (taps + 1)))      # Hann
            s = 1.0 if d == 0 else math.sin(math.pi * d) / (math.pi * d)
            v += win[m + LE] * s * w
        if v > best_v:
            best_t, best_v = t, v
    return best_t


# ----------------------------------------------------------------------
# Whole engine
# ----------------------------------------------------------------------
def engine(win, L, mode=1, bank=0, tstep=0, lo=0, hi=HALF, floor=0, weights=None, E=16):
    x = loader(win, tstep)
    z0r, z0i, e0, err0 = fft2048(x[0], x[1])
    z1r, z1i, e1, err1 = fft2048(x[2], x[3])
    Z0 = list(zip(z0r, z0i))
    Z1 = list(zip(z1r, z1i))
    wb = (weights or load_weights())[bank] if mode else None
    W, sh = xspec(Z0, Z1, lo, hi, e0, e1, floor, mode, wb)
    R, er, err = [], [], err0 or err1
    for p in range(3):
        rr, ri, e, e_ = fft2048([w[0] for w in W[p]], [w[1] for w in W[p]], inverse=True)
        R.append((rr, ri))
        er.append(e)
        err = err or e_
    corr = []
    for p in range(3):
        corr += [R[p][0], R[p][1]]
    lag, pk, side, lw = [], [], [], []
    for j in range(6):
        a, b, c, d = peaks(corr[j], L, E)
        lag.append(a)
        pk.append(b)
        side.append(c)
        lw.append(d)
    return dict(lag=lag, pk=pk, side=side, lw=lw, exp_z=(e0, e1), exp_r=er, sh=sh,
                err=bool(err), x=x, W=W, R=R)


# ----------------------------------------------------------------------
# Float references (gs_det_tdoa.py)
# ----------------------------------------------------------------------
def bandpass(x, fs, band, order=4):
    from scipy.signal import butter, sosfiltfilt
    lo, hi = band
    hi = min(hi, 0.45 * fs)
    return sosfiltfilt(butter(order, [lo, hi], btype="band", fs=fs, output="sos"), x)


def xcorr_repo(x1, x2, fs, interp_factor=16, max_lag_s=0.001):
    """Verbatim algorithm of gs_det_tdoa.xcorr_tdoa (returns seconds)."""
    import numpy as np
    from scipy.signal import resample
    from scipy.signal.windows import tukey
    n = min(len(x1), len(x2))
    w = tukey(n, 0.2)
    a = resample((x1[:n] - np.mean(x1[:n])) * w, n * interp_factor)
    b = resample((x2[:n] - np.mean(x2[:n])) * w, n * interp_factor)
    nf = 1 << int(np.ceil(np.log2(2 * len(a))))
    cc = np.fft.irfft(np.fft.rfft(b, nf) * np.conj(np.fft.rfft(a, nf)), nf)
    m = int(round(max_lag_s * fs * interp_factor))
    cc = np.concatenate([cc[-m:], cc[:m + 1]])
    return float((int(np.argmax(cc)) - m) / (fs * interp_factor))


def gcc_phat_repo(x1, x2, fs, interp_factor=16, max_lag_s=0.001):
    """Verbatim algorithm of gs_det_tdoa.gcc_phat (returns seconds)."""
    import numpy as np
    n = len(x1)
    X1 = np.fft.rfft(x1, n=n)
    X2 = np.fft.rfft(x2, n=n)
    G = X2 * np.conj(X1)
    G /= (np.abs(G) + 1e-12)
    nf = n * interp_factor
    cc = np.fft.fftshift(np.fft.irfft(G, n=nf))
    lags = np.arange(-nf // 2, nf // 2) / (fs * interp_factor)
    mask = np.abs(lags) <= max_lag_s
    idx = np.argmax(cc[mask])
    return float(lags[mask][idx])


if __name__ == '__main__':
    print(__doc__)
