# core — gsl_core (detection + correlation)

```
replay_src -> timebase -> fe_cond -+-> sw_ring (8192) ------------------------+
                                   +-> s1fe (Stage 1: SW / MB? events) --+    |
                                   +-> mb_decim -> mb_ring (4096) -------|----+
                                                 evt_sched <-------------+    |
                                    (+ processor jobs)  -> gcc_engine <-------+
```

- **Stage 1** is `../detect` (`s1fe`, `gs_det_events.py` method `classify`); **Stage 2** is `../corr` (`gcc_engine`, `gs_det_tdoa.py` method `xcorr`, GCC-PHAT selectable).
- `evt_sched.v` turns events into jobs: one SW job per SW event, one MB job per enabled band per MB? event, plus jobs the processor submits (MB retries). Spec: `../docs/fpga_blocks.md` §3.1.
- **Version:** 2026-11-16.

```
make                      # Cipatat shot-01, 04, 15, 17 (first 3 s) -> gsl_core: PASSED
make WAVS="x.wav" DUR=0   # any 4-channel recording, resampled to 100 kHz
```

## Files

| File | What it is |
|---|---|
| `gsl_core.v` | Top of the detection path |
| `evt_sched.v` | Event ids, jobs from events and from the processor, ring deadlines |
| `core_model.py` | Bit-true model of the whole core: `fe_cond`, `mb_decim`, `s1fe_model`, scheduler, `corr_model.engine`; default configuration `CFG` |
| `core_check.py` | `prepare` (recordings → stimuli, processor jobs, `core_cfg.txt`) and `check` (bit-exact + TDOA vs `gs_det_tdoa.xcorr_tdoa`) |
| `tb_gsl_core.v` | Testbench: plays a recording, submits processor jobs, logs streams and every record |
| `Makefile` | `make`, `roms`, `prepare`, `sim`, `check` |

## Results (2026-11-16, Verilator, FRAME_DIV 700)

| Recording (100 kHz) | Events (SW / MB?) | Jobs (from the processor) | Bit-exact |
|---|---|---|---|
| Cipatat shot-01, 2.0 s | 9 (1 / 1) | 5 (2) | streams, events, tails, jobs, results, lag windows |
| shot-04, 3.0 s | 25 (5 / 6) | 24 (7) | all |
| shot-15, 5.5 s | 25 (2 / 11) | 36 (12) | all |
| shot-17, 3.4 s | 22 (2 / 7) | 24 (8) | all |

No late job, overflow, underflow, result error or `s1fe` late candidate in any run.

**TDOAs against `gs_det_tdoa.xcorr_tdoa`** on the same windows (FPGA lag window refined as on the processor), for jobs whose Python closure is within `mb_closure_tol_s` (50 µs):

| Job | \|FPGA − Python\| median / max | Closure, FPGA vs Python (median) |
|---|---|---|
| SW (10 jobs) | 0.9–2.5 / 4.4 µs | same or smaller |
| MB band A, full and ½ window | 3–6 / 6.3 µs (one 28 µs case) | same |
| MB band B (150–1000 Hz) | 12–28 / 37.5 µs | same or smaller in most cases |

- One ½-window MB job in shot-15 picked the other of two nearly equal correlation peaks one period apart (−0.92 vs +0.93 ms on one pair); its closure (1.9 ms) flags it, so the processor discards it.
- Band B differs because the FPGA band-passes the tapered window in the frequency domain while the Python code filters the whole recording and then tapers; at 150 Hz the filter's impulse response is as long as the window.
- Many shot-15 MB? events are not usable blasts (closure of hundreds of µs in Python too); they are excluded above.
