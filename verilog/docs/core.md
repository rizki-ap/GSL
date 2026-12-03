# core — gsl_core (detection + correlation)

```
replay_src -> timebase -> filt_cond -+-> sw_ring (8192) ------------------------+
                                   +-> filt_hb_dec2 -> det at 50 kHz --------+    |
                                   +-> filt_mb_dec5 -> mb_ring (4096) -------|----+
                                                 evt_sched <-------------+    |
                                    (+ processor jobs)  -> xc_engine <-------+
```

- **Stage 1** is `det_*` (`det.md`, `gs_det_events.py` method `classify`); **Stage 2** is `xc_*` (`xc_engine.md`, `xc_engine`, `gs_det_tdoa.py` method `xcorr`, GCC-PHAT selectable).
- `evt_sched.v` turns events into jobs: one SW job per SW event, one MB job per enabled band per MB? event, plus jobs the processor submits (MB retries). Spec: `../docs/fpga_blocks.md` §3.1.
- **det at 50 kHz (2026-11-30):** `filt_hb_dec2` halves the 100 kHz stream before det (`det_cfg.vh` = `det_cfg_50k.vh`), which halves the det rings (2^13 instead of 2^14 for the same 164 ms) and frees about 130 M10K for the processor system. The correlation engine keeps the 100 kHz SW ring and the 20 kHz MB ring. `gsl_core` doubles every det time (index, differences, rise), so all outputs stay in 100 kHz units (even values: 20 µs resolution for event times and onsets; TDOAs are not affected).
- `core_cmp_python.py`: shots found with the 50 kHz chain vs Python Stage 1 at 100 kHz (and vs the old 100 kHz det).
- **Version:** 2026-11-30.

```
cd verilog/sim
make core                      # Cipatat rec-m16, rec-minimi, rec-ak47-2, rec-ak47-3 (first 3 s) -> gsl_core: PASSED
make core WAVS="x.wav" DUR=0   # any 4-channel recording, resampled to 100 kHz
```

## Files

Files: RTL in `../rtl/`, ROMs in `../rom/`, models and generators in `../model/`, testbenches and check scripts in `../sim/` (one `Makefile` there).

| File | What it is |
|---|---|
| `gsl_core.v` | Top of the detection path |
| `evt_sched.v` | Event ids, jobs from events and from the processor, ring deadlines |
| `core_model.py` | Bit-true model of the whole core: `filt_cond`, `filt_mb_dec5`, `filt_hb_dec2`, `det_model` (50 kHz), scheduler, `xc_model.engine`; default configuration `CFG` |
| `core_cmp_python.py` | 50 kHz Stage-1 chain vs Python Stage 1 (shots, onsets) |
| `core_check.py` | `prepare` (recordings → stimuli, processor jobs, `core_cfg.txt`) and `check` (bit-exact + TDOA vs `gs_det_tdoa.xcorr_tdoa`) |
| `tb_gsl_core.v` | Testbench: plays a recording, submits processor jobs, logs streams and every record |
| `../sim/Makefile` | `make core`, `core-prepare`, `core-sim`, `core-check`, `core-compare` |

## Results (2026-11-16, Verilator, FRAME_DIV 700)

| Recording (100 kHz) | Events (SW / MB?) | Jobs (from the processor) | Bit-exact |
|---|---|---|---|
| Cipatat rec-m16, 2.0 s | 9 (1 / 1) | 5 (2) | streams, events, tails, jobs, results, lag windows |
| rec-minimi, 3.0 s | 25 (5 / 6) | 24 (7) | all |
| rec-ak47-2, 5.5 s | 25 (2 / 11) | 36 (12) | all |
| rec-ak47-3, 3.4 s | 22 (2 / 7) | 24 (8) | all |

No late job, overflow, underflow, result error or `det` late candidate in any run.

**TDOAs against `gs_det_tdoa.xcorr_tdoa`** on the same windows (FPGA lag window refined as on the processor), for jobs whose Python closure is within `mb_closure_tol_s` (50 µs):

| Job | \|FPGA − Python\| median / max | Closure, FPGA vs Python (median) |
|---|---|---|
| SW (10 jobs) | 0.9–2.5 / 4.4 µs | same or smaller |
| MB band A, full and ½ window | 3–6 / 6.3 µs (one 28 µs case) | same |
| MB band B (150–1000 Hz) | 12–28 / 37.5 µs | same or smaller in most cases |

- One ½-window MB job in rec-ak47-2 picked the other of two nearly equal correlation peaks one period apart (−0.92 vs +0.93 ms on one pair); its closure (1.9 ms) flags it, so the processor discards it.
- Band B differs because the FPGA band-passes the tapered window in the frequency domain while the Python code filters the whole recording and then tapers; at 150 Hz the filter's impulse response is as long as the window.
- Many rec-ak47-2 MB? events are not usable blasts (closure of hundreds of µs in Python too); they are excluded above.
