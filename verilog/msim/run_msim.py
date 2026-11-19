#!/usr/bin/env python3
"""
run_msim.py -- run the GSL Verilog testbenches in ModelSim / Questa (no make needed).

    python run_msim.py all                  quick set: corr, fft, detect, core, soc
    python run_msim.py corr                 correlation engine, 9 synthetic jobs
    python run_msim.py fft                  fft2048 unit test
    python run_msim.py detect [--wav F --t0 S --dur S]
    python run_msim.py core   [--wav F ... --t0 S --dur S]
    python run_msim.py soc                  gsl_mm, replays the recordings of the last `core` run
    python run_msim.py core --full          the Makefile set: 4 recordings x 3 s (hours in ModelSim)

Options:
    --vsim-bin <folder>   folder with vsim.exe / vlog.exe if they are not on PATH
                          (or set the environment variable GSL_VSIM_BIN)
    --gui                 open the ModelSim GUI with prepared waves (one test at a time);
                          close ModelSim to continue with the check
    --tool icarus         same flow with Icarus Verilog (for a PC without ModelSim)
    --frame-div N         clocks per audio frame in detect / core / soc (default 700)
    -v                    print every simulator command

Every test: Python writes the stimulus -> vlog / vsim run the testbench in the block
folder -> Python compares the logs bit-exact with the bit-true models. Each run also
writes <block>/msim_run.do, which repeats the simulation inside the ModelSim GUI.
Guide: verilog/docs/MODELSIM_QUARTUS.md
"""
import argparse
import glob
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
VER = os.path.normpath(os.path.join(HERE, '..'))
sys.path.insert(0, HERE)
from simtool import Sim, SimError, add_args, from_args       # noqa: E402

PY = sys.executable
FR, DE, CO, CR, SO = (os.path.join(VER, d) for d in ('frontend', 'detect', 'corr', 'core', 'soc'))
CIP = os.path.normpath(os.path.join(VER, '..', 'sound', 'Cipatat'))

FFT_RTL = ['fft_sdp_ram.v', 'fft_buf_bank.v', 'fft2048_twiddle_rom.v', 'fft2048_bfly.v', 'fft2048.v']
CORR_RTL = FFT_RTL + ['xspec_unit.v', 'xspec.v', 'gcc_loader.v', 'peak_search.v', 'gcc_engine.v',
                      '../frontend/cap_ring.v']
CORE_RTL = ['gsl_core.v', 'evt_sched.v',
            '../frontend/replay_src.v', '../frontend/timebase.v', '../frontend/fe_cond.v',
            '../frontend/mb_decim.v', '../frontend/cap_ring.v',
            '../detect/s1fe_top.v', '../detect/s1_stream.v', '../detect/s1_cand.v', '../detect/s1_feat.v',
            '../detect/s1_tail.v'] + ['../corr/' + f for f in CORR_RTL[:-1]]

# quick tests: short sections around a shot (a few minutes each in ModelSim)
DETECT_QUICK = dict(wav='shot-01_audio_4ch_cut.wav', t0=0.90, dur=0.30)    # 3 events, 1 tail
CORE_QUICK = dict(wav=['shot-04_audio_4ch_cut.wav'], t0=0.70, dur=0.30)    # 4 events, 5 jobs
CORE_FULL = dict(wav=['shot-01_audio_4ch_cut.wav', 'shot-04_audio_4ch_cut.wav',
                      'shot-15_audio_4ch_cut.wav', 'shot-17_audio_4ch_cut.wav'], t0=0.0, dur=3.0)


def py(script, *args, cwd):
    """Run a project Python script; return (ok, output)."""
    p = subprocess.run([PY, script, *map(str, args)], cwd=cwd, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, text=True, errors='replace')
    return p.returncode == 0, p.stdout


def show(out, n=None):
    lines = out.rstrip().splitlines()
    for l in (lines if n is None else lines[-n:]):
        print('   ' + l)


def need(ok, out, what):
    if not ok:
        show(out, 30)
        raise SimError(f'{what} failed')


def wav_path(w):
    return w if os.path.exists(w) else os.path.join(CIP, w)


# ---------------------------------------------------------------- ROMs
def corr_roms(fs=100000):
    for script, outs, args in (('gen_twiddle2048.py', ['tw2048_re.hex', 'tw2048_im.hex'], []),
                               ('gen_rsqrt_rom.py', ['rsqrt1024.hex'], []),
                               ('gen_corr_rom.py', [f'xcw_{fs // 1000}k.hex', 'taper256.hex'], ['--fs', fs])):
        if not all(os.path.exists(os.path.join(CO, o)) for o in outs):
            need(*py(script, *args, cwd=CO), script)


def core_roms():
    """As `make roms` in core/: generate every ROM and copy it next to the core simulation."""
    need(*py('gen_stream_coef.py', cwd=FR), 'frontend/gen_stream_coef.py')
    corr_roms()
    need(*py('gen_s1fe.py', cwd=DE), 'detect/gen_s1fe.py')
    shutil.copy(os.path.join(DE, 's1fe_cfg_100k.vh'), os.path.join(DE, 's1fe_cfg.vh'))
    for d, fn in ((FR, 'fe_fdelay.hex'), (FR, 'decim63.hex'), (CO, 'tw2048_re.hex'), (CO, 'tw2048_im.hex'),
                  (CO, 'rsqrt1024.hex'), (CO, 'xcw_100k.hex'), (CO, 'taper256.hex'), (DE, 's1fe_bq_100k.hex'),
                  (DE, 's1fe_ap.hex'), (DE, 's1fe_log.hex'), (DE, 's1fe_exp.hex')):
        shutil.copy(os.path.join(d, fn), CR)


# ---------------------------------------------------------------- tests
def t_corr(sim, a):
    corr_roms()
    for f in glob.glob(os.path.join(CO, 'cj_out_*.txt')):
        os.remove(f)
    ok, out = py('corr_check.py', 'prepare', cwd=CO)
    need(ok, out, 'corr_check.py prepare')
    show(out, 1)
    files = CORR_RTL + ['tb_gcc_engine.v']
    d = sim.compile(CO, 'tb_gcc_engine', files)
    wave = os.path.join(HERE, 'wave_corr.do')
    sim.write_do(d, os.path.join(CO, 'msim_run.do'), files, wave=wave)
    out = sim.run(d, wave=wave)
    show('\n'.join(l for l in out.splitlines() if 'job ' in l or 'RTL run' in l or 'error' in l.lower()))
    ok, out = py('corr_check.py', 'check', cwd=CO)
    show(out)
    return ok and 'ALL CHECKS PASSED' in out


def t_fft(sim, a):
    corr_roms()
    for f in glob.glob(os.path.join(CO, 'tb_vec_*.txt')):
        os.remove(f)
    files = FFT_RTL + ['tb_fft2048.v']
    d = sim.compile(CO, 'tb_fft2048', files)
    wave = os.path.join(HERE, 'wave_fft.do')
    sim.write_do(d, os.path.join(CO, 'msim_run_fft.do'), files, wave=wave)
    out = sim.run(d, wave=wave)
    show('\n'.join(l for l in out.splitlines() if l.strip().lstrip('#').strip())[-2000:], 12)
    vec = sorted(os.path.basename(f) for f in glob.glob(os.path.join(CO, 'tb_vec_*.txt')))
    if not vec:
        print('   no tb_vec_*.txt written')
        return False
    ok, out = py('fft2048_model.py', 'check', *vec, cwd=CO)
    show(out, 12)
    return ok


def t_detect(sim, a):
    w = wav_path(a.wav[0] if a.wav else DETECT_QUICK['wav'])
    t0 = DETECT_QUICK['t0'] if a.t0 is None else a.t0
    dur = DETECT_QUICK['dur'] if a.dur is None else a.dur
    args = [w, '--t0', t0, '--dur', dur, '--sim', sim.tool, '--frame-div', a.frame_div]
    if sim.tool == 'modelsim':
        if sim.bindir:
            args += ['--vsim-bin', sim.bindir]
        if sim.gui:
            args += ['--gui']
    print(f"   {os.path.basename(w)}, {t0} s + {dur} s (bit-true model first, then the RTL)")
    t = time.time()
    p = subprocess.run([PY, 'run_s1fe.py', *map(str, args)], cwd=DE, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, text=True, errors='replace')
    show(p.stdout, 12)
    print(f"   ({(time.time() - t) / 60:.1f} min)")
    return p.returncode == 0 and 'BIT-EXACT' in p.stdout


def t_core(sim, a):
    q = CORE_FULL if a.full else CORE_QUICK
    wavs = [wav_path(w) for w in (a.wav or q['wav'])]
    t0 = q['t0'] if a.t0 is None else a.t0
    dur = q['dur'] if a.dur is None else a.dur
    core_roms()
    ok, out = py('core_check.py', 'prepare', *wavs, '--t0', t0, '--dur', dur, cwd=CR)
    need(ok, out, 'core_check.py prepare')
    show(out)
    files = CORE_RTL + ['tb_gsl_core.v']
    d = sim.compile(CR, 'tb_gsl_core', files, incdirs=['../detect'], params={'FRAME_DIV': a.frame_div})
    wave = os.path.join(HERE, 'wave_core.do')
    recs = [l.split() for l in open(os.path.join(CR, 'core_list.txt')) if l.strip()]
    for i, (name, n) in enumerate(recs):
        plus = [f'+stim=core_{name}.hex', f'+nframes={n}', '+cfg=core_cfg.txt',
                f'+hj=core_{name}_hj.txt', f'+out=core_{name}']
        if i == 0:
            sim.write_do(d, os.path.join(CR, 'msim_run.do'), files, incdirs=['../detect'], plusargs=plus,
                         wave=wave)
        print(f"   --- {name}: {n} frames = {int(n) * a.frame_div / 1e6:.0f} M clock cycles")
        out = sim.run(d, plusargs=plus, wave=wave, label=name)
        show('\n'.join(l for l in out.splitlines() if 'events' in l or 'simulated' in l))
    ok, out = py('core_check.py', 'check', cwd=CR)
    show(out)
    return ok and 'gsl_core: PASSED' in out


def t_soc(sim, a):
    if not os.path.exists(os.path.join(CR, 'core_list.txt')):
        print('   no core run found: running `core` first')
        if not t_core(sim, a):
            return False
    args = ['--sim', sim.tool, '--frame-div', a.frame_div]
    if sim.bindir:
        args += ['--vsim-bin', sim.bindir]
    if not a.full:
        args += ['--skip-stress']
    print('   replays every recording of the last core run through gsl_mm'
          + ('' if a.full else ' (overflow stress test only with --full)'))
    p = subprocess.run([PY, 'soc_check.py', *map(str, args)], cwd=SO, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, text=True, errors='replace')
    show(p.stdout)
    return p.returncode == 0 and 'PASSED' in p.stdout


TESTS = {'corr': t_corr, 'fft': t_fft, 'detect': t_detect, 'core': t_core, 'soc': t_soc}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('tests', nargs='+', choices=list(TESTS) + ['all'])
    ap.add_argument('--wav', nargs='*', help='recording(s): a path, or a file name in sound/Cipatat')
    ap.add_argument('--t0', type=float, help='start of the section (s)')
    ap.add_argument('--dur', type=float, help='length of the section (s, 0 = whole file)')
    ap.add_argument('--full', action='store_true', help='long Makefile test set (hours in ModelSim)')
    ap.add_argument('--frame-div', type=int, default=700)
    add_args(ap)
    a = ap.parse_args()
    tests = list(TESTS) if 'all' in a.tests else a.tests
    if a.gui and len(tests) > 1:
        sys.exit('--gui: run one test at a time')
    sim = from_args(a)
    res = []
    for t in tests:
        print('=' * 72)
        print(f' {t}   ({sim.tool}{", GUI" if sim.gui else ""})')
        print('=' * 72)
        t1 = time.time()
        try:
            ok = TESTS[t](sim, a)
        except SimError as e:
            print(f'   {e}')
            ok = False
        res.append((t, ok, time.time() - t1))
    print('=' * 72)
    for t, ok, dt in res:
        print(f'   {t:8s} {"PASS" if ok else "FAIL"}   {dt / 60:5.1f} min')
    allok = all(ok for _, ok, _ in res)
    print(f' {"ALL PASSED" if allok else "FAILED"}')
    print('=' * 72)
    sys.exit(0 if allok else 1)


if __name__ == '__main__':
    main()
