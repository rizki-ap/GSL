#!/usr/bin/env python3
"""
gen_corr_rom.py
ROMs for the cross-correlation (xcorr) mode of the correlation engine.

1. Band weights  xcw_<fs>.hex   4 banks x 1024 bins, u16
     The Python Stage 2 (gs_det_tdoa.xcorr_tdoa, det_config [tdoa] method = xcorr)
     band-passes each channel with a zero-phase 4th-order Butterworth
     (sosfiltfilt) before correlating. In the frequency domain that is the
     cross-spectrum times |H(f)|^2. Bank b, bin k (FFT size 2048):
         w[b][k] = round(65535 * |H_b(k * fs_b / 2048)|^2),   w[b][1024] = 0 (not stored)
     bank 0  SW band   xcorr_sw_band_hz        on the 100 kHz (fs) stream
     bank 1  MB band A xcorr_mb_band_hz[0]     on the 20 kHz (fs / 5) stream
     bank 2  MB band B xcorr_mb_band_hz[1]     on the 20 kHz stream
     bank 3  flat (65535): plain cross-correlation, no band-pass
   As in gs_det_tdoa.bandpass, the upper edge is limited to 0.45 fs_b.

2. Taper  taper256.hex   256 x u16
     Tukey(0.2) edge of the window (scipy.signal.windows.tukey):
         taper[i] = round(32768 * 0.5 * (1 - cos(pi * i / 256)))
     gcc_loader evaluates the taper at window position p (distance from
     the nearer window end) as  i = (p * tstep) >> 16,  w = taper[i]
     (i >= 256 -> 32768 = 1.0). tstep = round(2^24 / (0.1 * (len - 1))),
     see taper_step(). tstep = 0 switches the taper off.

Usage:  python3 gen_corr_rom.py [--fs 100000] [--sw 1000,8000]
                                [--mb "300,3000;150,1000"] [outdir]
"""
import argparse
import math
import os

N = 2048
HALF = N // 2
DEC = 5                      # mb_decim factor (20 kHz MB stream at fs = 100 kHz)
TAPER_ALPHA = 0.2


def band_weights(fs, band, dec=1):
    """|H|^2 of the zero-phase Butterworth band-pass on the stream with rate fs / dec."""
    import numpy as np
    from scipy.signal import butter, sosfreqz
    fsb = fs / dec
    lo, hi = band
    hi = min(hi, 0.45 * fsb)
    sos = butter(4, [lo, hi], btype="band", fs=fsb, output="sos")
    f = np.arange(HALF) * fsb / N
    _, h = sosfreqz(sos, worN=f, fs=fsb)
    return [int(math.floor(65535.0 * float(abs(v)) ** 2 + 0.5)) for v in h]


def weight_banks(fs=100000, sw=(1000.0, 8000.0), mb=((300.0, 3000.0), (150.0, 1000.0))):
    mb = list(mb) + [mb[-1]] * (2 - len(mb))
    return [band_weights(fs, sw, 1), band_weights(fs, mb[0], DEC),
            band_weights(fs, mb[1], DEC), [65535] * HALF]


def taper_rom():
    return [int(math.floor(32768.0 * 0.5 * (1.0 - math.cos(math.pi * i / 256.0)) + 0.5))
            for i in range(256)]


def taper_step(length, alpha=TAPER_ALPHA):
    """tstep for a window of 'length' samples (Tukey width alpha * (length - 1) / 2)."""
    if length < 3:
        return 0
    return int(round((1 << 24) / (alpha * (length - 1) / 2.0)))


def fs_tag(fs):
    return f"{fs // 1000}k" if fs % 1000 == 0 else f"{fs / 1000:g}k".replace(".", "k")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("outdir", nargs="?", default=".")
    ap.add_argument("--fs", type=int, default=100000)
    ap.add_argument("--sw", default="1000,8000")
    ap.add_argument("--mb", default="300,3000;150,1000")
    a = ap.parse_args()
    sw = tuple(float(v) for v in a.sw.split(","))
    mb = [tuple(float(v) for v in b.split(",")) for b in a.mb.split(";") if b.strip()]
    banks = weight_banks(a.fs, sw, mb)
    fn = os.path.join(a.outdir, f"xcw_{fs_tag(a.fs)}.hex")
    with open(fn, "w") as f:
        for b in banks:
            f.write("\n".join(f"{v:04X}" for v in b) + "\n")
    with open(os.path.join(a.outdir, "taper256.hex"), "w") as f:
        f.write("\n".join(f"{v:04X}" for v in taper_rom()) + "\n")
    print(f"{fn}: SW {sw} Hz at {a.fs} Hz, MB {mb} Hz at {a.fs // DEC} Hz; taper256.hex")


if __name__ == "__main__":
    main()
