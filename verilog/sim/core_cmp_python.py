#!/usr/bin/env python3
"""core_cmp_python.py -- does the 50 kHz Stage-1 chain of gsl_core find the same shots as Python?

gsl_core runs det at 50 kHz behind filt_hb_dec2 (to halve the det ring memory). This script runs,
per recording (resampled to 100 kHz as core_check.py does, through the filt_cond model):

    python      gs_det_events.detect_shots at 100 kHz (reference)
    fpga 50k    the same, with the event list replaced by the bit-true gsl_core chain
                (filt_hb_dec2 -> det at 50 kHz, indices converted to 100 kHz)
    fpga 100k   the same with the previous 100 kHz det (for comparison)

and compares the shots (class, SW / MB times within 2 ms) and the FPGA onsets.

    python core_cmp_python.py ../../sound/Cipatat_ori/rec-m16_audio_4ch_cut.wav ...
"""
import argparse
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, '..', 'model'))     # bit-true models, ROM generators
import core_model as CM                      # noqa: E402
import core_check as CC                      # noqa: E402
import det_cmp_python as CP                      # noqa: E402  (Python Stage 1, config, hybrid run)
import det_model                            # noqa: E402


def shots_desc(sh):
    return [(s['event_class'], s['t_sw'], s['t_mb']) for s in sh]


def same_shots(a, b, tol=2e-3):
    if len(a) != len(b):
        return False
    for (ca, swa, mba), (cb, swb, mbb) in zip(a, b):
        if ca != cb:
            return False
        for u, v in ((swa, swb), (mba, mbb)):
            if (u is None) != (v is None) or (u is not None and abs(u - v) > tol):
                return False
    return True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('wav', nargs='+')
    a = ap.parse_args()
    setup = CP.load_cfg()
    params, mic_pos, c = setup
    fs = CM.FS
    n_ok50 = n_ok100 = 0
    d50, d100 = [], []
    for path in a.wav:
        src = CC.load_wav_s16(path, 0.0, 0.0, 0.5)
        x = CM.filt_cond_model(src, CM.CFG)
        xf = x[:, :4] / max(1, np.abs(x[:, :4]).max())
        ref = CP.shots_with(xf, fs, params, mic_pos, c)
        s50 = det_model.DetModel(CM.FS_S1).run(CM.filt_hb_dec2_model(x))
        ev50, _ = CM.s1_to_x(s50['events'], s50['tails'])
        s100 = det_model.DetModel(fs).run(x << 8)
        out = {}
        for tag, evs in (('50k', ev50), ('100k', s100['events'])):
            ev = [CP.to_py(q, fs) for q in sorted(evs, key=lambda q: q['idx_hf'])]
            out[tag] = (CP.shots_with(xf, fs, params, mic_pos, c, ev), len(evs))
        r = shots_desc(ref)
        ok50 = same_shots(r, shots_desc(out['50k'][0]))
        ok100 = same_shots(r, shots_desc(out['100k'][0]))
        n_ok50 += ok50
        n_ok100 += ok100
        f = lambda v: '   --   ' if v is None else f'{v:8.4f}'
        print(f"== {os.path.basename(path)}: events fpga50k {out['50k'][1]}, fpga100k {out['100k'][1]}"
              f"  -> 50k {'SAME' if ok50 else 'DIFFERENT'}, 100k {'SAME' if ok100 else 'DIFFERENT'}")
        for tag in ('50k', '100k'):
            sh = out[tag][0]
            for i in range(max(len(ref), len(sh))):
                p = ref[i] if i < len(ref) else None
                q = sh[i] if i < len(sh) else None
                if p is not None and q is not None and p['event_class'] == q['event_class']:
                    for key, fk, ok_ in (('t_sw', 'sw_features', 'fpga_sw_on'), ('t_mb', 'mb_features', 'fpga_mb_on')):
                        if p[key] is not None and q[fk] and q[fk].get(ok_) is not None:
                            (d50 if tag == '50k' else d100).append(abs(q[fk][ok_] - p[key]) * 1e3)
                if tag == '50k' and not ok50 or tag == '100k' and not ok100:
                    print(f"   {tag:4s} shot {i + 1}: python {p['event_class'] if p else '--':7s} SW {f(p and p['t_sw'])}"
                          f" MB {f(p and p['t_mb'])} | fpga {q['event_class'] if q else '--':7s}"
                          f" SW {f(q and q['t_sw'])} MB {f(q and q['t_mb'])}")
    n = len(a.wav)
    print(f"\nsame shots as Python: fpga 50k {n_ok50} / {n}, fpga 100k {n_ok100} / {n}")
    for tag, d in (('50k', d50), ('100k', d100)):
        if d:
            print(f"FPGA onsets vs Python ({tag}): median {np.median(d):.3f} ms, max {max(d):.3f} ms over {len(d)}")


if __name__ == '__main__':
    main()
