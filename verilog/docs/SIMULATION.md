# Running the Verilog simulations

How to install the tools and run the self-checking testbenches. Every block is checked bit-exact against a Python model, and the TDOAs against the Python detector (`python/gs_det_tdoa.py`). Everything runs from one folder, `verilog/sim`, with one `Makefile`.

| Target | What it checks | Time |
|---|---|---|
| `make fft` | `fft_2048` (Icarus) against `fft_model.py`: DC, tones, complex input, IFFT round trip | ~1.5 min |
| `make xc` | `xc_engine` on 9 synthetic jobs (both weightings, each band, taper, ring wrap, quiet input, dead channel) | ~10 s |
| `make det WAV=…` | `det_top` (Stage-1 events) against `det_model.py`, every event and tail record | ~3 min per recording |
| `make det-compare` | `det_model.py` events against `gs_det_events.py` (Stage 1) on the development cuts | a few minutes |
| `make core` | `gsl_core` on Cipatat recordings at 100 kHz: streams, events, jobs, results and lag windows bit-exact; TDOAs against `gs_det_tdoa.xcorr_tdoa` | ~3 min per 2 s of audio |
| `make soc` | `gsl_mm`: the same recordings through the replay DMA, registers and mailbox, compared with the `make core` logs; slow-processor overflow test | like `make core` |

---

## Test rule: generator and detector are kept separate

The detector (FPGA RTL, its configuration, `python/det_config.ini`, `python/gs_det_*.py`, the processor software) must work as if it had never seen the generator or the ground truth.

| | May use | Must never use |
|---|---|---|
| **Generator side** (`gs_gen_*.py`, `gen_config.ini`, synthetic jobs in `xc_check.py prepare`) | anything | — |
| **Detector side** (RTL, FPGA configuration, `det_config.ini`, `gs_det_*.py`) | its own configuration, its own code, the signals | `gen_config.ini`, generator constants or libraries, ground truth |
| **Scoring** (`*_check.py check`) | ground truth, to measure errors only | feeding ground truth back into a detector computation |

The FPGA configuration comes from `det_config.ini` (`[detection]` through `model/gen_det.py`, `[tdoa]` windows and bands through `model/core_model.py` and `model/gen_xc_rom.py`).

---

## 1. Software needed

| Software | Purpose |
|---|---|
| Verilator 5 (tested 5.020) | `make xc`, `det`, `core`, `soc` |
| Icarus Verilog 11+ | `make fft`; `det` with `SIM=icarus` |
| GNU make | Runs the steps |
| Python 3.8+ with numpy, scipy | Bit-true models and checks |
| numba | Optional; makes `det_model.py` about 100× faster |
| GTKWave | Optional: waveforms |

## 2. Install

**Ubuntu / Debian:**
```bash
sudo apt update
sudo apt install -y verilator iverilog make python3 python3-numpy python3-scipy gtkwave
pip3 install numba            # optional
```

**Windows:** install WSL (`wsl --install` in an Administrator PowerShell, reboot, open Ubuntu), then the commands above. Your Windows drive is at `/mnt/d/` (for example `/mnt/d/GitHub/GSL`).

**macOS:** `brew install verilator icarus-verilog` and `pip3 install numpy scipy numba`.

Check: `verilator --version`, `python3 -c "import numpy, scipy"`.

## 3. Folder layout

```
GSL/
├── python/              the detector (det_config.ini, gs_det_*.py) and generator
├── sound/Cipatat_ori/   recordings used by make det / core / soc
└── verilog/
    ├── rtl/             all RTL and det_cfg_<fs>.vh
    ├── rom/             coefficient ROMs ($readmemh)
    ├── model/           bit-true models and ROM generators
    ├── sim/             testbenches, check scripts, Makefile   <- run here
    ├── syn/             Quartus scripts
    ├── boards/          board projects (de10_standard, de10_nano)
    └── docs/            specifications, this file
```

The scripts find each other with relative paths (`../rtl`, `../model`, `../rom`, `../../python`, `../../sound/Cipatat_ori`), so keep this layout. The RTL opens its ROMs by file name, so every target first copies `../rom/*.hex` into `sim/`.

---

## 4. Run

```bash
cd GSL/verilog/sim
make roms                  # regenerate rom/*.hex and rtl/det_cfg_<fs>.vh (they are also in the repo)
make fft                   # ALL BIT-EXACT
make xc                    # ALL CHECKS PASSED
make det WAV=../../sound/Cipatat_ori/rec-m16_audio_4ch_cut.wav     # BIT-EXACT
make core                  # Cipatat rec-m16, rec-minimi, rec-ak47-2, rec-ak47-3, first 3 s each -> gsl_core: PASSED
make soc                   # needs make core first -> gsl_mm: PASSED
```

- **`make core`** prints, per recording: streams, `det` records, jobs and engine results `BIT-EXACT`; health (no late job, overflow or `det` late candidate); then the TDOAs of every job against `gs_det_tdoa.xcorr_tdoa` on the same window, for jobs whose Python closure is within `mb_closure_tol_s`. `core_check.py prepare` also writes processor jobs (an MB retry with half the window per MB? event, one flat-band SW job) to exercise that path.
- **Other recordings:** `make core WAVS="my.wav" DUR=0` (any 4-channel recording, resampled to 100 kHz).
- **Real-time cadence:** `FRAME_DIV=1000` (default 700, the fastest `det` keeps up with).

---

## 5. All `make` targets (in `verilog/sim`)

| Target | What it does |
|---|---|
| `roms` | ROMs and `det_cfg_<fs>.vh`; `det_cfg.vh` = the 50 kHz one |
| `fft` | `fft_2048` unit test |
| `xc` | correlation engine test |
| `det`, `det-all`, `det-compare` | `det_top` vs model (one recording / all development cuts); model vs Python Stage 1 |
| `core`, `core-prepare`, `core-sim`, `core-check` | all; stimuli; simulate; check |
| `core-compare` | `gsl_core` events through `detect_shots` vs the Python detector (`core_cmp_python.py`) |
| `soc` | `gsl_mm` vs the core run |
| `all` | `fft xc core soc` |
| `clean` | delete generated files |

## 6. Waveforms

Add `--trace-fst` to the `verilator` line in the `Makefile` and `$dumpfile("x.fst"); $dumpvars(0, <tb>);` to the testbench, then open the file in GTKWave. Useful signals: `dut.u_eng.state`, `dut.u_eng.u_xspec.pass`, `dut.u_sch.jq_w` / `jq_r`, `dut.u_s1.u_feat.st`.

## 7. Troubleshooting

| Symptom | Fix |
|---|---|
| `verilator: command not found` | Install the tools (section 2) |
| `No module named numpy` / `scipy` | `sudo apt install python3-numpy python3-scipy` |
| `$readmemh: Unable to open …hex` | Run the target from `verilog/sim` (it copies `../rom/*.hex` there); `make roms` if `rom/` is empty |
| `det_cfg.vh: No such file` | `make roms` |
| `core_list.txt not found` | Run `make core` before `make soc` |
| `det late` ≠ 0 or results missing | `FRAME_DIV` below ~700: `det` cannot keep up |
| `Makefile:NN: *** missing separator` | A Windows editor replaced tabs; restore the Makefile from the repo |
| A check prints `MISMATCH` | Read the lines above it; compare the model and RTL logs (`core_<name>_ev.txt`) |
