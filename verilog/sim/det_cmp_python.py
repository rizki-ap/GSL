#!/usr/bin/env python3
"""det_cmp_python.py -- compare the bit-true FPGA model (det_model.py) with the Python Stage 1
(python/gs_det_events.py) on recordings: events and classes, features, SW / MB onsets.

    python det_cmp_python.py ../../sound/Cipatat_ori/rec-m16_audio_4ch_cut.wav ...
"""
import argparse
import math
import os
import sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, '..', 'model'))     # bit-true models, ROM generators
for p in (os.path.join(HERE, "..", "..", "python"), "/home/claude/rules/GSL/python"):
    if os.path.isdir(p):
        sys.path.insert(0, os.path.abspath(p))
        break
import gs_det_events as E  # noqa: E402
import det_model as M     # noqa: E402

K = 20 * math.log10(2) / 1024
CLS = {0: "-", 1: "SW", 2: "MB?"}


def load_cfg():
    import gs_det_signal_prepare as P
    ini = os.path.join(os.path.dirname(E.__file__), "det_config.ini")
    cfg = P.load_det_config(ini, mic_config="PILAR-V")
    det = cfg["detection"]
    keys = list(E.DEFAULT_PARAMS) + list(E.SHOT_DEFAULTS)
    params = {k: det[k] for k in keys if k in det}
    return params, P.build_mic_positions(cfg), cfg["physics"]["speed_of_sound"]


def to_py(q, fs):
    """Model event -> the feature dict gs_det_events uses."""
    return dict(idx_hf=int(q["idx_hf"]), idx_lf=int(q["idx_lf"]), band_k=0, snr_hf=q["snr_h"] * K,
                snr_lf=q["snr_l"] * K, crest=q["crest"] * K, rise_ms=q["rise"] / 2 / fs * 1e3,
                lf_width_ms=1e3, hf_excess=q["hfx"] * K, prominence=q["prom"] * K,
                t=q["idx_hf"] / fs, cls=CLS[q["cls"]], fpga_sw_on=q["sw_on"] / fs, fpga_mb_on=q["mb_on"] / fs)


def shots_with(xf, fs, params, mic_pos, c, events=None):
    """detect_shots, optionally with the event list replaced by the FPGA model's events."""
    orig = E.classify_events
    if events is not None:
        def patched(x, fs_, p, k=25):
            return E.EventFeatures(x, fs_, p), [dict(e) for e in events]
        E.classify_events = patched
    try:
        return E.detect_shots(xf, fs, params, mic_pos=mic_pos, c=c)["shots"]
    finally:
        E.classify_events = orig


def compare(path, setup, verbose=True):
    params, mic_pos, c = setup
    fs, x24, xf = M.load_wav_s24(path)
    xf = xf[:, :4] / np.abs(xf[:, :4]).max()
    m = M.DetModel(fs)
    r = m.run(x24[:, :4])
    mev = r["events"]
    ref = shots_with(xf, fs, params, mic_pos, c)
    hyb = shots_with(xf, fs, params, mic_pos, c, [to_py(q, fs) for q in sorted(mev, key=lambda q: q["idx_hf"])])
    ok = len(ref) == len(hyb)
    lines, ons = [], []
    for i in range(max(len(ref), len(hyb))):
        a = ref[i] if i < len(ref) else None
        b = hyb[i] if i < len(hyb) else None
        f = lambda v: "   --   " if v is None else f"{v:8.4f}"
        same = (a is not None and b is not None and a["event_class"] == b["event_class"]
                and all((a[k] is None) == (b[k] is None) and (a[k] is None or abs(a[k] - b[k]) <= 2e-3)
                        for k in ("t_sw", "t_mb")))
        ok &= same
        lines.append(f"  shot {i + 1}: python {a['event_class'] if a else '--':7s} SW {f(a and a['t_sw'])} MB {f(a and a['t_mb'])}"
                     f" | with FPGA events {b['event_class'] if b else '--':7s} SW {f(b and b['t_sw'])} MB {f(b and b['t_mb'])}"
                     + ("" if same else "   <-- DIFFERS"))
        # FPGA onsets (of the FPGA events that detect_shots picked) vs the Python onsets
        if same:
            for key, fk, ok_ in (("t_sw", "sw_features", "fpga_sw_on"), ("t_mb", "mb_features", "fpga_mb_on")):
                if a[key] is not None:
                    ons.append((key, a[key], b[fk][ok_]))
    if verbose:
        print(f"== {os.path.basename(path)}  fs {fs}  FPGA events {len(mev)} "
              f"(SW {sum(q['cls'] == 1 for q in mev)}, MB? {sum(q['cls'] == 2 for q in mev)})  -> {'SAME SHOTS' if ok else 'DIFFERENT'}")
        for l in lines:
            print(l)
        for key, t, tm in ons:
            print(f"    onset {key}: python {t:.5f}  fpga " + ("--" if tm is None else f"{tm:.5f}  ({1e3 * (tm - t):+.3f} ms)"))
    return ok, ons, m


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("wav", nargs="+")
    a = ap.parse_args()
    setup = load_cfg()
    res = [compare(p, setup) for p in a.wav]
    print(f"\n{sum(r[0] for r in res)} of {len(res)} recordings: same shots with the FPGA events")
    d = [abs(t - tm) * 1e3 for _, ons, _ in res for _, t, tm in ons if tm is not None]
    if d:
        print(f"onset differences: max {max(d):.3f} ms, median {np.median(d):.3f} ms over {len(d)} onsets")
