# Detector pipeline: FPGA / processor partition (updated 19 Nov 2026; names 3 Dec 2026)

Functional blocks of the GSL detector, independent of the Python file split. FPGA = continuous, every sample, fixed point. Processor (HPS Cortex-A9 or Nios V/g) = event-driven, floating point.

**Target board: DE10-Standard (Cyclone V SX 5CSXFC6D6F31C6)**, as in `verilog/`. It has 64 MB SDRAM on the FPGA side, so a Nios V has external memory.

**16 Nov 2026:** `verilog/` was reorganised (`frontend/`, `detect/`, `corr/`, `core/`, `soc/`, `docs/`) and the detection path now follows the current Python detector: `det` (Stage 1) feeds `evt_sched`, and the correlation engine has an XCORR mode with the Python bands, windows and taper. `sw_det` / `mb_det` and the masks are gone. Everything is bit-exact against the Python models in simulation, standalone and through `gsl_mm`.

**3 Dec 2026:** `verilog/` reorganised again, board-independent: `rtl/` (all RTL), `rom/`, `model/` (bit-true models), `sim/` (one Makefile), `syn/` (Quartus), `boards/de10_standard/`, `boards/de10_nano/`, `docs/`. Modules renamed by function: `det_*` (was `s1fe_top`, `s1_stream`, `s1_cand`, `s1_feat`), `sw_tail` (was `s1_tail`), `filt_cond` / `filt_hb_dec2` / `filt_mb_dec5` (was `fe_cond` / `hb_dec2` / `mb_decim`), `ring_cap` (was `cap_ring`), `xc_*` (was `gcc_engine`, `gcc_loader`, `xspec`, `xspec_unit`, `peak_search`), `fft_*` (was `fft2048*`), `replay_dma` (was `gsl_replay_dma`). Names below follow the new scheme; folder names in the dated history notes are the old ones.

## FPGA blocks
| Block | Function | Current Python | RTL (`verilog/`) |
|---|---|---|---|
| F1 ADC in, timestamps | ADC interface (4 ch), 64-bit sample counter (optional GNSS-PPS latch) | `wavfile.read`, `channel_map` | `rtl/replay_src`, `timebase` (built); `adc_if` AD7606B @ 100 kHz planned |
| F2 Gain, DC, clip flag | Per-channel calibrated gain, offset, delay trim, DC blocker, overload flag | whole-file peak normalisation, `sw_flat_top` | `rtl/filt_cond` (built); **clip flag missing** |
| F3 Filter bank | Causal IIR bands: broadband 20 Hz–15 kHz, SW 1–4 kHz, MB 150–1000 Hz, tail 50 Hz–4 kHz | `gs_det_events.bandpass` (filtfilt) | `rtl/det_stream` |
| F4 Envelopes, noise floor | Hilbert envelopes, moving sums, streaming noise-floor trackers | `EventFeatures.__init__`, medians | `rtl/det_stream` |
| F5 Trigger, event features, class | Candidate peaks ≥ 10 dB; snr_hf, snr_lf, crest, rise, hf_excess, prominence; SW / MB? / - class; SW and MB onsets; SW tail end | `peak_list`, `EventFeatures.at`, `classify_events`, `onset`, `onset_sustained` | `rtl/det_cand`, `det_feat`, `sw_tail`; in `gsl_core` since 16 Nov |
| F6 Event window capture | Ring buffers; jobs per event | implicit | `ring_cap` (SW 8192 = 82 ms, MB 4096 = 205 ms) + `rtl/evt_sched`: one SW job per SW event, one MB job per band per MB? event, plus processor-submitted jobs (MB retries). **Raw windows are still not delivered to the processor** |
| F7 Correlation engine | 6 pairs, band, windows, lag range; peak lag + lag window | `xcorr_tdoa` | `rtl/xc_engine`: Tukey(0.2) taper in the loader, `xc_xspec` XCORR mode (band weight \|H\|² of the zero-phase Butterworth, per-pair auto shift) or PHAT, lag window ±(L+16). 0.71 ms per job |

## Processor blocks
| Block | Function | Current Python | Notes |
|---|---|---|---|
| P1 SW / MB classifier | Thresholds on the features | `is_sw_like`, `classify_events` | Done in the FPGA (`det_feat`) |
| P2 Shot assembly, deadline | SW train, MB candidates, SW↔MB pairing (30 ms … 1.52 s), direction gate 20°, MB-in-tail 75°, 90 ms min interval, supersonic only, early report | `detect_shots`, `early_report` | Uses the EV / TL mailbox messages |
| P3 Onsets, T_N, peaks | Per-channel onsets, T_N (100 Hz HP, ×8 interp), SW peak + unclipped estimate, MB onset/peak | `refine_channels`, `nwave_duration` | Needs raw windows |
| P4 TDOA refine, checks | Sub-sample peak; MB band choice by closure; MB window retry; onset-guided SW TDOA | `tdoa_one_shot` | Refinement from the lag window (Hann-windowed sinc, 1/16 sample); band choice and retries via processor jobs; onset-guided SW not available (needs per-channel onsets) |
| P5 Directions, uncertainty | Pseudo-inverse × TDOAs, θ, auto σ | `solve_doa`, `direction_sigma_deg` | |
| P6 Range, calibre fit | Drag fit per calibre (40 × 30 grid + NM, float32), category/class, Stage 4 | `fit_range_drag`, `locate_drag` | Nios V/g ≈ 0.17–0.45 s/shot (`claude/niosv-stage3-check.md`); needs the FPU (V/g, not V/m) |
| P7 Fusion, flags, report | SW-cone bearing, friendly < 50 m, beyond 1000 m, bursts, compass frame | end of `locate_drag` | |

## Verification (16 Nov 2026, Verilator)
- **`corr/`:** 9 synthetic jobs (SW / MB, each band, taper on / off, ring wrap, quiet input, dead channel, PHAT): bit-exact; TDOA = `xcorr_tdoa` within one 1/16-sample step.
- **`core/`:** Cipatat shot-01, 04, 15, 17 resampled to 100 kHz (2–5.5 s): streams, 81 events, 10 tails, 89 jobs (29 processor-submitted), results and lag windows bit-exact; no late job or overflow.
- **TDOA vs Python on the same windows** (jobs with Python closure ≤ 50 µs): SW ≤ 4.4 µs, MB band A ≤ 6.3 µs (one 28 µs case), same or smaller closure; MB band B (150–1000 Hz) up to 37.5 µs because the FPGA band-passes the tapered window while Python filters the whole recording, closure same or smaller.
- **`soc/`:** mailbox contents through the replay DMA and CSR identical to `core/`.
- **19 Nov, 4-state check (Icarus, event-driven like ModelSim):** found one real RTL bug: `xc_loader` formed the ring address from `n[RAW-1:0]`, a select beyond the 12-bit `n`. It is X in ModelSim / Questa (every lag and peak X); Verilator read it as 0. Fixed by zero-extending `n`. Also: port width (`ld_len`), missing `` `timescale `` in `soc/` (ModelSim error vsim-3009), testbench `$fscanf` into 2-D arrays. After the fixes `corr`, `fft`, `detect` and `core` logs are byte-identical between Icarus and Verilator.
- **ModelSim / Questa + Quartus 24.1 flow (Windows, no make):** `verilog/msim/run_msim.py all` (corr, fft, detect 0.3 s, core 0.3 s, soc), wave setups `msim/wave_*.do`; `verilog/quartus/syn_check.tcl` (gsl_mm alone, virtual pins, 100 MHz) for resources and Fmax. Guide: `verilog/docs/MODELSIM_QUARTUS.md`. Not yet run in real ModelSim / Quartus.

## Status of `verilog/` against this partition (16 Nov 2026)
Done: estimator (XCORR mode, bands, windows, taper); `det` connected in place of `sw_det` / `mb_det`; mailbox EV / TL messages; processor jobs for MB retries; SW ring long enough for the `det` look-ahead (≥ 48 ms).

Still open:
1. **Onset-guided SW timing** (Python default) needs per-channel SW onsets; the FPGA does shared-window SW xcorr.
2. **Raw windows to the processor.** Required for P3 (T_N, peaks, onsets feed Stage 3 calibre/range).
3. **Lag range.** `maxlag` is 7 bit (≤ 127 samples = 1.27 ms at 100 kHz): fine for PILAR-V (0.356 m → 114) but not for a 0.5 m tetrahedron (≈ 160).
4. **Memory.** Estimate ≈ 420 of 553 M10K for the 100 kHz build, ≈ 95 % with Nios V + 128 KB code RAM. 48 kHz or smaller `det` rings if it does not fit.
5. **Project rules.** `timing_budget.md` §7–§10 still quote v2 measurements (900 rpm, 1500 m, dt_max 5 s); now 600 rpm, 1000 m, deadline 1.52 s, supersonic only.
6. **Sample rate / ADC.** RTL assumes AD7606B 16-bit @ 100 kHz; the IM73A135 study recommended 48 kHz 24-bit. 16-bit dynamic range vs 225 Pa full scale needs checking for 1000 m blasts.
7. **Processor budget.** `timing_budget.md` estimates 67 ms per event; the drag fit is 0.17–0.45 s on Nios V/g. Must be V/g.
8. **Clip flag** is missing.
9. Quartus synthesis and timing closure (`det` multiply-accumulate): run `verilog/quartus/syn_check.tcl`.

## Offline → real-time changes
- Whole-file normalisation → fixed calibrated gain (F2).
- Zero-phase filtering → causal IIR + group-delay correction (F3, P3); in F7 the zero-phase band-pass becomes a \|H\|² weight on the cross-spectrum.
- Whole-file median noise → streaming floor tracker (F4).
- ×16 FFT resampling → local peak interpolation on the lag window (F7, P4).
- JSON between stages → in-memory structs.
- Drop room deconvolution (outdoor only) and the legacy `threshold` detection method.
