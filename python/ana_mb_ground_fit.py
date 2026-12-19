"""Muzzle-blast level check: generator Stage 1 vs the 8 Cipatat development shots (Dec 2026).

For each shot the generator is run at the reference geometry (PILAR-V array 1.25 m above ground,
gun 1.5 m, reference range and miss distance, shot temperature, 80 % humidity), muzzle blast only,
with the calibre's library source and directivity. The received peak (direct + ground reflection,
20 Hz high-pass, mean over the 4 channels) is compared with the measured blast peak
(sound/Cipatat_clean/metadata.md, "Levels with this calibration").

  python ana_mb_ground_fit.py                    # constant vs impedance ground, gen_config.ini
  python ana_mb_ground_fit.py -sweep 50,80,110,150,200,300
"""
import argparse
import warnings

import numpy as np
from scipy.signal import butter, sosfilt

import gs_gen_physic as gp
import gs_gen_clean_signal as gc

# shot, calibre, reference range (m), miss distance (m), air temperature (C), measured MB peak (dB re 20 uPa)
SHOTS = [("01", "5.56_NATO", 306, 20, 26, 98.0), ("02", "7.62x39", 306, 20, 9, 109.0),
         ("03", "7.62x54R", 500, 10, 27, 105.0), ("04", "7.62_NATO", 304, 30, 27, 105.0),
         ("05", "8.6x70", 517, 10, 27, 85.0), ("06", "12.7_NATO", 764, 30, 35, 92.0),
         ("15", "7.62x39", 300, 10, 27, 103.0), ("16", "5.56_NATO", 304, 10, 27, 98.0)]


def received_peak_db(ini, cal, rng, miss, temp_c, model, sigma=None):
    cfg = gp.load_config(ini, "PILAR-V", "muzzle_blast")
    cfg["bullet"]["caliber"] = cal
    cfg["trajectory"].update(range=float(rng), y_miss=float(miss))
    cfg["atmosphere"].update(enabled=True, temp_c=float(temp_c), humidity_pct=80.0)
    cfg["ground"].update(enabled=True, array_height_m=1.25, blast_model=model)
    cfg["muzzle_blast"].update(w_g_tnt=None, directivity_e=None)
    if sigma is not None:
        cfg["ground"]["flow_resistivity_kpa_s_m2"] = float(sigma)
    sig, fs, _ = gc.generate_clean(cfg)
    sos = butter(2, 20.0, "hp", fs=fs, output="sos")
    pk = np.mean([np.max(np.abs(sosfilt(sos, s))) for s in sig])
    return 20.0 * np.log10(pk / 2e-5)


def summary(err):
    err = np.asarray(err)
    return f"median {np.median(err):+.1f} dB, RMS {np.sqrt(np.mean(err ** 2)):.1f} dB, worst {err[np.argmax(np.abs(err))]:+.1f} dB"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("config", nargs="?", default="gen_config.ini")
    ap.add_argument("-sweep", default="", help="comma-separated flow resistivities (kPa s/m^2) to try")
    a = ap.parse_args()
    warnings.simplefilter("ignore", RuntimeWarning)
    if a.sweep:
        for sg in [float(x) for x in a.sweep.split(",")]:
            err = [received_peak_db(a.config, c, r, b, t, "impedance", sg) - m for _, c, r, b, t, m in SHOTS]
            print(f"sigma {sg:6.0f} kPa s/m^2: {summary(err)}   " + " ".join(f"{e:+.1f}" for e in err))
        return
    ec, ei = [], []
    print("shot calibre      range  measured  constant (err)    impedance (err)")
    for s, c, r, b, t, m in SHOTS:
        pc = received_peak_db(a.config, c, r, b, t, "constant")
        pi = received_peak_db(a.config, c, r, b, t, "impedance")
        ec.append(pc - m)
        ei.append(pi - m)
        print(f"{s}   {c:11s} {r:4d}   {m:6.1f}   {pc:6.1f} ({pc - m:+5.1f})   {pi:6.1f} ({pi - m:+5.1f})")
    print("constant : " + summary(ec))
    print("impedance: " + summary(ei))


if __name__ == "__main__":
    main()
