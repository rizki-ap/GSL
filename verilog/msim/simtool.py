#!/usr/bin/env python3
"""simtool.py -- one interface to ModelSim / Questa (and Icarus) for the GSL testbenches.

The testbenches in verilog/ are data driven: a Python script writes the stimulus,
the simulator runs the testbench in the block folder (the RTL opens its ROM files
by name there), and a Python script checks the logs. This module only compiles
and runs; the scripts that use it are run_msim.py, detect/run_s1fe.py and
soc/soc_check.py.

    from simtool import Sim
    sim = Sim('modelsim', bindir=None, gui=False)
    d = sim.compile(cwd, 'tb_gcc_engine', files, incdirs=[], params={'FRAME_DIV': 700})
    rc, out = sim.run(d, plusargs=['+nf=1000'], wave='wave_corr.do')

Tools:
  modelsim  ModelSim-Altera / ModelSim-Intel FPGA / Questa-Intel FPGA (vlib, vlog, vsim).
            Library 'msim_lib' in the block folder. Parameters are set with -G at vsim time.
  icarus    Icarus Verilog 11+ (iverilog, vvp); used to test this flow without ModelSim.
"""
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
LIB = 'msim_lib'


class SimError(RuntimeError):
    pass


def _tcl(p):
    """Path for a Tcl / .do command: forward slashes (a backslash is an escape in Tcl)."""
    return str(p).replace('\\', '/')


def _fmt_s(t):
    return f"{t:.0f} s" if t < 120 else f"{t / 60:.1f} min"


class Design:
    def __init__(self, cwd, top, params, exe=None):
        self.cwd, self.top, self.params, self.exe = cwd, top, dict(params or {}), exe


class Sim:
    def __init__(self, tool='modelsim', bindir=None, gui=False, verbose=False):
        if tool not in ('modelsim', 'icarus'):
            raise ValueError(tool)
        self.tool, self.bindir, self.gui, self.verbose = tool, bindir, gui, verbose
        if gui and tool != 'modelsim':
            raise ValueError('--gui needs ModelSim / Questa')

    # ------------------------------------------------------------------ helpers
    def exe(self, name):
        if self.bindir:
            for cand in (name, name + '.exe'):
                p = os.path.join(self.bindir, cand)
                if os.path.exists(p):
                    return p
            return os.path.join(self.bindir, name)
        p = shutil.which(name)
        if p is None:
            hint = ("add the ModelSim / Questa 'win64' (Windows) or 'bin' (Linux) folder to PATH, "
                    "or pass --vsim-bin <folder>" if self.tool == 'modelsim' else "install Icarus Verilog")
            raise SimError(f"'{name}' not found: {hint}")
        return p

    def _call(self, cmd, cwd, what, capture=True):
        if self.verbose:
            print('   $', ' '.join(f'"{c}"' if ' ' in c else c for c in cmd), f'   (in {cwd})')
        t0 = time.time()
        if capture:
            p = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, errors='replace')
            out = p.stdout
        else:
            p = subprocess.run(cmd, cwd=cwd)
            out = ''
        dt = time.time() - t0
        bad = [l for l in out.splitlines()
               if l.lstrip('# ').startswith(('** Error', '** Fatal', 'Error:', 'ERROR:', 'FATAL'))]
        if p.returncode != 0 or bad:
            tail = '\n'.join(out.splitlines()[-40:])
            raise SimError(f"{what} failed (exit {p.returncode}):\n{tail}")
        return out, dt

    # ------------------------------------------------------------------ compile
    def compile(self, cwd, top, files, incdirs=(), params=None, defines=()):
        """Compile the testbench `top` and the RTL `files` (paths relative to cwd or absolute)."""
        params = dict(params or {})
        if self.tool == 'modelsim':
            if not os.path.isdir(os.path.join(cwd, LIB)):
                self._call([self.exe('vlib'), LIB], cwd, 'vlib')
            cmd = [self.exe('vlog'), '-work', LIB, '-quiet', '-incr']
            cmd += [f'+incdir+{d}' for d in incdirs] + [f'+define+{d}' for d in defines] + list(files)
            out, dt = self._call(cmd, cwd, 'vlog (compile)')
            nwarn = sum(1 for l in out.splitlines() if '** Warning' in l)
            print(f"   compiled {len(files)} files with vlog ({nwarn} warnings, {_fmt_s(dt)})")
            return Design(cwd, top, params)
        exe = f'{top}.vvp'
        cmd = [self.exe('iverilog'), '-g2005', '-o', exe, '-s', top]
        cmd += [f'-I{d}' for d in incdirs] + [f'-D{d}' for d in defines]
        cmd += [f'-P{top}.{k}={v}' for k, v in params.items()] + list(files)
        out, dt = self._call(cmd, cwd, 'iverilog (compile)')
        print(f"   compiled {len(files)} files with iverilog ({_fmt_s(dt)})")
        return Design(cwd, top, params, exe)

    # ------------------------------------------------------------------ run
    def run(self, d, plusargs=(), wave=None, label=''):
        """Run the testbench until $finish. Returns its transcript (stdout)."""
        what = f"simulation {label or d.top}"
        if self.tool == 'icarus':
            out, dt = self._call([self.exe('vvp'), '-n', d.exe] + list(plusargs), d.cwd, what)
            print(f"   simulated {label or d.top} with vvp ({_fmt_s(dt)})")
            return out
        gen = [f'-G{k}={v}' for k, v in d.params.items()]
        if self.gui:
            do = []
            if wave:
                do.append(f'do {{{_tcl(wave)}}}')
            do.append('run -all')
            cmd = [self.exe('vsim'), '-gui', '-voptargs=+acc', '-onfinish', 'stop', f'{LIB}.{d.top}'] + gen
            cmd += list(plusargs) + ['-do', '; '.join(do)]
            print(f"   ModelSim GUI opened for {label or d.top}: look at the waves, then close ModelSim "
                  f"(File > Quit) to continue with the check")
            if self.verbose:
                print('   $', ' '.join(cmd))
            subprocess.run(cmd, cwd=d.cwd)            # exit code of a closed GUI is not meaningful
            return ''
        cmd = [self.exe('vsim'), '-c', '-quiet', '-onfinish', 'exit', f'{LIB}.{d.top}'] + gen
        cmd += list(plusargs) + ['-do', 'run -all; quit -f']
        out, dt = self._call(cmd, d.cwd, what)
        print(f"   simulated {label or d.top} with vsim ({_fmt_s(dt)})")
        return out

    def write_do(self, d, path, files, incdirs=(), plusargs=(), wave=None, defines=()):
        """Write a .do file that repeats this compile + run inside the ModelSim GUI."""
        gen = ' '.join(f'-G{k}={v}' for k, v in d.params.items())
        inc = ' '.join(f'{{+incdir+{_tcl(x)}}}' if ' ' in x else f'+incdir+{_tcl(x)}' for x in incdirs)
        files = [f'{{{_tcl(f)}}}' if ' ' in f else _tcl(f) for f in files]
        plusargs = [_tcl(x) for x in plusargs]
        dfs = ' '.join(f'+define+{x}' for x in defines)
        lines = [
            '# Generated by verilog/msim/run_msim.py -- repeat this simulation in the ModelSim GUI:',
            f'#   cd {{{_tcl(d.cwd)}}}',
            f'#   do {os.path.basename(path)}',
            '# (the stimulus files are the ones the last run_msim.py run prepared)',
            f'if {{![file isdirectory {LIB}]}} {{ vlib {LIB} }}',
            f'vlog -work {LIB} -incr {inc} {dfs} \\',
        ]
        lines += [f'    {f} \\' for f in files[:-1]] + [f'    {files[-1]}']
        lines.append(f'vsim -voptargs=+acc -onfinish stop {LIB}.{d.top} {gen} {" ".join(plusargs)}')
        if wave:
            lines.append(f'do {{{_tcl(wave)}}}')
        lines.append('run -all')
        with open(path, 'w', newline='\n') as f:
            f.write('\n'.join(lines) + '\n')


def add_args(ap):
    """Common command-line options."""
    ap.add_argument('--tool', default='modelsim', choices=['modelsim', 'icarus'],
                    help='simulator (default modelsim = ModelSim / Questa)')
    ap.add_argument('--vsim-bin', default=os.environ.get('GSL_VSIM_BIN'),
                    help='folder with vsim / vlog (default: PATH, or env GSL_VSIM_BIN)')
    ap.add_argument('--gui', action='store_true', help='open the ModelSim GUI with waves instead of batch mode')
    ap.add_argument('-v', '--verbose', action='store_true', help='print the simulator commands')


def from_args(a):
    return Sim(a.tool, a.vsim_bin, a.gui, a.verbose)


if __name__ == '__main__':
    print(__doc__)
    sys.exit(0)
