# Running the Verilog simulations

How to install the tools and run the self-checking testbenches in `verilog/` with Verilator and make. **On Windows with ModelSim / Questa and Quartus 24.1, use `MODELSIM_QUARTUS.md` instead** (same checks, `msim/run_msim.py`, no make). Every block is checked bit-exact against a Python model, and the TDOAs against the Python detector (`python/gs_det_tdoa.py`).

| Folder | What it checks | Time |
|---|---|---|
| `detect/` | `s1fe` (Stage-1 events) vs `s1fe_model.py`, every event and tail record; model vs `gs_det_events.py` | ~3 min per recording |
| `corr/` | `gcc_engine` on 9 synthetic jobs (both weightings, each band, taper, ring wrap, quiet input, dead channel); `make fft`: `fft2048` | ~10 s; fft ~1.5 min |
| `core/` | `gsl_core` on Cipatat recordings at 100 kHz: streams, events, jobs, results and lag windows bit-exact; TDOAs vs `gs_det_tdoa.xcorr_tdoa` | ~3 min per 2 s of audio |
| `soc/` | `gsl_mm`: the same recordings through the replay DMA, CSR and mailbox, compared with the `core/` logs; slow-processor overflow test | like `core/` |

---

## Test rule: generator and detector are kept separate

The detector (FPGA RTL, its configuration, `python/det_config.ini`, `python/gs_det_*.py`, the processor software) must work as if it had never seen the generator or the ground truth.

| | May use | Must never use |
|---|---|---|
| **Generator side** (`gs_gen_*.py`, `gen_config.ini`, synthetic jobs in `corr_check.py prepare`) | anything | — |
| **Detector side** (RTL, FPGA configuration, `det_config.ini`, `gs_det_*.py`) | its own configuration, its own code, the signals | `gen_config.ini`, generator constants or libraries, ground truth |
| **Scoring** (`*_check.py check`) | ground truth, to measure errors only | feeding ground truth back into a detector computation |

The FPGA configuration comes from `det_config.ini` (`[detection]` through `detect/gen_s1fe.py`, `[tdoa]` windows and bands through `core/core_model.py` and `corr/gen_corr_rom.py`).

---

## 1. Software needed

| Software | Purpose |
|---|---|
| Verilator 5 (tested 5.020) | Simulator for `detect/`, `corr/`, `core/`, `soc/` |
| Icarus Verilog 11+ | `corr/` `make fft`; optional elsewhere |
| GNU make | Runs the steps |
| Python 3.8+ with numpy, scipy | Bit-true models and checks |
| numba | Optional; makes `s1fe_model.py` about 100× faster |
| GTKWave | Optional: waveforms |

## 2. Install

**Ubuntu / Debian:**
```bash
sudo apt update
sudo apt install -y verilator iverilog make python3 python3-numpy python3-scipy gtkwave
pip3 install numba            # optional
```

**Windows:** install WSL (`wsl --install` in an Administrator PowerShell, reboot, open Ubuntu), then the commands above. Your Windows drive is at `/mnt/c/` (for example `/mnt/d/GitHub/GSL`).

**macOS:** `brew install verilator icarus-verilog` and `pip3 install numpy scipy numba`.

Check: `verilator --version`, `python3 -c "import numpy, scipy"`.

## 3. Folder layout

```
GSL/
├── python/            the detector (det_config.ini, gs_det_*.py) and generator
├── sound/Cipatat/     recordings used by core/ and detect/
└── verilog/
    ├── frontend/      replay_src, timebase, fe_cond, mb_decim, cap_ring
    ├── detect/        s1fe (Stage 1)
    ├── corr/          gcc_engine, fft2048, xspec, peak_search
    ├── core/          gsl_core, evt_sched
    ├── soc/           gsl_mm, gsl_mbox, replay DMA; board/ (DE10-Standard)
    └── docs/          fpga_blocks.md, timing_budget.md, this file
```

The folders refer to each other with relative paths (`../corr`, `../../sound/Cipatat`), so keep this layout.

---

## 4. Run

Run them in this order (`core/` copies the ROMs the others generate; `soc/` compares with the `core/` logs).

### 4.1 `detect/` — Stage-1 events
```bash
cd GSL/verilog/detect
make gen                                    # constants, ROMs, s1fe_cfg_<fs>.vh
make check WAV=../../sound/Cipatat/shot-01_audio_4ch_cut.wav
make compare                                # FPGA model vs gs_det_events.py on the development cuts
```
Expected: `bit-exact` for every recording. Details: `detect/readme.md`.

### 4.2 `corr/` — correlation engine
```bash
cd ../corr
make            # ROMs -> 9 jobs -> ALL CHECKS PASSED
make fft        # fft2048 unit test
```
The engine check prints, per job, `BIT-EXACT` and the TDOA difference to `gs_det_tdoa.xcorr_tdoa` on the same window (within one 1/16-sample step).

### 4.3 `core/` — gsl_core
```bash
cd ../core
make                                        # Cipatat shot-01, 04, 15, 17, first 3 s each
make WAVS="my.wav" DUR=0                    # any 4-channel recording (resampled to 100 kHz)
```
Per recording: streams, `s1fe` records, jobs, engine results `BIT-EXACT`; health (no late job, overflow, `s1fe` late candidate); then the TDOAs of every job against `gs_det_tdoa.xcorr_tdoa` on the same window, for jobs whose Python closure is within `mb_closure_tol_s`. `core_check.py prepare` also writes processor jobs (an MB retry with half the window per MB? event, one flat-band SW job) to exercise that path.

### 4.4 `soc/` — gsl_mm
```bash
cd ../soc
make            # every core/ recording + the overflow test -> gsl_mm: PASSED
```

---

## 5. All `make` targets

| Folder | Target | What it does |
|---|---|---|
| `detect/` | `gen`, `check WAV=…`, `check-all`, `compare` | ROMs; RTL vs model; all cuts; model vs Python |
| `corr/` | `make`, `roms`, `fft`, `FS=48000` | engine test; ROMs; FFT test; weights for 48 kHz |
| `core/` | `make`, `roms`, `prepare`, `sim`, `check`, `FRAME_DIV=1000` | all; ROMs; stimuli; simulate; check; real-time cadence |
| `soc/` | `make`, `build` | all; build only |
| all | `clean` | delete generated files |

## 6. Waveforms

Add `--trace-fst` to the `verilator` line of a Makefile and `$dumpfile("x.fst"); $dumpvars(0, <tb>);` to the testbench, then open the file in GTKWave. Useful signals: `dut.u_eng.state`, `dut.u_eng.u_xspec.pass`, `dut.u_sch.jq_w` / `jq_r`, `dut.u_s1.u_feat.st`.

## 7. Troubleshooting

| Symptom | Fix |
|---|---|
| `verilator: command not found` | Install the tools (section 2) |
| `No module named numpy` / `scipy` | `sudo apt install python3-numpy python3-scipy` |
| `$readmemh: Unable to open …hex` | Run `make` in the folder (`core/` and `soc/` copy the ROMs next to the simulation: `make roms` in `core/`) |
| `s1fe_cfg.vh: No such file` | `make gen` in `detect/` (or `make roms` in `core/`) |
| `core_list.txt not found` (in `soc/`) | Run `make` in `core/` first |
| `s1fe late` ≠ 0 or results missing | `FRAME_DIV` below ~700: `s1fe` cannot keep up |
| `Makefile:NN: *** missing separator` | A Windows editor replaced tabs; restore the Makefile from the repo |
| A check prints `MISMATCH` | Read the lines above it; compare the model and RTL logs (`core_<name>_ev.txt`) |
