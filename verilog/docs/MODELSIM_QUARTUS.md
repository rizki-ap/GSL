# Verifying the Verilog with ModelSim / Questa and Quartus 24.1

This guide runs the existing self-checking testbenches in ModelSim (or its successor Questa), then checks with Quartus Prime 24.1 that the design synthesizes, fits the DE10-Standard FPGA and meets 100 MHz. It needs neither Linux, make nor Verilator: everything runs from a Windows command prompt.

| Step | Tool | What it proves | Time |
|---|---|---|---|
| A. `run_msim.py corr` | ModelSim / Questa | Correlation engine: 9 jobs bit-exact against `corr_model.py`; TDOAs match `gs_det_tdoa.xcorr_tdoa` | ~1 min |
| B. `run_msim.py fft` | ModelSim / Questa | `fft2048`: 5 test vectors bit-exact against `fft2048_model.py` | ~1 min |
| C. `run_msim.py detect` | ModelSim / Questa | Stage 1 (`s1fe`) on 0.3 s of Cipatat shot-01: every event and tail record bit-exact against `s1fe_model.py` | ~3 min |
| D. `run_msim.py core` | ModelSim / Questa | `gsl_core` on 0.3 s of shot-04 (4 events, 7 engine jobs, 2 of them processor jobs): streams, events, jobs, engine results and lag windows bit-exact; TDOAs against Python | ~20–30 min |
| E. `run_msim.py soc` | ModelSim / Questa | `gsl_mm` (CSR, mailbox, replay DMA, processor jobs): same messages as D | ~20–30 min |
| F. `syn_check.tcl` | Quartus 24.1 | Synthesis, fitter and timing for the 5CSXFC6D6F31C6; resources and Fmax | 15–40 min |
| G. Board | Quartus + DE10-Standard | Same results on the FPGA as in simulation | `soc/board/readme.md` |

The times are measured with Icarus Verilog on a 2-core PC. ModelSim / Questa is usually as fast or faster, but the free *Starter* editions slow down on large designs, so D and E may take longer.

---

## 1. Install

### 1.1 Quartus Prime Lite 24.1 with Questa

1. Download **Quartus Prime Lite Edition 24.1** for Windows from the Intel / Altera FPGA download center. In the installer select:
   - Quartus Prime Lite,
   - **Cyclone V** device support,
   - **Questa-Intel FPGA Starter Edition**.
2. **About the name "ModelSim-Altera".** Quartus 24.1 no longer ships ModelSim. Since Quartus 21.1 the bundled simulator is **Questa-Intel FPGA**, ModelSim's successor. It uses the same `vlib` / `vlog` / `vsim` commands, the same GUI and the same `.do` files, so everything in this guide applies to both.
   - An older **ModelSim-Altera** or **ModelSim-Intel FPGA Starter 20.1** you already have also works. It needs no license.
3. **Questa Starter licence (free, required).**
   1. In the Intel FPGA **Self-Service Licensing Center**, request the license "Questa-Intel FPGA Starter Edition". It is tied to your PC's network adapter (NIC ID: run `ipconfig /all` and use the "Physical Address" without dashes).
   2. Save the `.dat` file, for example `C:\flexlm\questa_license.dat`.
   3. Set a Windows environment variable: **Start > "Edit the system environment variables" > Environment Variables > New**, name `LM_LICENSE_FILE`, value `C:\flexlm\questa_license.dat`.
   4. If `LM_LICENSE_FILE` already exists, append the new file with a `;` separator.
4. **Find the simulator folder.** It is the folder that contains `vsim.exe`, inside the Quartus installation. For example:
   - Questa: `C:\intelFPGA_lite\24.1std\questa_fse\win64` (the top folder name depends on where and which version you installed; look for `questa_fse\win64`),
   - ModelSim 20.1: `C:\intelFPGA_lite\20.1\modelsim_ase\win32aloem`.

### 1.2 Python

1. Install **Python 3.9 or newer** from python.org and tick "Add python.exe to PATH".
2. Then, in a command prompt:
   ```bat
   py -m pip install numpy scipy numba
   ```
   `numba` is optional: it makes the Stage-1 model in `detect/` and `core/` about 100× faster.

### 1.3 Check

Open a new command prompt (so it sees the new environment variables):
```bat
"C:\intelFPGA_lite\24.1std\questa_fse\win64\vsim.exe" -version
py -c "import numpy, scipy; print('ok')"
```
Then tell the scripts where the simulator is. Do one of these:
- add that folder to `PATH`,
- set `GSL_VSIM_BIN` (persistent: `setx GSL_VSIM_BIN "C:\intelFPGA_lite\24.1std\questa_fse\win64"`, then open a new prompt),
- pass `--vsim-bin <folder>` on every call.

---

## 2. Run all simulations (A–E)

```bat
cd /d D:\GitHub\GSL\verilog\msim
py run_msim.py all
```

Expected end of the output (times from the Icarus run of the same flow; yours will differ):
```
========================================================================
   corr     PASS     0.8 min
   fft      PASS     0.7 min
   detect   PASS     2.5 min
   core     PASS    21.5 min
   soc      PASS    23.6 min
 ALL PASSED
========================================================================
```

Run one block with, for example, `py run_msim.py corr`. Every test runs the same three steps:

1. **Python writes the stimulus** (and the ROM files) next to the testbench.
2. **ModelSim compiles and runs the testbench** in the block folder: `vlib msim_lib`, `vlog …`, `vsim -c … -do "run -all"`. The testbench writes its results to text files.
3. **Python compares those files bit-exact** with the bit-true model and prints `BIT-EXACT` / `PASS`, or the first differences.

Each run also writes `msim_run.do` in the block folder (`msim_run_fft.do` for the FFT). It repeats step 2 inside the ModelSim GUI (section 4).

### 2.1 What each test prints

**A. corr:** one line per job, then
```
 id  job                            cycles  bit-exact   worst TDOA: FPGA vs repo / FPGA vs truth (us)
  1  SW xcorr, taper, ring wrap      71492  BIT-EXACT     0.00 /   0.36   sh [30, 30, 30, 30, 30, 30]
  ...
  9  MB xcorr, dead channel 2        71128  BIT-EXACT     0.00 /   2.56   sh [27, 0, 28, 0, 28, 0]
ALL CHECKS PASSED
```

**B. fft:** `TEST 1 … TEST 5 -> PASS` from the testbench, then `tb_vec_1.txt … -> BIT-EXACT` from the model.

**C. detect:**
```
shot-01_audio_4ch_cut.wav [0.90 s, 15360 frames, fs 51200]: model 3 events 1 tails, RTL 3 events 1 tails -> BIT-EXACT  ST overrun=0 ...
```

**D. core:** per recording, the streams, `s1fe` records, `evt_sched` jobs and `gcc_engine` results must each say `BIT-EXACT`, and the health line must show `underflow 0, late 0, overflow 0`. A TDOA table against `gs_det_tdoa.xcorr_tdoa` follows, then `gsl_core: PASSED`.

**E. soc:** `PASS  936 log lines identical (same order); x, y streams identical`, then `gsl_mm: PASSED`. It replays the recordings of the last `core` run, so run D first (`all` does).

### 2.2 Other recordings and longer runs

```bat
py run_msim.py detect --wav shot-17_audio_4ch_cut.wav --t0 0.40 --dur 0.30
py run_msim.py core   --wav shot-01_audio_4ch_cut.wav shot-15_audio_4ch_cut.wav --t0 0.85 --dur 0.3
py run_msim.py core --full          :: the Makefile set: shot-01, 04, 15, 17, first 3 s each (hours)
py run_msim.py soc  --full          :: replays them and adds the mailbox-overflow stress test
```

- `--wav` takes a file name in `sound/Cipatat` or any 4-channel WAV path.
- The quick sections are chosen around a shot. Simulation time grows linearly with the length of the section. For scale, Icarus needed 21 minutes for the 0.3 s `core` section (21 million clock cycles, about 1 million cycles per minute).
- `--frame-div 1000` simulates the real-time cadence (1000 clocks per 100 kHz frame). The default 700 is faster and still leaves `s1fe` enough cycles.

### 2.3 Without ModelSim

`--tool icarus` runs the same flow with Icarus Verilog (`iverilog`, free). It is useful to check a change on a PC without Questa. The Verilator `make` flow in `SIMULATION.md` also still works and is about 10× faster.

---

## 3. The same steps by hand (corr as the example)

This is what `run_msim.py corr` does. It is useful to see exactly what happens, or to run inside the ModelSim GUI.

```bat
cd /d D:\GitHub\GSL\verilog\corr
py gen_twiddle2048.py
py gen_rsqrt_rom.py
py gen_corr_rom.py --fs 100000
py corr_check.py prepare
vlib msim_lib
vlog -work msim_lib fft_sdp_ram.v fft_buf_bank.v fft2048_twiddle_rom.v fft2048_bfly.v fft2048.v ^
     xspec_unit.v xspec.v gcc_loader.v peak_search.v gcc_engine.v ..\frontend\cap_ring.v tb_gcc_engine.v
vsim -c msim_lib.tb_gcc_engine -do "run -all; quit -f"
py corr_check.py check
```

The meaning of each step:
- **ROM generators:** write the ROM files that the RTL opens with `$readmemh` (twiddles, rsqrt, XCORR weight banks, taper).
- **`corr_check.py prepare`:** writes 9 synthetic jobs (`cj_jobs.txt`, `cj_ring_<id>.hex`).
- **`vsim`:** the testbench writes `cj_out_<id>.txt`.
- **`corr_check.py check`:** compares them with `corr_model.py`.

For `core`:
- Compile with `+incdir+../detect`, because `s1fe` includes `s1fe_cfg.vh`.
- Run `vsim` with the parameter `-GFRAME_DIV=700` and the plusargs `+stim=… +nframes=… +cfg=core_cfg.txt +hj=… +out=…`.
- The generated `core/msim_run.do` shows the exact command.

---

## 4. Waveforms in the ModelSim GUI

**From the script:** add `--gui`. ModelSim opens with a prepared wave window, runs to the end and stops.
```bat
py run_msim.py corr --gui
```
Look at the waves, then close ModelSim (**File > Quit**); the script then runs the check.

**By hand:**
1. Start ModelSim / Questa.
2. **File > Change Directory**, and pick the block folder (e.g. `verilog\core`).
3. In the Transcript, type `do msim_run.do`. It compiles, loads the testbench with the waves of `msim/wave_<block>.do`, and runs.
4. The run uses the stimulus of the last `run_msim.py` call, so run the script once first.

What the prepared waves show:

| Block | Signals |
|---|---|
| corr | job inputs; sequencer `state` (0 idle, 1 load, 2–3 FFT, 4 xspec, 5–7 IFFT, 8 peak, 9 done); busy flags of loader / FFT / xspec / peak search; `fft_bfp_exp`; `res_valid`, `res_lag`, lag-window writes |
| fft | start / busy / done, buffer select, stage, block exponent |
| detect | input frames; `s1fe` candidates; feature state machine `u_feat/st`; events (`ev_cls` 1 = SW, 2 = MB?) with SNR, crest, rise, onsets; tail records |
| core | replay FIFO level, `x` / `y` streams, events, scheduler and engine busy, jobs (`job_host` = processor job), processor-job handshake, engine state, results |
| soc | Avalon-MM slave (processor reads / writes), Avalon-MM master (replay DMA), mailbox state, core events / results |

**Practical tips:**
- Set the radix with a right-click on a signal > Radix.
- Zoom to the whole run with **Wave > Zoom > Zoom Full** (or press `f` in the wave window).
- To find the first result in `core`: select `res_valid` and use **Edit > Find > Search Forward** for value 1.
- **The GUI keeps every signal (`-voptargs=+acc`), so it is slower than batch mode.** For `core`, use a shorter section for wave inspection, e.g. `--dur 0.15`.

---

## 5. Quartus 24.1: synthesis, fit and timing (F)

The script builds a stand-alone project around the detector. It needs no board, pins or Platform Designer:
- the top level is `gsl_mm`,
- every port except `clk` is a virtual pin,
- `clk` is constrained to 100 MHz,
- the device is the DE10-Standard's 5CSXFC6D6F31C6.

1. Generate the ROM files once: `py run_msim.py core` (or `corr`) does it.
2. Open the **Nios V Command Shell** (Start menu, in the Quartus folder), or a command prompt with Quartus's `bin64` folder on `PATH`.
3. Run:
   ```bat
   cd /d D:\GitHub\GSL\verilog\quartus
   quartus_sh -t syn_check.tcl            :: gsl_mm: synthesis + fitter + timing (15-40 min)
   quartus_sh -t syn_check.tcl gsl_mm map :: synthesis only (a few minutes): does it compile?
   quartus_sh -t syn_check.tcl gsl_core   :: gsl_core without the Avalon wrapper
   ```
   Or in the Quartus GUI: **Tools > Tcl Scripts…**, select `syn_check.tcl`, **Run**.
4. **Open `gsl_syn_gsl_mm.qpf` in Quartus to browse the results:**
   - **Compilation Report > Analysis & Synthesis > Messages:** errors and warnings. Look in particular for "truncated value", "inferred latch", "RAM logic … uninferred" (a ROM / RAM that did not map to M10K).
   - **Fitter > Resource Section > Resource Usage Summary:** ALMs, **M10K blocks** (the estimate is ≈ 420 of 553), DSP blocks.
   - **Timing Analyzer > Slow 1100mV 85C Model > Fmax Summary:** must be ≥ 100 MHz. The setup slack for `clk` must be positive. If it is negative, **Report Timing** on the worst paths shows the module (the `s1fe` multiply-accumulate is the expected candidate).
   - **Tools > Netlist Viewers > RTL Viewer:** the synthesized hierarchy, to check it matches `docs/fpga_blocks.md`.

The script prints the summaries at the end. **Send me the resource summary, the Fmax summary and any critical warning.**

Quartus can also launch Questa from its GUI (**Tools > Run Simulation Tool** with the EDA tool settings). That route is not used here: the testbenches need the Python steps before and after the simulation, which `run_msim.py` does.

## 6. Board (G)

Once A–F pass, follow `soc/board/readme.md`:
1. The Platform Designer system.
2. Compile, and program the FPGA.
3. Build and run the Nios V program.
4. Run `board_check.py`: the board's mailbox log must be identical to the `core` simulation.

---

## 7. Troubleshooting

| Symptom | Fix |
|---|---|
| `'vsim' not found` / `'vlib' not found` | Section 1.3: `--vsim-bin`, `GSL_VSIM_BIN` or `PATH` |
| `Unable to checkout a license` / `Invalid license` (Questa) | `LM_LICENSE_FILE` points to the Starter `.dat`; the NIC ID in the licence matches this PC; open a new prompt after setting it |
| `No module named numpy` / `scipy` | `py -m pip install numpy scipy` |
| `** Error: (vsim-3009) … timescale` | Fixed in this version (every file has `` `timescale 1ns/1ps ``); update the files |
| `$readmemh: Unable to open …hex` | Run through `run_msim.py`, which generates the ROMs and runs in the block folder; by hand, `cd` to the block folder first |
| `s1fe_cfg.vh: No such file` | `py detect\gen_s1fe.py` (or any `run_msim.py core` run), and `+incdir+../detect` when compiling by hand |
| A check prints `MISMATCH` / `DIFFERENT` | Read the first differing lines it prints; keep the block folder's `*_out*`, `core_*_ev.txt` files and send them |
| `ValueError: invalid literal for int() … 'x'` in a check | The RTL produced X (unknown) values, which a 4-state simulator such as ModelSim shows. Run the test with `--gui` and trace the first `x` back; send me the signal |
| Very slow `core` / `soc` | Expected with the Starter edition; use the quick sections, or `--dur 0.15` |
| Quartus: `missing: … hex` | Generate the ROMs first (step 5.1) |
| Quartus: `Can't open file s1fe_cfg.vh` | `detect/s1fe_cfg.vh` is missing: `py detect\gen_s1fe.py`, then copy `s1fe_cfg_100k.vh` to `s1fe_cfg.vh` |

---

## 8. Changes made for ModelSim / Quartus (19 Nov 2026)

The testbenches had only been run in Verilator, which treats unknown values as 0. A 4-state, event-driven simulator (ModelSim, Questa, Icarus) showed two real problems and three compatibility issues:

| File | Change | Why |
|---|---|---|
| `corr/gcc_loader.v` | Ring address `base_r + n_ext` with `n` zero-extended to the ring width | `n[RAW-1:0]` selected a bit beyond `n` (12 bits, ring address 13 bits). It is X in ModelSim, so every lag and peak came out X. Verilator read it as 0, which hid the error; Quartus would also warn. |
| `corr/gcc_engine.v` | `.ld_len(j_len)` instead of `{1'b0, j_len}` | Port width mismatch warning (13 bits into a 12-bit port) |
| `soc/gsl_mm.v`, `gsl_mbox.v`, `gsl_replay_dma.v`, `soc/board/gsl_top.v` | `` `timescale 1ns/1ps `` added | ModelSim stops with error vsim-3009 when some modules have a timescale and others do not |
| `core/tb_gsl_core.v`, `soc/tb_gsl_mm.v` | Processor-job file read into scalars first, then into the 2-D array | Not every simulator can `$fscanf` straight into a 2-D array element |
| `detect/run_s1fe.py`, `soc/soc_check.py` | Option `--sim modelsim` (and `icarus` for `soc`) | So they can drive vsim |
| `core/core_check.py` | `prepare` drops processor jobs that would be requested after the end of the section | The testbench never issues them, so a short section failed with a job / result mismatch (the long Makefile sections were not affected) |

**Added:**
- `msim/run_msim.py` (runner),
- `msim/simtool.py` (vlib / vlog / vsim interface),
- `msim/wave_*.do` (wave setups),
- `quartus/syn_check.tcl` and `quartus/gsl_syn.sdc`,
- this guide.

**Status:**
- After the fixes, the whole quick set (`corr`, `fft`, `detect`, `core`, `soc`) passes in Icarus Verilog, a 4-state event-driven simulator like ModelSim. The `core` logs are byte-identical to Verilator's.
- The script flow was also exercised with a stand-in for `vlib` / `vlog` / `vsim`.
- **The ModelSim / Questa and Quartus runs themselves have not been done here: send me the output of the first run.**
