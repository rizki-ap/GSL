#!/usr/bin/env python3
"""
util_gen_cipatat_synth.py
=========================
New recordings made from ONE Cipatat development shot, moved to a different shooter
distance D and miss distance b, with background noise taken from the same recording.

Two ways of making the events (--methods, default both):

  real   The recording's own shockwave (SW) and muzzle blast (MB) are cut out per channel and
         cleaned of the recording's noise (40 Hz high-pass + spectral subtraction, 20 ms
         frames: residual noise 8-28 dB below the bed):
           SW track  from the SW to the end of the shot's echo coda (found from the band
                     levels; 0.5 s for rec-m16, 1.5 s for rec-ak47, beyond the file end for
                     rec-steyr), with its ground reflection; the MB core is removed and the coda
                     around it crossfaded in. The N-wave and the first 10 ms scale with the SW;
                     the later coda (terrain echoes of the shock along the whole trajectory)
                     keeps its recorded level (--coda-scaling sw: scales with the SW too)
           MB track  the MB core, 10 ms before to 200 ms after its onset (with its first echoes), with the coda
                     under it removed by a second spectral subtraction and then moved to the new scene:
           SW  amplitude x (model peak, new scene / original scene), per channel
               N-wave (first T_N + 0.2 ms) stretched by the model's T_N ratio; the
               reflection and the coda are not stretched
           MB  x D_orig / D_new and the ISO 9613-1 air-absorption difference over
               D_new - D_orig (a boost is capped at +6 dB)
           timing  every event moved by the change of the model arrival time on each
               channel, so the recording's own inter-channel deviations are kept
  model  The generator's Stage 1 (gs_gen_clean_signal.py: Whitham N-wave with exponential
         drag, Friedlander blast, ISO 9613-1 absorption, flat-ground SW and MB reflections; the
         MB scale is divided by the reflection's peak gain at the source geometry) at the new
         scene, with the amplitude and duration scales fitted to the source shot by
         util_gen_cipatat_clean.py. Pure model TDOAs.

Noise (both methods): a 4-channel bed spliced from the noise-only parts of the source
recording (events, echoes and reverberation excluded), random pieces of 0.4-1.2 s joined
with 50 ms equal-power crossfades. All four channels are cut at the same times, so the
spectrum, the level, the inter-channel coherence and the wind gusts are those of the
recording. The same bed (same seed) is used for both methods of a scene.

The scene keeps everything else of the source shot: calibre, azimuth, elevation, air
temperature, bullet side and the PILAR-V geometry. The SW is placed at the source's SW time
(1.70 s for rec-m16); the file is as long as the source cut (or longer if the MB needs it).

Output (in --out):
  <name>_<method>.wav   4 ch, 51 200 Hz, PCM_24, Cipatat full-scale units (1 FS = 1520 Pa)
  <name>_<method>.json  scene and ground truth (arrival times per channel, TDOAs, SW peak,
                        T_N, MB peak, scaling used, noise source)
  synth_summary.csv (all source shots in the folder), synth_overview_rec-<weapon>.png

Usage
  python util_gen_cipatat_synth.py                                  # rec-m16, default scenes
  python util_gen_cipatat_synth.py --shot 02 --scenes 306:20 100:5 300:10 300:40 440:20 60:10
                                                                    # D:b pairs in metres
  python util_gen_cipatat_synth.py --methods real --seed 7

Needs util_gen_cipatat_clean.py (and what it needs) in this folder.
"""
import argparse
import csv
import json
import os
import sys
import tempfile
import warnings
from datetime import datetime, timezone

import numpy as np
import soundfile as sf
from scipy.signal import butter, resample_poly, sosfiltfilt, stft, istft

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import gs_gen_physic as gp                      # noqa: E402
import util_gen_cipatat_clean as C              # noqa: E402
from util_cipatat_names import rec_name, shot_id  # noqa: E402

FS = C.FS
DEFAULT_SCENES = [("ctrl", 306, 20), ("near", 100, 5), ("mid", 300, 10), ("mid", 300, 40),
                  ("far", 600, 20), ("close", 60, 10)]
SW_PRE = 0.001                          # SW track starts this long before the SW onset (s)
MB_PRE, MB_POST = 0.010, 0.200          # MB track: blast + its own early echoes (rec-steyr: +140 ms) (s)
CODA_MIN_S = 0.15                       # SW echo coda length after the SW, at least (s)
CODA_SPLIT_S = (0.010, 0.020)           # SW track: scaled like the SW before, like the coda after (s)
CODA_TOL_DB = 2.0                       # coda ends when both bands stay within this of the floor
CIPATAT_ARRAY_HEIGHT_M = 1.25           # sound/Cipatat_ori/metadata.md: 1.2-1.3 m
MAX_ABS_BOOST_DB = 6.0
NPER = 1024     # spectral subtraction: 20 ms frames (50 Hz bins), so that the strong wind below
                # 150 Hz does not leak into the 150-1000 Hz bins of the muzzle blast


# ---------------------------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------------------------
def hp(x, fc=40.0):
    return sosfiltfilt(butter(4, fc, btype="high", fs=FS, output="sos"), x, axis=0)


def taper(n_in, n_out, n):
    w = np.ones(n)
    if n_in:
        w[:n_in] = 0.5 - 0.5 * np.cos(np.pi * np.arange(n_in) / n_in)
    if n_out:
        w[n - n_out:] = 0.5 + 0.5 * np.cos(np.pi * np.arange(n_out) / n_out)
    return w


def place_frac(buf, seg, t_start):
    """Add seg (at FS) to buf so that seg[0] lands at file time t_start (fractional delay)."""
    pad = 64
    s = np.concatenate([np.zeros(pad), seg, np.zeros(pad)])
    pos = t_start * FS - pad
    i = int(np.floor(pos))
    frac = pos - i
    S = np.fft.rfft(s)
    f = np.fft.rfftfreq(len(s))
    s = np.fft.irfft(S * np.exp(-2j * np.pi * f * frac), len(s))
    a, b = max(0, i), min(len(buf), i + len(s))
    if b > a:
        buf[a:b] += s[a - i:b - i]


def stretch(seg, r, up=16):
    """Time-stretch seg by factor r (r > 1: longer)."""
    u = resample_poly(seg, up, 1)
    m = int(round(len(u) * r))
    v = np.interp(np.arange(m) / r, np.arange(len(u)), u)
    return resample_poly(v, 1, up)


def coda_end(x, t_sw, t_mb, blk_s=0.05, hold_s=0.3):
    """End (s) of the shot's echo coda: the first time after the MB from which the 150-1000 Hz
    and 1-4 kHz levels (50 ms blocks, channel mean) stay, averaged over hold_s, within
    CODA_TOL_DB of their pre-shot median. Some recordings ring for over a second (rec-ak47:
    SW echoes from the terrain for ~1.5 s; rec-steyr: longer than the file), others are quiet
    after ~0.5 s. If the coda does not end inside the file, the end of the file is returned."""
    blk, nh = int(blk_s * FS), int(round(hold_s / blk_s))
    exc = []
    for lo, hi in ((150.0, 1000.0), (1000.0, 4000.0)):
        h = sosfiltfilt(butter(4, [lo, hi], btype="band", fs=FS, output="sos"), x, axis=0)
        L = np.array([10 * np.log10((h[i:i + blk] ** 2).mean() + 1e-30) for i in range(0, len(h) - blk, blk)])
        t = np.arange(len(L)) * blk_s
        exc.append(L - np.median(L[(t > 0.05) & (t < t_sw - 0.05)]))
    e = np.maximum(*exc)
    t = np.arange(len(e)) * blk_s
    k0 = int(np.ceil((max(t_mb + 0.05, t_sw + CODA_MIN_S)) / blk_s))
    for k in range(k0, len(e) - nh):
        if e[k:k + nh].mean() <= CODA_TOL_DB:
            return float(t[k])
    # the coda outlasts the file (rec-steyr: still +11 dB at 3 s after the SW): the whole rest of
    # the file is shot, and only the part before the SW is noise
    return float(len(x) / FS - 0.05)


def noise_intervals(n, t_sw, t_end):
    """Noise-only parts of the source file: before the SW and after the coda, [(start, end)] in s."""
    good = [(0.05, t_sw - 0.03), (t_end, n / FS - 0.05)]
    return [(a, b) for a, b in good if b - a > 0.3]


def noise_bed(x, intervals, n_out, rng, xfade=0.05, lmin=0.4, lmax=1.2):
    """4-channel noise bed of n_out samples spliced from x[intervals] (equal-power crossfades)."""
    k = int(xfade * FS)
    w_in = np.sin(0.5 * np.pi * np.arange(k) / k)[:, None]
    w_out = np.cos(0.5 * np.pi * np.arange(k) / k)[:, None]
    out = np.zeros((0, x.shape[1]))
    pieces = []
    lens = np.array([b - a for a, b in intervals])
    while len(out) < n_out:
        j = rng.choice(len(intervals), p=lens / lens.sum())
        a, b = intervals[j]
        L = min(rng.uniform(lmin, lmax), b - a)
        t0 = rng.uniform(a, b - L)
        seg = x[int(t0 * FS):int(t0 * FS) + int(L * FS)].copy()
        pieces.append((round(t0, 3), round(L, 3)))
        if len(out) == 0:
            out = seg
        else:
            ov = out[-k:] * w_out + seg[:k] * w_in
            out = np.vstack([out[:-k], ov, seg[k:]])
    return out[:n_out], pieces


def spectral_subtract(seg, noise_psd, beta=3.0, floor=0.02, nper=NPER):
    """Remove stationary noise from a 1-ch segment. noise_psd: mean |STFT|^2 per bin."""
    f, t, Z = stft(seg, FS, nperseg=nper, noverlap=nper * 3 // 4, boundary="even")
    P = np.abs(Z) ** 2
    g = np.sqrt(np.maximum(1.0 - beta * noise_psd[:, None] / (P + 1e-30), floor ** 2))
    _, y = istft(Z * g, FS, nperseg=nper, noverlap=nper * 3 // 4)
    return y[:len(seg)]


def noise_psd_per_channel(xh, intervals, nper=NPER):
    out = []
    for c in range(xh.shape[1]):
        acc, cnt = 0.0, 0
        for a, b in intervals:
            _, _, Z = stft(xh[int(a * FS):int(b * FS), c], FS, nperseg=nper, noverlap=nper * 3 // 4)
            acc = acc + (np.abs(Z) ** 2).sum(axis=1)
            cnt += Z.shape[1]
        out.append(acc / cnt)
    return out


def model_event(base, sc, side, comp, amp, dur, ground):
    cfg = C.make_cfg(base, sc, side, comp, amp, dur)
    if "ground" in cfg:
        cfg["ground"]["enabled"] = bool(ground)
        cfg["ground"]["array_height_m"] = CIPATAT_ARRAY_HEIGHT_M
    y, t0, gt = C.synth(cfg)
    key = comp
    pm = gt["per_mic"]
    info = dict(t=[p[key]["t_arrive_s"] for p in pm], peak=[p[key]["peak_dP_pa"] for p in pm])
    if comp == "shockwave":
        info.update(T_N=[p[key]["duration_T_N_s"] for p in pm], b=[p[key]["perp_dist_b_m"] for p in pm],
                    mach=[p[key].get("mach_emit") for p in pm])
    else:
        info.update(t_pos=[p[key]["positive_phase_t_pos_s"] for p in pm], range_m=[p[key]["range_m"] for p in pm])
    return y / C.FS_PA, t0, gt, info


def jd(o):
    return C._jd(o)


# ---------------------------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser(description="Cipatat shot moved to a new D / b, with the recording's noise.")
    ap.add_argument("--shot", default="01", help="shot number or rec- name, e.g. 02 or rec-ak47")
    ap.add_argument("--scenes", nargs="*", default=None, help="D:b pairs in metres (default: a small set)")
    ap.add_argument("--methods", nargs="*", default=["real", "model"], choices=["real", "model"])
    ap.add_argument("--in", dest="in_dir", default=os.path.join(HERE, "..", "sound", "Cipatat_ori"))
    ap.add_argument("--out", dest="out_dir", default=os.path.join(HERE, "..", "sound", "Cipatat_synth"))
    ap.add_argument("--config", default=os.path.join(HERE, "gen_config.ini"))
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--coda-scaling", choices=["none", "sw"], default="none",
                    help="real method: the SW echo coda after 10-20 ms keeps its recorded level (none, "
                         "default) or scales with the SW at the array (sw)")
    ap.add_argument("--no-plot", action="store_true")
    a = ap.parse_args()
    a.shot = shot_id(a.shot)
    rec = rec_name(a.shot)

    sc0 = C.SCENES[a.shot]
    if len(sc0["ev"]) != 1 or sc0["ev"][0][1] is None:
        sys.exit(f"{rec}: needs a single shot with a muzzle blast in the file")
    if a.scenes:
        scenes = []
        for s in a.scenes:
            D, b = (float(v) for v in s.split(":"))
            scenes.append(("user", D, b))
    else:
        scenes = DEFAULT_SCENES
    os.makedirs(a.out_dir, exist_ok=True)
    base = gp.load_config(a.config, "PILAR-V", "both")

    # ---- 1. fit the source shot (side, amplitude/duration scales, measured onsets)
    with tempfile.TemporaryDirectory() as tmp, warnings.catch_warnings():
        warnings.simplefilter("ignore")
        meta0, x, _ = C.process(a.shot, base, a.in_dir, tmp)
    side = 1 if meta0["scene"]["bullet_side"] == "+" else -1
    ev0 = meta0["events"][0]
    sw0, mb0 = ev0["shockwave"], ev0["muzzle_blast"]
    on_sw = np.array(sw0["measured"]["onset_s"])
    on_mb = np.array(mb0["measured"]["onset_s"])
    T_N0 = np.array(sw0["measured"]["T_N_s"])
    amp_sw, dur_sw, amp_mb, dur_mb = sw0["amp_scale"], sw0["dur_scale"], mb0["amp_scale"], mb0["dur_scale"]
    n0, nch = x.shape
    c0 = gp.speed_of_sound(sc0["T"])

    # original scene, model (same estimator path as the new scenes)
    _, _, _, m_sw0 = model_event(base, sc0, side, "shockwave", amp_sw, dur_sw, False)
    _, _, _, m_mb0 = model_event(base, sc0, side, "muzzle_blast", amp_mb, dur_mb, False)
    # model method: the MB gets its ground reflection too. The fitted MB scale belongs to the
    # recorded, merged blast (direct + reflection, ~0.04 ms apart at the source range), so it is
    # divided by the peak gain of the reflection at the source geometry. At short range the two
    # separate (0.18 ms at 60 m) and the blast front gets the double step real blasts have.
    r_mb = base["ground"]["reflection_coeff_mb"]
    h_sh = base["trajectory"].get("shooter_height_m", 1.5)
    y_off = model_event(base, sc0, side, "muzzle_blast", amp_mb, dur_mb, False)[0]
    y_on = model_event(base, sc0, side, "muzzle_blast", amp_mb, dur_mb, True)[0]
    mb_ground_gain = float(np.mean(np.abs(y_on).max(axis=0)) / np.mean(np.abs(y_off).max(axis=0)))
    amp_mb_model = amp_mb / mb_ground_gain
    dev_sw = (on_sw - on_sw.mean()) - (np.array(m_sw0["t"]) - np.mean(m_sw0["t"]))
    dev_mb = (on_mb - on_mb.mean()) - (np.array(m_mb0["t"]) - np.mean(m_mb0["t"]))

    # ---- 2. noise: intervals (before the SW, after the echo coda), PSD for the subtraction
    t_sw_file, t_mb_file = float(on_sw.mean()), float(on_mb.mean())
    t_coda = coda_end(x, t_sw_file, t_mb_file)
    ivs = noise_intervals(n0, t_sw_file, t_coda)
    if not ivs:
        sys.exit(f"{rec}: no noise-only part longer than 0.3 s in the file")
    xh = hp(x)
    npsd = noise_psd_per_channel(xh, ivs)

    # ---- 3. real events, cut and cleaned per channel
    # SW track: from the SW to the end of the echo coda, with the MB core removed (the coda
    # just before and after it crossfaded in). MB track: the MB core (MB_PRE before to MB_POST
    # after the onset) with the coda under it removed by a second spectral subtraction (coda
    # PSD from the 80 ms on either side). Both are first cleaned of the background noise.
    real_sw, real_mb = [], []
    L_core = int(round((MB_PRE + MB_POST) * FS))
    k3 = int(0.003 * FS)
    for c in range(nch):
        i0 = int(round((on_sw[c] - SW_PRE) * FS))
        i1 = min(len(xh), int(round((max(t_coda, on_mb[c] + MB_POST + 0.09) + 0.05) * FS)))
        reg = spectral_subtract(xh[i0:i1, c], npsd[c])
        j0 = int(round((on_mb[c] - MB_PRE) * FS)) - i0          # MB core in the region
        j1 = j0 + L_core
        before = reg[max(0, j0 - L_core):j0]
        after = reg[j1:j1 + L_core]
        side_ = [w for w in (reg[max(0, j0 - int(0.08 * FS)):j0], reg[j1:j1 + int(0.08 * FS)]) if len(w) >= NPER]
        cpsd = np.mean([np.abs(stft(w, FS, nperseg=NPER, noverlap=NPER * 3 // 4)[2]) ** 2
                        for w in side_], axis=0).mean(axis=1) if side_ else np.zeros(NPER // 2 + 1)
        core = spectral_subtract(reg[j0:j1], cpsd) if side_ else reg[j0:j1].copy()
        real_mb.append(core * taper(k3, int(0.02 * FS), len(core)))
        # inpaint the core window of the SW track with the neighbouring coda texture
        if len(before) == L_core and len(after) == L_core:
            u = np.linspace(0.0, 1.0, L_core)
            fill = np.cos(0.5 * np.pi * u) * before + np.sin(0.5 * np.pi * u) * after
        else:
            fill = np.zeros(L_core)
        sw = reg.copy()
        w = taper(k3, k3, L_core)
        sw[j0:j1] = sw[j0:j1] * (1 - w) + fill * w
        real_sw.append(sw * taper(int(0.0005 * FS), int(0.03 * FS), len(sw)))
    hum = base["atmosphere"]["humidity_pct"]
    pres = base["atmosphere"]["pressure_kpa"]

    rows, overview = [], []
    for k, (tag, D, b) in enumerate(scenes):
        name = f"{rec}_D{int(round(D)):03d}_b{int(round(b)):02d}"
        sc = dict(sc0, D=D, b=b)
        try:
            y_sw, t0_sw, gt_sw, m_sw = model_event(base, sc, side, "shockwave", amp_sw, dur_sw, True)
            y_mb, t0_mb, gt_mb, m_mb = model_event(base, sc, side, "muzzle_blast", amp_mb, dur_mb, False)
            y_mbg, t0_mbg, gt_mbg = model_event(base, sc, side, "muzzle_blast", amp_mb_model, dur_mb, True)[:3]
            mb_refl_delay = [p["muzzle_blast_reflected"].get("delay_after_direct_s") for p in gt_mbg["per_mic"]]
        except Exception as e:                       # e.g. no shockwave at this geometry
            print(f"{name}: skipped ({e})")
            continue
        if not all(np.isfinite(m_sw["t"])):
            print(f"{name}: skipped (no shockwave reaches the array)")
            continue
        off = t_sw_file - float(np.mean(m_sw["t"]))          # file time of the shot
        t_mb_new = off + float(np.mean(m_mb["t"]))
        coda_open = t_coda >= n0 / FS - 0.06          # the coda runs to the end of the source file
        n = max(n0, int((t_mb_new + 0.8) * FS),
                0 if coda_open else int((t_sw_file + len(real_sw[0]) / FS + 0.3) * FS))
        rng = np.random.default_rng(a.seed + 1000 * k)
        bed, pieces = noise_bed(x, ivs, n, rng)

        g_sw = np.array(m_sw["peak"]) / np.array(m_sw0["peak"])
        r_T = np.array(m_sw["T_N"]) / np.array(m_sw0["T_N"])
        g_mb_r = D / sc0["D"]
        for method in a.methods:
            ev = np.zeros((n, nch))
            if method == "real":
                f = np.fft.rfftfreq(4 * len(real_mb[0]), 1 / FS)
                alpha = gp.atmospheric_absorption_coefficient(np.maximum(f, 1.0), sc0["T"], hum, pres)
                H = (sc0["D"] / D) * 10 ** (np.minimum(-alpha * (D - sc0["D"]), MAX_ABS_BOOST_DB) / 20)
                t_sw_c = [off + m_sw["t"][c] + dev_sw[c] for c in range(nch)]
                t_mb_c = [off + m_mb["t"][c] + dev_mb[c] for c in range(nch)]
                for c in range(nch):
                    seg = real_sw[c]
                    ih = int(round((SW_PRE + T_N0[c] + 0.0002) * FS))
                    kx = int(0.0001 * FS) + 2
                    head = stretch(seg[:ih + kx], r_T[c])
                    head[-kx:] *= np.linspace(1, 0, kx)
                    tail = seg[ih:].copy()
                    tail[:kx] *= np.linspace(0, 1, kx)
                    t_head = t_sw_c[c] - SW_PRE * r_T[c]
                    place_frac(ev[:, c], g_sw[c] * head, t_head)
                    # the direct N-wave, its ground reflection and the first ~10 ms scale with the SW
                    # at the array; the later coda (terrain echoes of the shock along the whole
                    # trajectory) does not depend on the array's miss distance: --coda-scaling none
                    tt = (ih + np.arange(len(tail))) / FS - SW_PRE
                    g_c = g_sw[c] if a.coda_scaling == "sw" else 1.0
                    w = np.clip((tt - CODA_SPLIT_S[0]) / (CODA_SPLIT_S[1] - CODA_SPLIT_S[0]), 0.0, 1.0)
                    gain = g_sw[c] * (1 - w) + g_c * w
                    place_frac(ev[:, c], gain * tail, t_head + (len(head) - kx) / FS)
                    s = real_mb[c]
                    S = np.fft.rfft(s, 4 * len(s))
                    mb = np.fft.irfft(S * H, 4 * len(s))[:len(s)]
                    place_frac(ev[:, c], mb, t_mb_c[c] - MB_PRE)
                truth_t_sw = [off + t for t in m_sw["t"]]      # geometric truth (model arrival)
                truth_t_mb = [off + t for t in m_mb["t"]]
                placed = dict(sw_onset_s=t_sw_c, mb_onset_s=t_mb_c,
                              note="each cut segment is placed so that its measured onset lands here; the "
                                   "segment keeps the recorded inter-channel timing, plus the model's TDOA change")
                scaling = dict(sw_amplitude=g_sw, sw_T_N_stretch=r_T,
                               coda_scaling=(f"SW track after {1e3 * CODA_SPLIT_S[1]:.0f} ms: "
                                             + ("recorded level" if a.coda_scaling == "none" else "x SW amplitude")),
                               mb_amplitude_spreading=sc0["D"] / D,
                               mb_absorption=f"ISO 9613-1 over {D - sc0['D']:+.0f} m, boost capped at +{MAX_ABS_BOOST_DB:g} dB",
                               channel_deviation_sw_us=1e6 * dev_sw, channel_deviation_mb_us=1e6 * dev_mb)
            else:
                C.place(ev, y_sw, t0_sw, [off] * nch)
                C.place(ev, y_mbg, t0_mbg, [off] * nch)
                truth_t_sw = [off + t for t in m_sw["t"]]
                truth_t_mb = [off + t for t in m_mb["t"]]
                placed = None
                scaling = dict(sw_amp_scale=amp_sw, sw_dur_scale=dur_sw, mb_amp_scale=amp_mb, mb_dur_scale=dur_mb,
                               mb_amp_scale_with_ground=amp_mb_model, mb_ground_peak_gain_at_source=mb_ground_gain,
                               mb_reflection_delay_s=mb_refl_delay, mb_reflection_coeff=r_mb,
                               ground_reflection=(f"SW and MB: flat ground, array {CIPATAT_ARRAY_HEIGHT_M} m above it, "
                                                  f"shooter {h_sh} m above its own ground, coefficients from "
                                                  "gen_config.ini; the MB scale is divided by the reflection's peak "
                                                  "gain at the source geometry"))
            out = bed + ev
            peak = float(np.abs(out).max())
            if peak >= 1.0:
                raise ValueError(f"{name}_{method}: clips ({peak:.3f} FS)")
            fn = f"{name}_{method}"
            sf.write(os.path.join(a.out_dir, fn + ".wav"), out.astype(np.float32), FS, subtype="PCM_24")
            shooter, v = C.scene_vectors(sc, side)
            meta = dict(
                generated_at_utc=datetime.now(timezone.utc).isoformat(timespec="seconds"),
                generator="util_gen_cipatat_synth.py", method=method,
                source_recording=f"{rec}_audio_4ch_cut.wav", wav_file=fn + ".wav",
                format=dict(channels=nch, sample_rate_hz=FS, subtype="PCM_24", samples=n,
                            value_scale=f"full scale = {C.FS_PA:g} Pa (estimate)"),
                scene=dict(weapon=sc0["weapon"], calibre=sc0["cal"], azimuth_deg=sc0["az"], elevation_deg=sc0["el"],
                           distance_m=D, miss_distance_m=b, air_temp_c=sc0["T"], speed_of_sound_mps=c0,
                           bullet_side=meta0["scene"]["bullet_side"], shooter_pos_m=shooter, trajectory_direction=v,
                           source_scene=dict(distance_m=sc0["D"], miss_distance_m=sc0["b"]),
                           frame="x = north, y = west, z = up; azimuth clockwise from north"),
                truth=dict(t_shot_s=off,
                           t_sw_s=truth_t_sw, t_mb_s=truth_t_mb,
                           sw_to_mb_delay_s=float(np.mean(truth_t_mb) - np.mean(truth_t_sw)),
                           tdoa_sw_us=C.tdoa_us(truth_t_sw), tdoa_mb_us=C.tdoa_us(truth_t_mb),
                           sw_peak_pa_model=m_sw["peak"], sw_T_N_s_model=m_sw["T_N"], sw_mach_emit=m_sw["mach"],
                           mb_peak_pa_model=m_mb["peak"],
                           placement=placed,
                           note=("real: SW peak = recorded peak x model ratio; t_sw/t_mb and TDOAs are the scene's "
                                 "model values; the events also carry the recording's own small per-channel deviations "
                                 "(see placement and scaling)" if method == "real" else "model values, pure model TDOAs")),
                source_measured=dict(sw_peak_pa=sw0["measured"]["peak_pa"], sw_T_N_s=sw0["measured"]["T_N_s"],
                                     mb_peak_pa=mb0["measured"]["peak_pa"]),
                scaling=scaling,
                noise=dict(source=f"{rec}_audio_4ch_cut.wav, noise-only parts (before the SW and after "
                                  "the shot's echo coda)", coda_end_s=t_coda, coda_runs_to_file_end=bool(t_coda >= n0 / FS - 0.06),
                           intervals_s=ivs, pieces_start_len_s=pieces, crossfade_s=0.05, seed=a.seed + 1000 * k),
                peak_fs=peak)
            with open(os.path.join(a.out_dir, fn + ".json"), "w", encoding="utf-8") as fh:
                json.dump(meta, fh, indent=2, default=jd)
            rows.append(dict(file=fn + ".wav", method=method, D_m=int(D) if float(D).is_integer() else D,
                             b_m=int(b) if float(b).is_integer() else b,
                             t_sw_s=round(float(np.mean(truth_t_sw)), 4), t_mb_s=round(float(np.mean(truth_t_mb)), 4),
                             delay_ms=round(1e3 * (np.mean(truth_t_mb) - np.mean(truth_t_sw)), 1),
                             sw_peak_pa=round(float(np.mean(g_sw * np.array(sw0["measured"]["peak_pa"])) if method == "real"
                                                    else np.mean(m_sw["peak"])), 1),
                             T_N_us=round(1e6 * float(np.mean(r_T * T_N0) if method == "real" else np.mean(m_sw["T_N"]))),
                             mach_emit=round(float(np.mean(m_sw["mach"])), 2),
                             peak_fs=round(peak, 3)))
            overview.append((fn, out, ev, np.mean(truth_t_sw), np.mean(truth_t_mb)))
            print(f"{fn}: SW {np.mean(truth_t_sw):.4f} s, MB {np.mean(truth_t_mb):.4f} s, peak {peak:.3f} FS")

    # one summary for the whole folder: rows of other source shots are kept, this shot's are replaced
    path = os.path.join(a.out_dir, "synth_summary.csv")
    old = []
    if os.path.exists(path):
        with open(path, newline="") as fh:
            old = [r for r in csv.DictReader(fh) if not r["file"].startswith(f"{rec}_")]
    with open(path, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(sorted(old + rows, key=lambda r: r["file"]))
    if not a.no_plot:
        plot_overview(x, t_sw_file, t_mb_file, overview,
                      os.path.join(a.out_dir, f"synth_overview_{rec}.png"), a.shot)


def plot_overview(x, t_sw, t_mb, items, path, shot):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    rows = [(f"{rec_name(shot)} (recording)", x, t_sw, t_mb)] + [(fn, out, ts, tm) for fn, out, _, ts, tm in items]
    fig, ax = plt.subplots(len(rows), 3, figsize=(14, 1.6 * len(rows)), squeeze=False,
                           gridspec_kw=dict(width_ratios=[3, 1.2, 1.6]))
    for r, (lab, y, ts, tm) in enumerate(rows):
        t = np.arange(len(y)) / FS
        ax[r, 0].plot(t, y[:, 0] * C.FS_PA, lw=0.4, color="k")
        ax[r, 0].set_ylabel(lab.replace("rec-", "").replace("_", "\n", 1), fontsize=7)
        yh = hp(y, 100.0)
        i0, i1 = int((ts - 0.0005) * FS), int((ts + 0.004) * FS)
        ax[r, 1].plot((np.arange(i0, i1) / FS - ts) * 1e3, yh[i0:i1, 0] * C.FS_PA, color="C0", lw=0.9)
        yh = hp(y, 50.0)
        i0, i1 = int((tm - 0.01) * FS), int((tm + 0.06) * FS)
        ax[r, 2].plot((np.arange(i0, i1) / FS - tm) * 1e3, yh[i0:i1, 0] * C.FS_PA, color="C3", lw=0.7)
        for c in range(3):
            ax[r, c].tick_params(labelsize=6)
    ax[0, 0].set_title("channel 1, whole file (Pa)", fontsize=8)
    ax[0, 1].set_title("shockwave, ms from onset (HP 100 Hz)", fontsize=8)
    ax[0, 2].set_title("muzzle blast, ms from onset (HP 50 Hz)", fontsize=8)
    fig.tight_layout()
    fig.savefig(path, dpi=100)
    plt.close(fig)


if __name__ == "__main__":
    main()
