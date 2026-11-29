# Gunshot Locator — FPGA Block Specification (v3, as built)

- **Target:** DE10-Standard (Cyclone V SX 5CSXFC6D6F31C6), fabric + HPS, or Nios V
- **Companion to:** `timing_budget.md` (budgets) and `SIMULATION.md` (how to run the checks)
- **Status:** every block below is built and bit-exact against its Python model in simulation (Verilator). Nothing has been through Quartus yet. Blocks marked *planned* are Milestone D.
- **Version:** 2026-11-16 (v3). The detection path now follows the current Python detector: Stage 1 = `s1fe` (`gs_det_events.py`, method `classify`), Stage 2 = cross-correlation of the band-passed windows (`gs_det_tdoa.py`, method `xcorr`). v2 (2026-10-11) used the threshold detectors `sw_det` / `mb_det` and GCC-PHAT; those detectors are removed, and PHAT stays as a mode of the engine.

---

## 0. Conventions

| Item | Definition |
|---|---|
| Clock | Single domain `clk_sys` = 100 MHz. All blocks are synchronous to it. |
| Reset | `rst_n`, active-low, asynchronous assert. Omitted from the port tables. |
| Strobes | Every `*_valid` / `*_done` is a 1-cycle pulse. |
| `s16` / `s18` | 16-bit / 18-bit two's complement. Stream samples are s18 with \|x\| < 2^15. |
| `x_ts` | 64-bit 100 kHz sample index, already corrected for `fe_cond` latency. Every time the core outputs is in this base. |
| `y_idx` / `y_ts` | 20 kHz MB-stream index; `y_ts` is the same sample's time in the 100 kHz base (decimator group delay removed). `y_ts = 5·y_idx + const`. |
| Frame | One 4-channel sample every `FRAME_DIV` clocks: 1000 at 100 MHz = 100 kHz. `s1fe` needs about 620 cycles per frame, so the minimum is about 700 (simulation default). |
| Ring word | 72 bit = `{ch0, ch1, ch2, ch3}`, s18 each, ch0 in the top bits. |
| Pair order | (0,1) (0,2) (0,3) (1,2) (1,3) (2,3). Lag > 0: second channel lags. Matches `gs_det_tdoa.py`. |
| Configuration | 31 values on `gsl_core` ports, driven by the CSR in `gsl_mm` (`soc/c1_interface.md`). |

---

## 1. Block overview

```
replay_src -> timebase -> fe_cond -+-> sw_ring (cap_ring, 8192) -----------------------+
 (adc_if, D)                       +-> s1fe (Stage 1: SW / MB? events, tails) -+        |
                                   +-> mb_decim -> mb_ring (cap_ring, 4096) ---|--------+
                                                 evt_sched <-------------------+        |
                                                  (+ processor jobs)  -> gcc_engine <---+
                                                                         (loader + taper, fft2048,
                                                                          xspec XCORR / PHAT, peak_search)
                                     events, tails, jobs, results -> gsl_mbox -> processor
```

| # | Block | Folder | Per-sample / per-job cost (measured in simulation) |
|---|---|---|---|
| 1 | `adc_if` | — | planned (D) |
| 2 | `replay_src` | `frontend/` | 1 pop per frame |
| 3 | `timebase` | `frontend/` | — (PPS planned, D) |
| 4 | `fe_cond` | `frontend/` | 49 cycles per frame; latency 4 samples |
| 5 | `mb_decim` | `frontend/` | 263 cycles per 5 frames; delay 31 samples |
| 6 | `cap_ring` ×2 | `frontend/` | 1 write per frame / per 5 frames |
| 7 | `s1fe` | `detect/` | ~620 cycles per frame; 30–60 k cycles per candidate |
| 8 | `evt_sched` | `core/` | every cycle |
| 9 | `gcc_loader` | `corr/` | 2,053 cycles per job |
| 10 | `fft2048` | `corr/` | 11,321 cycles per transform |
| 11 | `xspec` | `corr/` | 12,334 (XCORR, 2 passes) / 6,167 (PHAT) cycles per job |
| 12 | `peak_search` | `corr/` | 2(L+E)+1 + 2L+1 + 4 cycles: 494 (SW) / 130 (MB) |
| — | `gcc_engine` | `corr/` | 71,492 (SW) / 71,128 (MB) cycles = 0.71 ms per job (XCORR) |
| — | `gsl_core` | `core/` | top of the detection path |
| 13 | `gsl_mbox` | `soc/` | ≤ 2,000 cycles per message |
| 14 | CSR, replay DMA | `soc/` (`gsl_mm`) | — |

---

## 2. Stream-rate blocks

### 2.1 `adc_if` — AD7606B controller *(planned, Milestone D)*

One CONVST per frame, readout ≤ 5 µs, all 4 channels from one conversion. Until then `replay_src` generates the frame cadence and has the ADC pass-through port (`adc_valid`, `adc_data`).

### 2.2 `replay_src`

| Port | Dir | Width | Description |
|---|---|---|---|
| `run` | in | 1 | Enables the frame cadence |
| `src_sel` | in | 1 | 1 = replay FIFO, 0 = ADC pass-through |
| `rp_wr_en`, `rp_wr_data` | in | 1, 64 | Frame writes, `{ch0..ch3}` s16 |
| `rp_level`, `rp_full` | out | 11, 1 | FIFO fill level (1024 frames) |
| `src_valid`, `src_data` | out | 1, 64 | Frame to `fe_cond` |
| `rp_underflow` | out | 1 | Sticky: a tick found the FIFO empty |

### 2.3 `timebase`

64-bit frame index; `src_ts` carries the index of the frame being delivered.

### 2.4 `fe_cond`

Per channel: `a = x + offset` → `g = sat18(round(a·gain, 14))` → 9-tap fractional-delay FIR (Q1.16, 1/128 sample) → DC blocker (corner 1.94 Hz). Latency 4 samples, `x_ts = src_ts − 4`. Convergent rounding. ROM `fe_fdelay.hex`.

### 2.5 `mb_decim`

63-tap linear-phase low-pass (Kaiser β 6, fc 7 kHz; 0.02 dB to 4 kHz, < −71 dB from 16 kHz), every 5th sample → 20 kHz. `y_ts` = filter centre = newest `x_ts` − 31. ROM `decim63.hex`. The MB xcorr bands (300–3000, 150–1000 Hz) are inside its passband.

### 2.6 `cap_ring` (`sw_ring`, `mb_ring`)

72-bit dual-port RAM, 2-cycle read latency. `sw_ring`: 2^SW_RAW words at `x_ts` (default 8192 = 82 ms); `mb_ring`: 4096 words at `y_idx` (205 ms). `s1fe` reports an event ≥ 48 ms after the peak, so the SW ring must hold that plus the job queue: 4096 (41 ms, v2) is too short.

### 2.7 `s1fe` — Stage-1 feature front end (`detect/`)

The Python Stage 1 SW / MB classifier (`gs_det_events.py`, `[detection] method = classify`). Full description: `detect/readme.md`.

| Block | Function | Python it follows |
|---|---|---|
| `s1_stream` | Per frame: 4 band-passes per channel (20–15k, 1–4k, 150–1000, 50–4000 Hz), Hilbert envelopes, moving sums, noise-floor trackers, quiet flag | `bandpass`, `envelope`, `causal_envelope`, medians |
| `s1_cand` | Greedy peak selection on the decimated SW / MB envelopes, ≥ 10 dB | `peak_list` |
| `s1_feat` | Features, class (SW / MB? / -), SW onset, MB peak and onset | `EventFeatures.at`, `classify_events`, `onset`, `onset_sustained` |
| `s1_tail` | SW echo-tail end | `detect_shots` tails |

Input in `gsl_core`: `x << 8` (s24 range). Event indices count x samples from reset; `gsl_core` adds the first sample's `x_ts`.

| Output (per event) | Meaning |
|---|---|
| `ev_ts` | SW-band peak `idx_hf` (event time), `x_ts` base |
| `ev_d_idx`, `ev_d_lf`, `ev_d_swon`, `ev_d_mbpk`, `ev_d_mbon` | candidate index, MB-band peak, SW onset, MB peak, MB onset, relative to `idx_hf` |
| `ev_kind`, `ev_cls`, `ev_nrec`, `ev_stop` | candidate origin (0 SW band, 1 MB band), class (0 '-', 1 SW, 2 MB?), re-centring steps, stopped by the data limit |
| `ev_snr_h`, `ev_snr_l`, `ev_crest`, `ev_hfx`, `ev_prom`, `ev_rise` | features (L units of 2^-10 octave; rise in samples) |
| `tl_ts`, `tl_d_tail`, `tl_cap` | SW echo-tail end |

---

## 3. Event-rate blocks

### 3.1 `evt_sched` (`core/`)

| Port | Dir | Width | Description |
|---|---|---|---|
| `x_valid`, `x_ts`, `y_valid`, `y_ts`, `y_idx` | in | — | Last written ring positions |
| `ev_valid`, `ev_cls`, `ev_sw_on`, `ev_mb_on` | in | — | `s1fe` events (`x_ts` base) |
| `ev_id` | out | 16 | Id of the event valid this cycle |
| `hj_req` / `hj_ack`, `hj_type`, `hj_band`, `hj_tag`, `hj_start`, `hj_len`, `hj_maxlag`, `hj_tstep` | in / out | — | Processor job |
| `cfg_job_en`, `cfg_mb_bands` | in | 2, 2 | SW / MB jobs on; MB band A / B on |
| `cfg_{sw,mb}_{pre,len,maxlag,tstep}`, `cfg_lwext` | in | 12, 12, 7, 24, 5 | Windows (below) |
| `job_*` | out | — | Job to the engine: type, band, host, id, ring start, len, max lag, E, taper step |
| `late_*`, `late_cnt`, `ovf_cnt`, `busy` | out | — | Health |

Behaviour:
- **Event ids:** one per `s1fe` event (every class), in arrival order.
- **Jobs from events** (shared-reference windows, as `gs_det_tdoa.py`):
  - class SW → one SW job: window start `sw_on − sw_pre` (sw_ring address = start mod 8192), weight bank 0.
  - class MB? → one MB job per enabled band (bank 1 = band A, bank 2 = band B): window start = the 20 kHz sample nearest to `mb_on − 5·mb_pre`. The processor keeps the band whose pair TDOAs add up best (smallest worst closure), as the Python code.
- **Jobs from the processor:** type, bank, start time, length, max lag, taper step, 16-bit tag. Used for the MB retries of `gs_det_tdoa.py` (½ and ¼ window when the closure exceeds `mb_closure_tol_s`) or any other window.
- **x_ts → 20 kHz index:** with D = `y_ts`(last) − t, index = `y_last − floor((D + 2)/5)`; floor(v/5) = (v · 52429) >> 18, exact for v < 2^18. A start in the future or more than 1.3 s old is marked bad and reported late.
- **Pending FIFOs** (SW, MB; 4 each): released once the last window sample is in the ring. An MB entry with two bands releases two jobs.
- **Job queue:** 4 entries. **Dispatch deadline:** a job is dropped and reported late if `last − start ≥ ring − 16`.

| Window (det_config `[tdoa]`, 100 kHz, PILAR-V) | pre | len | max lag L | taper step |
|---|---|---|---|---|
| SW (−1.5 / +3 ms) | 150 | 450 | 114 (1.14 ms = 1.1 × 0.356 m / 343 m/s) | 373,657 |
| MB (−5 / +30 ms, 20 kHz) | 100 | 700 | 23 | 240,017 |

**Changes vs v2:** detector records replaced by `s1fe` events; masks removed (the Python code retries with shorter MB windows instead); processor jobs, bands and taper steps added; SW ring 8192.

### 3.2 `gcc_loader`

Ring → Z0 = t·ch0 + j·t·ch1, Z1 = t·ch2 + j·t·ch3 at bit-reversed addresses, zero-padded to 2048. All 4 channels from the same ring address.
- **Taper t(n):** Tukey(0.2), as `xcorr_tdoa`. With p = min(n, len−1−n) and i = (p · tstep) >> 16: t = `taper256[i]`/32768 for i < 256, else 1. `tstep = round(2^24 / (0.1·(len−1)))`; 0 = no taper. y = (x·t + 2^14) >>> 15.
- **2,053 cycles.** One output register stage after the 4 taper multipliers.

### 3.3 `fft2048`

Radix-2 DIT, in place, s18 data and twiddles, block-floating-point. Input bit-reversed, output natural. Input contract \|x\| < 0.5 FS. IFFT via re/im swap. **11,321 cycles per transform.** Interface: `corr/fft2048_readme.md`.

### 3.4 `xspec`

Unpack the 4 channel spectra, form G_ab = X_b·conj(X_a) for the 6 pairs, weight, band mask, pack 2 pairs per IFFT input. `cfg_mode`:

| Mode | Weight | Python |
|---|---|---|
| 1 XCORR (default) | P = G · w[bank][k], w = round(65535·\|H(f_k)\|²) of the zero-phase 4th-order Butterworth band-pass (`sosfiltfilt`); then P >> sh_p, convergent rounding, clamp ±32767 | `xcorr_tdoa` on `bandpass()`ed windows |
| 0 PHAT | 32767 · G / \|G\| (rsqrt ROM), optional floor | `gcc_phat` |

- **Weight banks** (`xcw_<fs>.hex`, `gen_corr_rom.py`): 0 SW 1–8 kHz at 100 kHz; 1 MB band A 300–3000 Hz and 2 MB band B 150–1000 Hz at 20 kHz; 3 flat.
- **Shift per pair (XCORR):** pass A runs the bins without writing and ORs \|P\| per pair; sh_p = max(0, msb − 14); pass B writes. So each pair uses the full s16 range at any signal level. The shifts go out with the result (`res_sh`).
- **Cycles:** 6,167 per pass (1 pass PHAT, 2 passes XCORR).
- **DSP:** PHAT path 4, XCORR path 4 more (2 × 37×17).

### 3.5 `peak_search`

Pass 1 streams lags −(L+E) … L+E to the lag window and takes the per-pair argmax over −L … L (first maximum, as numpy). Pass 2: sidelobe = max \|r\| over −L … L more than 2 lags from the peak. E (`cfg_lwext`, default 16) gives the processor's interpolation its taps near ±L: without it, low-band MB peaks near the edge were biased by up to 35 µs. `lw_idx` is 9 bits.

### 3.6 Processor-side refinement (not in the FPGA)

Sub-sample peak from the lag window: Hann-windowed sinc (±16 taps), 1/16-sample grid, peak searched in −L … L (`corr_model.refine`).

---

## 4. Processor interface (`soc/gsl_mm`)

- **CSR:** 31 configuration registers (`core_cfg.txt` order), control / status / counters, processor-job registers `HJ_*`, s1fe status. Map: `soc/c1_interface.md`.
- **`gsl_mbox`:** 8192-word message ring with IRQ. Messages: EV (16 words), TL (5), JOB (2), LATE (2), RES (19 + 6·(2(L+E)+1)). Whole messages or nothing; drops counted.
- **Replay DMA:** reads a recording from SDRAM into the replay FIFO (loop mode).

---

## 5. Resources (estimate; not synthesised)

| Item | M10K | DSP (18×18 equiv.) | Note |
|---|---|---|---|
| Front end (`replay_src`, `fe_cond`, `mb_decim`) | 14 | 6 | v2 synthesis |
| `sw_ring` 8192 × 72 / `mb_ring` 4096 × 72 | 58 / 29 | 0 | v2: 29 / 29 |
| `s1fe` | ~230 | ~4 | `detect/readme.md` |
| `gcc_engine` (bank, FFT, xspec, peak) | 46 + 7 (weights) + 1 (taper) | 12 + 8 | v2 synthesis + XCORR path + taper |
| `evt_sched` | 0 | 1 | |
| `gsl_mbox` (ring 8192 × 32, lag-window RAM 512 × 108) | 26 + 6 | 0 | |
| **Total** | **~420 / 553 (75 %)** | **~31 / 112** | |

With the Nios V system on top (Nios V/m + 128 KB code RAM ≈ 105 M10K) that is about 95 % of the M10K: the 100 kHz build is memory-bound. Options if it does not fit: run at 48 kHz (`s1fe` 1.2 Mbit, rings halve), shrink the `s1fe` broadband ring, or a 4096-word `sw_ring` with a shorter `s1fe` look-ahead.

---

## 6. Verification (as done, Verilator)

| Level | Where | Method | Result |
|---|---|---|---|
| `fft2048` | `corr/` (`make fft`) | DC, tones, complex, IFFT round trip vs double DFT | bit-exact; SNR 82–101 dB |
| `s1fe` | `detect/` | Cipatat cuts at 51.2 / 100 / 48 kHz, every event and tail record | bit-exact; same shots as Python on 7 of 9 cuts |
| `gcc_engine` | `corr/` (`make`) | 9 synthetic jobs: SW / MB, each weight bank, taper on / off, ring wrap, quiet input, dead channel, PHAT | bit-exact; TDOA = `xcorr_tdoa` within one 1/16-sample step |
| `gsl_core` | `core/` (`make`) | Cipatat rec-m16, rec-minimi, rec-ak47-2, rec-ak47-3 at 100 kHz (2–5.5 s each) with processor jobs | streams, events, jobs, results, lag windows bit-exact; no late job or overflow |
| `gsl_mm` | `soc/` (`make`) | rec-m16 and rec-minimi through the replay DMA, CSR (incl. processor jobs) and mailbox; slow-processor overflow test | mailbox contents identical to `core/`, same order; overflow drops whole messages only |

**TDOA vs Python on the same windows** (`core/`, refined as on the processor): SW and MB band A agree within a few 1/16-sample steps (SW ≤ 4.4 µs, MB band A ≤ 6.3 µs) with the same or smaller closure residual. MB band B (150–1000 Hz) differs by up to ~38 µs: the FPGA band-passes the tapered window in the frequency domain, the Python code filters the whole recording and then tapers; at 150 Hz the filter's impulse response is as long as the window. The FPGA closure is the same or smaller in most cases.

---

## 7. Folder map

| Folder | Contents |
|---|---|
| `frontend/` | `replay_src`, `timebase`, `fe_cond`, `mb_decim`, `cap_ring`; `gen_stream_coef.py` and its ROMs |
| `detect/` | `s1fe`: `s1fe_top`, `s1_stream`, `s1_cand`, `s1_feat`, `s1_tail`; generator, bit-true model, testbench (`readme.md`) |
| `corr/` | `gcc_engine`, `gcc_loader`, `xspec`, `xspec_unit`, `peak_search`, `fft2048` (+ butterfly, twiddle ROM, buffers); ROM generators, `corr_model.py`, engine and FFT testbenches |
| `core/` | `gsl_core`, `evt_sched`; `core_model.py`, `core_check.py`, testbench |
| `soc/` | `gsl_mm`, `gsl_mbox`, `gsl_replay_dma`, Platform Designer component, testbench, `c1_interface.md`; `board/` (DE10-Standard top, project scripts, Nios V program, `board_check.py`) |
| `docs/` | this file, `timing_budget.md`, `SIMULATION.md` |

## 8. Open items

- **Onset-guided SW timing** (`sw_timing = onset_guided`) needs each channel's own SW onset; `s1fe` gives one onset from the summed envelopes. The FPGA does the shared-window SW xcorr; per-channel onsets would need per-channel detection and per-channel window starts in the loader.
- **MB band B ordering** (filter before taper, §6): matching Python exactly needs a time-domain band-pass before windowing (more FFTs per job or filtered rings).
- Quartus synthesis, timing closure (`s1fe` multiply-accumulate, 48-bit priority encoders), memory fit (§5).
- `s1fe` rings and histories are not cleared on soft reset (simulation relies on power-up zeros).
