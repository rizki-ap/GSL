#!/usr/bin/env python3
"""run_s1fe.py -- bit-exact check of the RTL (s1fe_top) against s1fe_model.py.

    python run_s1fe.py rec.wav [--t0 0.0] [--dur 0] [--sim verilator|icarus|modelsim] [--frame-div 800]
                       [--vsim-bin <folder>] [--gui]

Plays the recording (or a section of it) through the model and through the RTL
(tb_s1fe.v) and compares every event and tail record.
"""
import argparse, os, shutil, subprocess, sys
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import s1fe_model as M
import gen_s1fe as G

RTL = ["s1fe_top.v", "s1_stream.v", "s1_cand.v", "s1_feat.v", "s1_tail.v"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("wav")
    ap.add_argument("--t0", type=float, default=0.0)
    ap.add_argument("--dur", type=float, default=0.0, help="seconds (0 = to the end)")
    ap.add_argument("--sim", default="verilator", choices=["verilator", "icarus", "modelsim"],
                    help="modelsim = ModelSim-Altera / ModelSim-Intel / Questa (vlog, vsim)")
    ap.add_argument("--vsim-bin", default=os.environ.get("GSL_VSIM_BIN"), help="folder with vsim / vlog")
    ap.add_argument("--gui", action="store_true", help="ModelSim: open the GUI with waves")
    ap.add_argument("--frame-div", type=int, default=0, help="clocks per frame (default: 100 MHz / fs)")
    ap.add_argument("--work", default=os.path.join(HERE, "work"))
    a = ap.parse_args()
    fs, x24, _ = M.load_wav_s24(a.wav)
    i0 = int(a.t0 * fs)
    i1 = len(x24) if a.dur <= 0 else min(len(x24), i0 + int(a.dur * fs))
    x = x24[i0:i1, :4]
    c = G.make_cfg(fs)
    if a.frame_div <= 0:
        a.frame_div = int(100e6 // fs)
    tag = c["tag"]
    bdir = os.path.join(a.work, f"build_{tag}_{a.frame_div}")
    rdir = os.path.join(a.work, "run_" + os.path.splitext(os.path.basename(a.wav))[0] + f"_{a.t0:g}_{a.dur:g}")
    for d in (bdir, rdir):
        os.makedirs(d, exist_ok=True)
        tmp = os.path.join(d, "tmp")
        os.makedirs(tmp, exist_ok=True)
        G.write_files(c, tmp)
        for fn in os.listdir(tmp):          # copy only what changed (keeps the build up to date)
            dst = os.path.join(d, "s1fe_cfg.vh" if fn == f"s1fe_cfg_{tag}.vh" else fn)
            new = open(os.path.join(tmp, fn)).read()
            if not os.path.exists(dst) or open(dst).read() != new:
                open(dst, "w").write(new)
        shutil.rmtree(tmp)
    with open(os.path.join(rdir, "in.hex"), "w") as f:
        for r_ in x:
            f.write("".join(f"{int(v) & 0xFFFFFF:06x}" for v in r_) + "\n")
    # model
    m = M.S1FE(fs)
    r = m.run(x)
    ref = [M.format_event(e) for e in r["events"]] + [M.format_tail(t) for t in r["tails"]]
    # RTL
    src = [os.path.join(HERE, f) for f in RTL] + [os.path.join(HERE, "tb_s1fe.v")]
    nf = len(x)
    if a.sim == "modelsim":
        sys.path.insert(0, os.path.join(HERE, "..", "msim"))
        from simtool import Sim
        sim = Sim("modelsim", a.vsim_bin, a.gui)
        d = sim.compile(rdir, "tb_s1fe", src, incdirs=[bdir],
                        params={"NF": nf, "NFMAX": nf, "FRAME_DIV": a.frame_div})
        wave = os.path.join(HERE, "..", "msim", "wave_detect.do")
        sim.write_do(d, os.path.join(rdir, "msim_run.do"), src, incdirs=[bdir], plusargs=[f"+nf={nf}"], wave=wave)
        sim.run(d, plusargs=[f"+nf={nf}"], wave=wave if a.gui else None)
    elif a.sim == "icarus":
        subprocess.run(["iverilog", "-g2012", "-o", "tb", "-I", bdir, f"-Ptb_s1fe.NF={nf}", f"-Ptb_s1fe.NFMAX={nf}",
                        f"-Ptb_s1fe.FRAME_DIV={a.frame_div}"] + src, cwd=rdir, check=True)
        subprocess.run(["vvp", "-n", "tb"], cwd=rdir, check=True, stdout=subprocess.DEVNULL)
    else:
        exe = os.path.join(bdir, "obj", "Vtb_s1fe")
        newest = max(os.path.getmtime(p) for p in src + [os.path.join(bdir, "s1fe_cfg.vh")])
        if not os.path.exists(exe) or os.path.getmtime(exe) < newest:
            subprocess.run(["verilator", "--binary", "-j", "2", "-O3", "--x-assign", "fast", "--x-initial", "fast",
                            "--top-module", "tb_s1fe", "-Wno-fatal", "-Wno-lint", "-Wno-style", "-Wno-WIDTH",
                            "-Wno-INITIALDLY", f"-GFRAME_DIV={a.frame_div}", "-I.", "--Mdir", "obj"] + src,
                           cwd=bdir, check=True, stdout=subprocess.DEVNULL)
        subprocess.run([exe, f"+nf={nf}"], cwd=rdir, check=True, stdout=subprocess.DEVNULL)
    got = [l.strip() for l in open(os.path.join(rdir, "s1fe_rtl.txt")) if l.strip()]
    st = [l for l in got if l.startswith("ST")]
    cd_g = [l for l in got if l.startswith("CD")]
    cd_r = [f"CD {row[1]} {row[2]} {row[3]} {row[4]} {row[5]}" for row in r["cands"]]
    got = [l for l in got if not l.startswith(("ST", "CD"))]
    ev_r, ev_g = sorted(l for l in ref if l.startswith("EV")), sorted(l for l in got if l.startswith("EV"))
    tl_r, tl_g = sorted(l for l in ref if l.startswith("TL")), sorted(l for l in got if l.startswith("TL"))
    ok = ev_r == ev_g and tl_r == tl_g
    print(f"{os.path.basename(a.wav)} [{a.t0:.2f} s, {nf} frames, fs {fs}]: model {len(ev_r)} events {len(tl_r)} tails, "
          f"RTL {len(ev_g)} events {len(tl_g)} tails -> {'BIT-EXACT' if ok else 'DIFFERENT'}  {st[0] if st else ''}")
    if cd_g != cd_r[:len(cd_g)]:
        k = next(i for i in range(len(cd_g)) if i >= len(cd_r) or cd_g[i] != cd_r[i])
        print(f"  candidates differ at #{k}: model {cd_r[k] if k < len(cd_r) else '-'}  RTL {cd_g[k]}")
    if not ok:
        for name, R, Gt in (("events", ev_r, ev_g), ("tails", tl_r, tl_g)):
            only_r = [l for l in R if l not in Gt]
            only_g = [l for l in Gt if l not in R]
            for l in only_r[:8]:
                print("  model only:", l)
            for l in only_g[:8]:
                print("  RTL only:  ", l)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
