#!/usr/bin/env python3
"""gsl_mm check: registers, mailbox and replay DMA against the gsl_core run (../core).

Every ../core recording is replayed through gsl_mm: the recording comes from an
SDRAM model through the replay DMA, a processor model configures gsl_mm, submits
the same processor jobs through the HJ_* registers and reads every message over
the Avalon-MM slave. Pass criteria:

  1. x and y streams identical to the ../core run (the replay path delivers every
     frame in order),
  2. every event, tail, job, late job, result and lag window identical to the
     ../core log (compared as sets of lines: the mailbox may order events that
     happen within microseconds differently),
  3. no mailbox drops, late jobs, overflows, underflows or s1fe late candidates,
  4. overflow test: a slow processor loses whole messages (counted), never parts
     of one.

Needs the ../core outputs: run `make` in ../core first.

Usage: python3 soc_check.py [--only name ...] [--skip-stress]
       python3 soc_check.py --sim modelsim [--vsim-bin <folder>]   (ModelSim / Questa; compiles first)
       python3 soc_check.py --sim icarus
"""
import argparse
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CORE = os.path.normpath(os.path.join(HERE, '..', 'core'))
SIM = os.path.join(HERE, 'obj_dir', 'Vtb_gsl_mm')
RTL = ['gsl_mm.v', 'gsl_mbox.v', 'gsl_replay_dma.v', '../core/gsl_core.v', '../core/evt_sched.v',
       '../frontend/replay_src.v', '../frontend/timebase.v', '../frontend/fe_cond.v', '../frontend/mb_decim.v',
       '../frontend/cap_ring.v', '../detect/s1fe_top.v', '../detect/s1_stream.v', '../detect/s1_cand.v',
       '../detect/s1_feat.v', '../detect/s1_tail.v', '../corr/fft_sdp_ram.v', '../corr/fft_buf_bank.v',
       '../corr/fft2048_twiddle_rom.v', '../corr/fft2048_bfly.v', '../corr/fft2048.v', '../corr/xspec_unit.v',
       '../corr/xspec.v', '../corr/gcc_loader.v', '../corr/peak_search.v', '../corr/gcc_engine.v']
SIMTOOL = None          # (Sim, Design) when --sim modelsim / icarus


def recordings():
    lst = os.path.join(CORE, 'core_list.txt')
    if not os.path.exists(lst):
        sys.exit("../core/core_list.txt not found: run `make` in ../core first")
    return [(l.split()[0], int(l.split()[1])) for l in open(lst) if l.strip()]


def run(name, n, out, extra=(), hj=True):
    args = [f'+stim={CORE}/core_{name}.hex', f'+nframes={n}', f'+cfg={CORE}/core_cfg.txt',
            f'+out={out}', *extra] + ([f'+hj={CORE}/core_{name}_hj.txt'] if hj else [])
    if SIMTOOL:
        sim, d = SIMTOOL
        txt = sim.run(d, plusargs=[a.replace('\\', '/') for a in args], label=os.path.basename(out))
    else:
        txt = subprocess.run([SIM] + args, cwd=HERE, capture_output=True, text=True).stdout

    def num(label):
        m = re.search(label + r'\s*:\s*(\d+)', txt)
        return int(m.group(1)) if m else -1
    st = re.search(r'STATUS\s*:\s*([0-9a-fA-F]+)', txt)
    s1 = re.search(r's1fe status\s*:\s*late (\d+)', txt)
    return dict(late=num('late jobs'), ovf=num('pending overflow'), drops=num('mailbox drops'),
                status=int(st.group(1), 16) if st else -1, s1_late=int(s1.group(1)) if s1 else -1, log=txt)


def ev_lines(path):
    return [l.rstrip('\n') for l in open(path) if l.strip() and not l.startswith('E ')]


def check_recording(name, n):
    out = os.path.join(HERE, f'soc_{name}')
    ref = {k: os.path.join(CORE, f'core_{name}_{k}.txt') for k in ('x', 'y', 'ev')}
    if not all(os.path.exists(p) for p in ref.values()):
        return False, "../core output missing: run `make sim` in ../core"
    r = run(name, n, out)
    probs = []
    for k in ('x', 'y'):
        if open(f'{out}_{k}.txt', 'rb').read() != open(ref[k], 'rb').read():
            probs.append(f'{k} stream differs')
    a, b = ev_lines(f'{out}_ev.txt'), ev_lines(ref['ev'])
    if sorted(a) != sorted(b):
        probs.append(f'messages differ ({len(a)} vs {len(b)} lines)')
    order = 'same order' if a == b else 'same content, some messages reordered'
    if r['drops'] != 0 or r['late'] != 0 or r['ovf'] != 0 or r['s1_late'] != 0:
        probs.append(f"drops {r['drops']} late {r['late']} overflow {r['ovf']} s1fe late {r['s1_late']}")
    if r['status'] < 0 or r['status'] & 0x13:
        probs.append(f"STATUS {r['status']:#x}")
    msg = f"{len(b)} log lines identical ({order}); x, y streams identical" if not probs else '; '.join(probs)
    return not probs, msg


def overflow_test(name, n):
    """A processor 20000 cycles slower per word than the hardware: the 8192-word ring
    fills. Whole messages may be dropped (counted); every message that does arrive
    must be complete and correct. No processor jobs here: a processor this slow
    could not submit them in time."""
    out = os.path.join(HERE, 'soc_ovf')
    r = run(name, n, out, ['+slow=20000'], hj=False)
    got = ev_lines(out + '_ev.txt')
    ref = set(l for l in ev_lines(os.path.join(CORE, f'core_{name}_ev.txt'))
              if not (l.split()[0] in ('J', 'X', 'L', 'R') and l.split()[2] == '1'))
    foreign = [l for l in got if l not in ref]
    torn = 0
    for l in got:
        if l.startswith('R '):
            key = ' '.join(l.split()[1:4])
            nl = sum(1 for x in got if x.startswith(f'L {key} '))
            nref = sum(1 for x in ref if x.startswith(f'L {key} '))
            torn += nl != nref
    nres = sum(1 for l in got if l.startswith('R '))
    nref = sum(1 for l in ref if l.startswith('R '))       # automatic jobs only
    ok = r['drops'] > 0 and not foreign and torn == 0
    return ok, (f"{r['drops']} messages dropped and counted; {nres} of {nref} results arrived, "
                f"all complete and identical to ../core" if ok else
                f"drops {r['drops']}, foreign lines {len(foreign)}, torn results {torn}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--only', nargs='*')
    ap.add_argument('--skip-stress', action='store_true')
    ap.add_argument('--sim', default='verilator', choices=['verilator', 'modelsim', 'icarus'])
    ap.add_argument('--vsim-bin', default=os.environ.get('GSL_VSIM_BIN'), help='folder with vsim / vlog')
    ap.add_argument('--frame-div', type=int, default=700)
    a = ap.parse_args()
    if a.sim == 'verilator':
        if not os.path.exists(SIM):
            sys.exit("build first: make build")
    else:
        global SIMTOOL
        sys.path.insert(0, os.path.join(HERE, '..', 'msim'))
        from simtool import Sim
        sim = Sim(a.sim, a.vsim_bin)
        for fn in os.listdir(CORE):                    # ROMs next to the simulation
            if fn.endswith('.hex') and not fn.startswith('core_'):
                shutil.copy(os.path.join(CORE, fn), HERE)
        d = sim.compile(HERE, 'tb_gsl_mm', RTL + ['tb_gsl_mm.v'], incdirs=['../detect'],
                        params={'FRAME_DIV': a.frame_div})
        SIMTOOL = (sim, d)
        n0, f0 = recordings()[0]                       # GUI re-run of the first recording
        sim.write_do(d, os.path.join(HERE, 'msim_run.do'), RTL + ['tb_gsl_mm.v'], incdirs=['../detect'],
                     plusargs=[f'+stim=../core/core_{n0}.hex', f'+nframes={f0}', '+cfg=../core/core_cfg.txt',
                               f'+hj=../core/core_{n0}_hj.txt', f'+out=soc_{n0}'],
                     wave=os.path.join(HERE, '..', 'msim', 'wave_soc.do'))
    allok = True
    print("============================================================")
    print(" gsl_mm (registers, mailbox, replay DMA, processor jobs)")
    print("============================================================")
    recs = recordings()
    for name, n in recs:
        if a.only and name not in a.only:
            continue
        ok, msg = check_recording(name, n)
        allok &= ok
        print(f"  {name:16s} {'PASS' if ok else 'FAIL'}  {msg}")
    if not a.skip_stress:
        name, n = max(recs, key=lambda r: sum(1 for l in open(os.path.join(CORE, f'core_{r[0]}_ev.txt'))
                                              if l.startswith('R ')) / r[1])
        ok, msg = overflow_test(name, n)
        allok &= ok
        print(f"  {'overflow':16s} {'PASS' if ok else 'FAIL'}  {msg}  ({name})")
    print("============================================================")
    print(f" gsl_mm: {'PASSED' if allok else 'FAILED'}")
    print("============================================================")
    sys.exit(0 if allok else 1)


if __name__ == '__main__':
    main()
