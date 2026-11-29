#!/usr/bin/env python3
"""gen_s1fe.py -- constants, coefficient ROMs and the Verilog header of the Stage-1 feature
front end (verilog/detect), for one sample rate.

    python gen_s1fe.py                      # 50 kHz (gsl_core build), 100 kHz, 48 kHz, 51.2 kHz (Cipatat tests)
    python gen_s1fe.py --fs 48000

gsl_core runs s1fe at 50 kHz (100 kHz input through hb_dec2): s1fe_cfg.vh = s1fe_cfg_50k.vh.

Writes, per sample rate tag (50k, 100k, 48k, 51k2):
    s1fe_cfg_<tag>.vh   localparams (window lengths, alignment delays, tracker steps, thresholds)
    s1fe_bq_<tag>.hex   biquad coefficients, 4 bands x 4 sections x {g a1 a2}, Q3.29, 32 bit
                        (section: y = g*(x - x[n-2]) - a1*y[n-1] - a2*y[n-2])
and the fs-independent ROMs:
    s1fe_ap.hex         Hilbert phase-splitter coefficients (8 x Q3.29)
    s1fe_log.hex        log2(1 + m/1024) * 1024, 1024 x 10 bit
    s1fe_exp.hex        (2^(f/1024) - 1) * 1024,  1024 x 10 bit

Everything follows python/gs_det_events.py (Stage 1, method = classify) with the
det_config.ini defaults: SW band 1-4 kHz, one MB band 150-1000 Hz, broadband 20 Hz-15 kHz,
tail band 50 Hz-4 kHz, 4th-order Butterworth band-passes. The FPGA filters are causal; their
group delay (and the envelope moving-average centring of np.convolve(mode="same")) is removed by
writing every stream into its ring at an aligned address, so ring indices compare directly with
the sample indices of the Python code.
"""
import argparse
import math
import os
import numpy as np
from scipy.signal import butter, sosfreqz, group_delay, tf2sos

HERE = os.path.dirname(os.path.abspath(__file__))

# Stage-1 settings (det_config.ini [detection] defaults / gs_det_events.DEFAULT_PARAMS)
BANDS = [("bb", 20.0, 15000.0), ("hf", 1000.0, 4000.0), ("mb", 150.0, 1000.0), ("tail", 50.0, 4000.0)]
ENV_BANDS = ["hf", "mb", "tail"]                  # bands that get a Hilbert envelope
DB = dict(cand=10.0, sw_snr=25.0, sw_crest=14.0, mb_snr=11.0, mb_hfx=12.0, mb_prom=6.0, quiet=10.0)
SW_MAX_RISE_MS = 0.10
# Hilbert phase splitter (O. Niemitalo): two chains of 4 allpass sections in z^-2, chain A
# followed by one sample of delay; 90 +- 0.7 deg from 0.0005 fs to 0.49 fs.
AP_A = [0.6923878, 0.9360654322959, 0.9882295226860, 0.9987488452737]
AP_B = [0.4021921162426, 0.8561710882420, 0.9722909545651, 0.9952884791278]
Q29 = 1 << 29


def tag_of(fs):
    return {100000: "100k", 50000: "50k", 48000: "48k", 51200: "51k2"}.get(int(fs), f"{int(fs)}")


def band_sos(fs, lo, hi):
    """4th-order Butterworth band-pass (as gs_det_events.bandpass) as 4 resonator sections
    (zeros at z = +1 and -1, b = g*[1, 0, -1]), with L-infinity scaling:
    each section's numerator is scaled so the gain from the input to that section's output
    peaks at exactly 1. Every internal node then stays within the input range, and the overall
    response equals the original design (whose peak gain is 1)."""
    hi = min(hi, 0.45 * fs)
    z, p, k = butter(4, [lo, hi], btype="bandpass", fs=fs, output="zpk")
    pu = sorted([q for q in p if q.imag > 0], key=lambda q: abs(q))     # one pole of each pair
    sos = np.array([[1.0, 0.0, -1.0, 1.0, -2.0 * q.real, abs(q) ** 2] for q in pu])  # zeros at +1, -1
    sos[0, :3] *= k
    f = np.geomspace(max(1.0, lo / 20), 0.499 * fs, 20000)
    out = []
    cum = np.ones(len(f), complex)
    for s in sos:
        h = sosfreqz(s[None, :], worN=f, fs=fs)[1]
        g = np.max(np.abs(cum * h))
        b = s[:3] / g
        cum = cum * h / g
        out.append(np.concatenate([b, s[3:]]))
    out = np.array(out)
    peak = abs(sosfreqz(sos, worN=f, fs=fs)[1]).max()
    out[-1, :3] *= peak                  # overall gain as the original design
    return out


def quant(c):
    return int(round(c * Q29))


def gd_sos(sos_q, fs, f):
    """Group delay (samples) of the quantised cascade at f."""
    tot = 0.0
    for s in sos_q:
        b = np.array(s[:3], float) / Q29
        a = np.array([1.0, s[3] / Q29, s[4] / Q29])
        tot += group_delay((b, a), w=[f], fs=fs)[1][0]
    return tot


def gd_hilbert(fs, f):
    def chain_phase(cs, ff):
        w = 2 * np.pi * ff / fs
        z = np.exp(1j * w)
        h = 1.0
        for a in cs:
            c = quant(a * a) / Q29
            h = h * (c - z ** -2) / (1 - c * z ** -2)
        return np.angle(h)
    df = 1.0
    ga = -(chain_phase(AP_A, f + df) - chain_phase(AP_A, f - df)) / (2 * np.pi * 2 * df / fs) + 1.0
    gb = -(chain_phase(AP_B, f + df) - chain_phase(AP_B, f - df)) / (2 * np.pi * 2 * df / fs)
    return 0.5 * (ga + gb)


def make_cfg(fs):
    fs = float(fs)
    I = lambda s: int(s * fs)                          # the Python code's int(seconds * fs)
    c = dict(fs=int(fs), tag=tag_of(fs))
    # moving-average lengths (gs_det_events: envelope smoothing)
    c.update(W_HF=max(1, I(1e-4)), W5=I(5e-3), W1=max(1, I(1e-3)), W10=I(0.01))
    # window offsets used by EventFeatures.at / onset / onset_sustained / _rise_ms / tails
    for name, s in [("T1", 1e-3), ("T2", 2e-3), ("T3", 3e-3), ("T5", 5e-3), ("T8", 8e-3), ("T10", 1e-2),
                    ("T12", 12e-3), ("T15", 15e-3), ("T20", 2e-2), ("T30", 3e-2), ("T50", 5e-2),
                    ("T250", 0.25), ("TQ", 1.5e-4)]:
        c[name] = I(s)
    c["HOLD"] = max(1, I(5e-4))
    # decimated grid for candidate peaks and the prominence median (about 0.1 ms, power of 2)
    c["DEC"] = 1 << max(0, int(round(math.log2(1e-4 * fs))))   # power of 2: 8 @ 100 kHz, 4 @ 48 kHz
    c["DEC_SH"] = int(round(math.log2(c["DEC"])))
    c["E_HF"] = int(round(c["T5"] / c["DEC"]))         # peak_list exclusion 5 ms (SW band)
    c["E_LF"] = int(round(c["T10"] / c["DEC"]))        # 10 ms (MB band)
    c["B_CAND"] = 64                                   # greedy block (decimated points)
    # feature latency: a candidate is processed once all streams reach idx + L_F
    c["L_F"] = I(0.048)
    c["TAIL_MAX"] = I(2.0)
    c["C_START"] = I(0.05)                             # ignore candidates in the first 50 ms
    c["N_INIT"] = I(0.02)                              # noise trackers start at 20 ms
    c["N_FAST"] = I(0.25)                              # fast tracker slew until 250 ms
    c["STEP_FAST"] = int(round(50.0 * (1 << 20) / fs))  # 50 octaves/s (in 2^-20 octave)
    c["STEP_SLOW"] = max(1, int(round(1.0 * (1 << 20) / fs)))  # 1 octave/s (6 dB/s)
    # thresholds in log2 units of 2^-10 octave (dB / 20log10(2) * 1024)
    k = 1024.0 / (20.0 * math.log10(2.0))
    for name, v in DB.items():
        c["L_" + name.upper()] = int(round(v * k))
    c["RISE2_MAX"] = int(math.floor(2 * SW_MAX_RISE_MS * 1e-3 * fs + 1e-9))   # r1 + r2 <= this
    # ring depths (log2): aligned spans needed, see readme
    c["RB"] = int(math.ceil(math.log2(0.100 * fs)))    # hf, hf5, lf5, ec, BB rings (>= 100 ms)
    c["RB_EC"] = c["RB"]
    c["RB_D"] = 13                                     # decimated lf5 ring (>= 300 ms)
    c["RB_N"] = 10                                     # decimated candidate rings (>= B + 4 E_LF)
    c["RB_Q"] = c["RB"]                                # quiet-bit ring
    # coefficients
    sos = {}
    for name, lo, hi in BANDS:
        s = band_sos(fs, lo, hi)
        q = [[quant(v) for v in (r[0], r[4], r[5])] for r in s]       # {g, a1, a2}; b = g*[1, 0, -1]
        for r in q:
            assert abs(r[0]) <= 2 * Q29 and abs(r[1]) < 2 * Q29 and abs(r[2]) < Q29, (name, r)
        sos[name] = q
    c["sos"] = sos
    c["ap"] = [quant(a * a) for a in AP_A] + [quant(b * b) for b in AP_B]
    # alignment delays (samples): causal filter group delay at the band centre + Hilbert delay +
    # moving-average centring ((W-1)//2, as np.convolve mode="same")
    fcs = {n: math.sqrt(lo * min(hi, 0.45 * fs)) for n, lo, hi in BANDS}
    gdf = {n: gd_sos([[r[0], 0, -r[0], r[1], r[2]] for r in sos[n]], fs, fcs[n]) for n, _, _ in BANDS}
    gdh = {n: gd_hilbert(fs, fcs[n]) for n in ENV_BANDS}
    gd_bb = gd_sos([[r[0], 0, -r[0], r[1], r[2]] for r in sos["bb"]], fs, 3000.0)
    c["gd"] = dict(filt={n: round(v, 2) for n, v in gdf.items()}, hil={n: round(v, 2) for n, v in gdh.items()})
    c["D_HF"] = int(round(gdf["hf"] + gdh["hf"])) + (c["W_HF"] - 1) // 2
    c["D_HF5"] = c["D_HF"] + (c["W5"] - 1) // 2
    c["D_LF5"] = int(round(gdf["mb"] + gdh["mb"])) + (c["W5"] - 1) // 2
    c["D_EC"] = int(round(gdh["mb"]))
    c["D_BBQ"] = int(round(gdf["tail"] + gdh["tail"])) + (c["W10"] - 1) // 2
    c["D_BBR"] = int(round(gd_bb))
    c["D_MAX"] = max(c["D_HF"], c["D_HF5"], c["D_LF5"], c["D_EC"], c["D_BBQ"], c["D_BBR"])
    # time a candidate may wait for the feature engine before ring data it needs is overwritten.
    # A ring's newest index leads the common index by D_MAX - D; the engine reads back from idx by
    # HF 23 ms, HF5 18 ms, LF5 21 ms, EC 31 ms, BB 24 ms, LFD 271 ms, from idx + L_F on.
    need = [(1 << c["RB"], c["D_MAX"] - c["D_HF"], I(0.023)), (1 << c["RB"], c["D_MAX"] - c["D_HF5"], I(0.018)),
            (1 << c["RB"], c["D_MAX"] - c["D_LF5"], I(0.021)), (1 << c["RB_EC"], c["D_MAX"] - c["D_EC"], I(0.031)),
            (1 << c["RB"], c["D_MAX"] - c["D_BBR"], I(0.024)),
            ((1 << c["RB_D"]) * c["DEC"], c["D_MAX"] - c["D_LF5"] + c["DEC"], I(0.271) + 2 * c["DEC"])]
    c["SLACK"] = min(d - lead - c["L_F"] - back - 1 for d, lead, back in need)
    assert c["SLACK"] > 0, c["SLACK"]
    return c


VH_KEYS = ["W_HF", "W5", "W1", "W10", "T1", "T2", "T3", "T5", "T8", "T10", "T12", "T15", "T20", "T30",
           "T50", "T250", "TQ", "HOLD", "DEC", "DEC_SH", "E_HF", "E_LF", "B_CAND", "L_F", "TAIL_MAX", "C_START", "N_INIT",
           "N_FAST", "STEP_FAST", "STEP_SLOW", "L_CAND", "L_SW_SNR", "L_SW_CREST", "L_MB_SNR",
           "L_MB_HFX", "L_MB_PROM", "L_QUIET", "RISE2_MAX", "RB", "RB_EC", "RB_D", "RB_N", "RB_Q", "SLACK",
           "D_HF", "D_HF5", "D_LF5", "D_EC", "D_BBQ", "D_BBR", "D_MAX"]


def write_files(c, outdir=HERE):
    t = c["tag"]
    with open(os.path.join(outdir, f"s1fe_cfg_{t}.vh"), "w") as f:
        f.write(f"// Generated by gen_s1fe.py for fs = {c['fs']} Hz -- do not edit\n")
        f.write(f"// filter group delay at band centre (samples): {c['gd']['filt']}\n")
        f.write(f"// Hilbert envelope delay (samples): {c['gd']['hil']}\n")
        f.write(f"localparam integer FS = {c['fs']};\n")
        for k in VH_KEYS:
            f.write(f"localparam integer {k} = {c[k]};\n")
        f.write(f'localparam BQ_HEX = "s1fe_bq_{t}.hex";\n')
    with open(os.path.join(outdir, f"s1fe_bq_{t}.hex"), "w") as f:
        for name, _, _ in BANDS:
            for r in c["sos"][name]:
                for v in r:
                    f.write(f"{v & 0xFFFFFFFF:08x}\n")
    with open(os.path.join(outdir, "s1fe_ap.hex"), "w") as f:
        for v in c["ap"]:
            f.write(f"{v & 0xFFFFFFFF:08x}\n")
    with open(os.path.join(outdir, "s1fe_log.hex"), "w") as f:
        for v in LOG_LUT:
            f.write(f"{v:03x}\n")
    with open(os.path.join(outdir, "s1fe_exp.hex"), "w") as f:
        for v in EXP_LUT:
            f.write(f"{v:03x}\n")


LOG_LUT = [min(1023, int(round(math.log2(1 + m / 1024.0) * 1024))) for m in range(1024)]
EXP_LUT = [min(1023, int(round((2 ** (f / 1024.0) - 1) * 1024))) for f in range(1024)]


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--fs", type=int, nargs="*", default=[50000, 100000, 48000, 51200])
    a = ap.parse_args()
    for fs in a.fs:
        c = make_cfg(fs)
        write_files(c)
        print(f"fs {fs}: DEC {c['DEC']}  D_MAX {c['D_MAX']}  ring 2^{c['RB']}  gd {c['gd']}")
