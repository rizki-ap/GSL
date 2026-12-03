# Quartus synthesis check of gsl_core — results (28 Nov 2026)

> **3 Dec 2026, renamed:** this log uses the old folder and module names. Now: `verilog/syn/` (was `quartus/`), `rtl/` for all RTL; `det_top`, `det_stream`, `det_cand`, `det_feat`, `sw_tail` (were `s1fe_top`, `s1_stream`, `s1_cand`, `s1_feat`, `s1_tail`); `filt_cond`, `filt_hb_dec2`, `filt_mb_dec5` (were `fe_cond`, `hb_dec2`, `mb_decim`); `ring_cap`; `xc_engine`, `xc_loader`, `xc_xspec`, `xc_xspec_unit`, `xc_peak` (were `gcc_engine`, `gcc_loader`, `xspec`, `xspec_unit`, `peak_search`); `fft_2048`, `fft_bfly`, `fft_twiddle_rom`; `replay_dma`. `syn_check.tcl` tops: `gsl_mm`, `gsl_core`, `xc_engine`, `det_top`. Revision names (`gsl_syn_<top>…`) are unchanged for `gsl_mm` and `gsl_core`.

Flow: `verilog/quartus/syn_check.tcl gsl_core` (Quartus Prime Lite 24.1std, 5CSXFC6D6F31C6, 100 MHz SDC, 100 kHz build, ports as virtual pins), then `verilog/quartus/timing_paths.tcl` (quartus_sta) for the failing paths.

## Fixes needed to get through synthesis
- `syn_check.tcl`: `VERILOG_CONSTANT_LOOP_LIMIT 70000` (s1_ram zero-fill loop is 2^14 > 5000). `soc/board/create_project.tcl` still lacks it.
- `corr/gcc_loader.v`: `n[RAW-1:0]` selected bit 12 of a 12-bit `n`; now zero-extended (`n_ext`). tb_gcc_engine still bit-exact.

## Result
| | Used | Of |
|---|---:|---:|
| ALMs | 25 722 (61 %) | 41 910 |
| Registers | 31 272 | |
| Block memory bits | 3.79 M (67 %) | 5.66 M |
| M10K | 472 (85 %) | 553 |
| DSP | 31 (28 %) | 112 |
| **Fmax (slow 85 °C)** | **16.9 MHz** (setup slack −49.3 ns, TNS −133 706 ns) | target 100 MHz |

Hold, pulse width: met.

## By block (fitter)
| Block | ALMs | Registers | M10K |
|---|---:|---:|---:|
| s1fe_top total | 19 442 | 26 126 | 293 |
| · s1_stream | 7 163 | 15 271 | 12 |
| · s1_feat | 5 885 | 6 266 | 0 |
| · s1_cand | 4 317 | 3 337 | 0 |
| · s1_tail | 1 087 | 936 | 0 |
| · 9 × s1_ram | ~40 | — | 278 (r_bb 128) |
| gcc_engine | 3 490 | 2 670 | 53 |
| evt_sched | 941 | 1 253 | 3 |
| cap rings (sw + mb) | 0 | 0 | 108 |

## Findings
1. **Timing is the blocker.** s1fe stream needs ≈ 620 cycles per 10 µs frame, i.e. ≥ 62 MHz; at 16.9 MHz the design cannot run.
2. **Uninferred RAMs** (Quartus 276007, asynchronous read): s1_stream `bqrow` (16×310) and `hilrow` (12×620) → ~12.4k flip-flops and wide muxes; s1_feat `explut` (1024×10 ROM in LUTs) and `hist` (256×13, read-modify-write); s1_cand `pk_v`; xspec `wrom`. `bqc`, `apc` are too small for M10K (fine).
3. **M10K at 85 %** before the Platform Designer system (Nios V, on-chip RAM) is added. The s1 rings (RB = 14, 164 ms each) are the main consumer.
4. Warnings checked and harmless: 8 422 × 10230 (hex literals wider than the ROM word, e.g. 3 hex digits into 10 bits; values fit, sims bit-exact); constant overflow at fe_cond.v(62)/mb_decim.v(47) (`-48'sd131072`); latch for loop variable `i` in fe_cond.v(143); `skey` in s1_feat never assigned (scan op 3 is never used — dead code).

## Failing paths
21 273 failing endpoints. Grouped by destination block:

| Destination | Failing endpoints | Worst slack (ns) |
|---|---:|---:|
| s1fe_top (u_s1) | 19 279 (91 %) | −49.3 |
| gcc_engine (u_eng) | 900 | −10.3 |
| evt_sched | 788 | −7.5 |
| fe_cond | 211 | −7.2 |
| mb_decim | 77 | −7.6 |
| sw_ring | 18 | −1.0 |

Worst groups and their cause:

| Slack (ns) | Levels | Path | Cause |
|---:|---:|---|---|
| −49.3 | 76 | s1_cand `lim`, `pk_p` → `selp` | `C_SORT`: 16-entry min-search written as a sequential loop in one state (16 chained compare + select) |
| −30.2 | 44 | s1_feat `sbi` → `mba` | `F_MB2`: 4-entry search + subtractions + clamp, and `explut` lookup + shift, in one state |
| −23.9 | 19 | s1_ram r_hf5 → s1_feat state (`A_G3`) | unregistered M10K output straight into `lin16()` × `clen` and the log path |
| −17.5 | 13 | r_ec → s1_feat `mbon` | same pattern |
| −14.9 | 9 | s1_stream `s` → `acc[63]` (6 345 endpoints) | operand select + multiply + 64-bit accumulate in one cycle |
| −12.2 | 17 | r_h5d → s1_cand | RAM output into logic |
| −10.3 | 14 | xspec_unit multiplier → shift register | multiplier output not registered |
| −6 … −9 | 8–15 | s1_stream `fr_*` → s1_ram write ports | `f16()`/`sf16()` float conversion in s1fe_top between register and RAM |
| −7.6 / −7.2 / −7.5 | 6–8 | mb_decim, fe_cond, evt_sched (`ts_base` → `mp`) | MAC / wide timestamp arithmetic in one cycle |
| −0.1 … −2.9 | 1–8 | fft2048 `stage` → bank addresses, bank → peak_search, loader, bfly | near misses: one register each |

## Plan
1. s1_cand `C_SORT` and the long s1_feat states → iterate or split into several states (per-candidate budget is 30–60k cycles, so extra cycles are free).
2. Register M10K outputs and the f16 conversion.
3. Pipeline the s1_stream MAC (stream budget ≈ 620 of 1000 cycles per frame — check the added latency fits).
4. One register on each gcc_engine / frontend near miss.

Verify each change with the existing bit-exact testbenches.

## Step 1 done (28 Nov 2026) — awaiting a new Quartus run
- `s1_cand.v`: `C_SORT` → `C_SORT` + `C_SRUN` (one pick entry per cycle, npk + 1 cycles per pick); `C_SCANE` split, the pick decision moved to `C_PICK` (from registers, not RAM output).
- `s1_feat.v`: `F_MB2`/`F_MB3` → `F_MB2`, `F_MB2S` (latest preceding SW, one entry per cycle), `F_MB2B`, `F_MB2C`, `F_MB2D`, `F_MB3` (one operation each; `explut` now read through a register, so it can go to M10K); `A_D` → `A_D` + `A_D5`; `A_G3` → `A_G3` (11×12-bit mantissa × `clen`) + `A_G3M` (shift), equal mod 2^64 to `lin16(hfph) * clen`; `R_SORT` → tree + `R_SORT2`; SW-onset threshold `3 * lin16(r_hfph)` precomputed in `F_POST` (`hf3`).
- Cost: about 10 extra cycles per candidate, plus npk + 1 per final pick in s1_cand. Negligible against the 30–60k-cycle budget.
- Verified: `run_s1fe.py` RTL vs bit-true model on all 9 Cipatat development cuts (51.2 kHz, FRAME_DIV 700): BIT-EXACT, 0 late / overrun / trig_lost (shot-17: 281 events). `core` make (gsl_core, 100 kHz, shots 01/04/15/17): PASSED, identical to the baseline run.

## Quartus after step 1 (28 Nov 2026)
Worst setup slack −14.1 ns (Fmax 41.5 MHz, was 16.9), TNS −69 339 ns, 18 237 failing endpoints (s1fe 16 648). ALMs 24 463 (58 %), M10K 473, DSP 29. `pk_v` and `explut` no longer uninferred.

| Slack (ns) | Endpoints | Group |
|---:|---:|---|
| −14.1 / −12.0 / −10.1 / −9.6 | 547 / 1 633 / 1 133 / 838 | s1_ram r_hf5 / r_hf / r_ec / r_lf5 → s1_feat (RAM out → depth mux → ring-select mux in s1fe_top → lin16 → 64-bit add/compare in the same cycle) |
| −9.3 | 5 212 | s1_stream internal (`sq_res` → `sq_v`, the sqrt / magnitude unit) |
| −8.3 … −4.1 | ~4 100 | s1_stream `fr_*` → s1_ram write data (f16 conversion) |
| −6.4 | 353 | s1_feat internal (`sbi` → `sb`, clampb) — was −30 |
| −6.1 | 403 | s1_tail internal |
| −6.0 / −3.2 | 747 | evt_sched (ts_base → mp) |
| −5.6 | 2 037 | s1_cand internal (C_MERGE: `ri1` → `c_ne`) — was −49 |
| −7.4, −4 … 0 | 567 | gcc_engine (xspec_unit multiplier, bank → peak_search, loader) |

Step 2 = register the ring read data (2-cycle read latency in s1_feat and s1_cand scans) and the f16 conversion into the rings.

## Step 2 done (28 Nov 2026) — awaiting a new Quartus run
- `s1fe_top.v`: ring-select mux output `f_rdata` and the s1_cand read data `c_rdata` registered (ring read latency 2). Ring write data `f16()` / `sf16()` registered (`w_hf`, `w_hf5`, `w_lf5`, `w_ec`, `w_bb`): s1_stream sets `fr_*` one cycle before `fr_done`, so the writes are not delayed.
- `s1_feat.v`: read pipeline `sok2` / `sjd2`; early-exit loops (`F_SWON`, `F_MB4`, `R_P2`, `R_P5`) use the 2-cycle data and clear `sok2` on exit; full-window loops (`S_RUN`, `A_D2`, `R_P1`, `R_P3`, `R_P4`) drain in their end state in two phases (`ed`). `rsg * rbb`, `rsg2 * rbb` (rsg ∈ {−1, 0, 1}) → conditional negate (removes the 40×40 multipliers). `hi1 = hi + 1` precomputed for `clampb`.
- `s1_cand.v`: `C_SCAN` / `C_SCANE` on the 2-cycle data (`rd_ok2`, `jd2`, two-phase drain); `C_MERGE` split into `C_MERGE` (choose) + `C_MEMIT` (emit).
- Verified: all 9 Cipatat development cuts BIT-EXACT vs the model (0 late / overrun), core PASSED (shots 01/04/15/17).

## Quartus after step 2 (28 Nov 2026)
Worst setup slack −7.5 ns (Fmax 57.2 MHz; fast corner −0.77 ns), TNS −20 564 ns, 11 625 failing endpoints. ALMs 24 640 (59 %), M10K 473, DSP 23 (the two 40×40 sign multipliers are gone).

| Slack (ns) | Endpoints | Group |
|---:|---:|---|
| −7.5 | 2 697 | s1_stream sqrt unit (`sq_res` → `sq_v`: two 64-bit iterations per cycle) |
| −7.1 | 3 838 | registered ring data `f_rdata` → s1_feat (lin16 / 10·lin16 / slin + compare → state enable) |
| −6.6 | 710 | s1_feat `rch` → `st.R_P1E` (channel select of BB data + abs + compare) |
| −5.2 | 72 | mb_decim (hram → y_data MAC) |
| −5.0 / −2.1 | 680 | evt_sched (`ts_base` → `mp`) |
| −4.7 | 37 | xspec_unit multiplier → shift register |
| −4.5 / −2.7 | 425 | s1_tail (slot select → `sj`, → r_q address) |
| −4.1 | 191 | fe_cond (`c` → hram write data) |
| −4.0 | 89 | `fr_raw` → `w_bb` (sf16) |
| −3.7 | 2 041 | s1_cand `lg_m` → `rw_p` (C_LOG3: loglut + subtract + compare) |
| −2.7 … 0 | ~600 | gcc_engine (ring → loader, bank → peak_search, xspec, fft addresses) |

## Step 3 (fixes 1 + 2) done (28 Nov 2026) — awaiting a new Quartus run
- `s1_stream.v`: the 2-bit/cycle sqrt replaced by two `s1_sqrt` units (new module at the end of the file), 1 bit per cycle (32 cycles), used alternately; `res + bit` done as `res | bit` (they never overlap; checked on 300k random inputs against `math.isqrt`), so one carry chain per cycle. Env sums are order-independent; the two units never finish in the same cycle. Stream cost: about +20 cycles per frame (minimum FRAME_DIV measured 600–610 before, 620–630 after; budget 1000 at 100 MHz, simulations use 700).
- `s1_feat.v`: third read stage — `d16`, `dlin` = lin16, `dx10` = 10·lin16, `dbb`, `dabs`, `drsb`, `dsb2` registered from the ring data; loops use `sok3` / `sjd3`, drains have three phases (`ed` 0, 1, 2), early exits clear `sok2` and `sok3`. Precomputed `w1m1` (R_INIT), `rav9` (R_P5S), `mwm1`; `F_MB4` exit = loud && mrun ≥ mw − 1 (mw ≥ 1).
- Verified: all 9 Cipatat development cuts BIT-EXACT (0 late / overrun at FRAME_DIV 700), core PASSED.

## Quartus after step 3 fixes 1 + 2 (28 Nov 2026)
Worst setup slack −5.55 ns (Fmax 64.3 MHz; fast corner now passes, +0.95 ns), TNS −13 660 ns, 8 468 failing endpoints. ALMs 24 875 (59 %), M10K 473, DSP 23. The sqrt path and the ring-data → s1_feat paths are gone from the list.

| Slack (ns) | Endpoints | Group |
|---:|---:|---|
| −5.55 | 638 | s1_stream biquad MAC: `s` → field select → (u − x2) → 32×32 multiply (2 DSP + logic adder) → 64-bit acc, one cycle (~15.5 ns: operands 6.4, multiply 5.7, acc 3) |
| −5.42 | 87 | mb_decim (hram → multiply → y_data) |
| −4.83 | 3 962 | s1_feat `A_D4` (hist[mb8] 256:1 mux + add + compare → bg / state) |
| −4.55 | 37 | xspec_unit multiplier → shift register |
| −4.20 / −1.74 | 724 | evt_sched (`ts_base` → `mp`) |
| −4.12 | 153 | fe_cond (`acc` → `outv`) |
| −3.48 / −2.16 | 429 | s1_tail |
| −2.99 | 1 834 | s1_cand `C_LOG3` (`lg_m` → `rw_p`) |
| −2.46 | 113 | s1_stream `fr_n` → s1_cand (trigger computed combinationally) |
| −2.41 | 181 | candidate FIFO RAM → s1_feat `F_IDLE` |
| −2.35 … −0.24 | ~290 | gcc_engine (loader, xspec, bank → peak_search, fft) |
| −0.92 | 48 | `fr_raw` → `w_bb` |

The s1_stream MAC is serial per channel (biquad sections, allpass steps); pipelining it without hiding the latency costs about +160–180 cycles per frame (≈ 625 → ≈ 800 of 1000 at 100 MHz). Hiding it needs the 4 channels interleaved through the MAC.

## Step 3 fix 3 + s1_stream interleave done (28 Nov 2026) — awaiting a new Quartus run
Fix 3 (one register stage or one extra state each):
- `mb_decim.v`: RAM data / coefficient, product and final rounding each registered (279 cycles per output, was 263, of 5000).
- `fe_cond.v`: final step split over t = 11..13 (56 + 1 cycles per frame, was 48 + 1).
- `xspec_unit.v`: extra register after the 37×17 XCORR product (S2b), delay line shortened, latency unchanged (7).
- `xspec.v`: per-pair shifts `sh_pre` computed every cycle from `maxor`; S_FLUSH waits one cycle (+1 cycle per XCORR job).
- `gcc_loader.v`: ring data registered (effective latency RL + 1), `len − 1 − n` as a down-counter (+1 cycle per job).
- `peak_search.v`: buffer data registered before the compares (+1 cycle).
- `fft2048.v`: stage-0 input range check on the registered operands.
- `evt_sched.v`: MB entries through a 2-stage x_ts → 20 kHz conversion pipeline (y state and fields captured on arrival, FIFO fill counts entries in flight).
- `s1_tail.v`: `sk + T2`, `sk + T30 − 1` and the cap test kept in registers alongside `sk`.
- `s1_cand.v`: `C_LOG3` split (`C_LOG4`).
- `s1fe_top.v`: candidate trigger registered; `w_bb` sf16 over two stages.
- `s1_feat.v`: FIFO head registered (`F_IDLE` → `F_IDLE2`); `hist[mb8]` read one cycle ahead (`A_D4P`).

s1_stream (option B): the 4 channels of a band / envelope interleaved through one pipelined 32×32 MAC (issue → operands registered → product registered → result); biquad products a1·y1, a2·y2 first, acc starts at 2^28; allpass result = sat30((p + 2^28 − x2·2^29) >>> 29) (exact); working rows W[0..3]; `bqrow` / `hilrow` kept in logic (`ramstyle = "logic"`); four `s1_sqrt` units (one per channel), env sums add every finishing unit. Stream now ≈ 430–450 cycles per frame (was ≈ 625).

Verified: corr (9 jobs) and fft (5 vectors) BIT-EXACT; all 9 Cipatat cuts BIT-EXACT (0 late / overrun at FRAME_DIV 700); core PASSED; soc (gsl_mm, incl. overflow test) PASSED.

## Quartus after fix 3 + s1_stream interleave (28 Nov 2026)
Worst setup slack −3.70 ns (Fmax 73.0 MHz; fast corner +1.27 ns), TNS −13 987 ns, 9 667 failing endpoints. **ALMs 32 547 (78 %, was 24 875)**: s1_stream 15 321 ALMs / 19 162 registers (was 7 340 / 15 281) — the 4 working rows W (2 480 bits, each with several dynamically indexed write sources) plus `bqrow` / `hilrow` still in flip-flops (12 400 bits). M10K 474, DSP 23.

| Slack (ns) | Endpoints | Group |
|---:|---:|---|
| −3.70 | 37 | xspec_unit: Quartus moved the new S2b register into the DSP and turned the x3 → xd delay into an M10K shift register (`s1_sh_rtl_0`), so rnd_sh feeds the RAM directly |
| −3.66 | 3 685 | s1_stream stage 2 → W (field write decode from s2 / k2 / c2) |
| −3.26 | 50 | fe_cond gain step (t = 0: offset + gain multiply + round + saturate → history RAM) |
| −3.14 | 4 112 | s1_feat A_D2 histogram (`mpass` byte select → 256-way bin decode / increment) |
| −2.35 … −0.42 | ~370 | s1_stream `fr_n` → ring write enables / addresses |
| −2.04 / −1.54 | 213 | s1_tail (→ r_q address, → tl_tail) |
| −1.76 | 504 | s1_cand `sq` → `pk_v` RAM address (pk_v now in M10K) |
| −1.43 / −1.24 | 32 | f16 of `fr_hf` → `w_hf`, `bb_a` → `w_bb` |
| −1.23 | 648 | evt_sched release (sp_r → sh → age compare → mp) |
| −0.72 | 7 / 29 | sqrt tag → env sum; peak_search compare |

## Step 4 done (29 Nov 2026) — awaiting a new Quartus run
- `s1_stream.v`: `bqrow` / `hilrow` → MLAB (`ramstyle = "MLAB, no_rw_check"`), registered row read; zeroed after reset by a new `S_CLR` state (16 cycles; a frame arriving meanwhile is held and taken in S_IDLE), so no power-up content is needed. History write enables one-hot per (row, level) decoded in stage 1 (`weA2`, `weB2`). Square-root results registered before the envelope sums.
- `xspec_unit.v`: `AUTO_SHIFT_REGISTER_RECOGNITION OFF` (module attribute).
- `fe_cond.v`: gain on its own multiplier, operands at t = 14, product at t = 15, used at t = 0 (64 + 1 cycles per frame).
- `s1_feat.v`: histogram bin and pass test computed in the third read stage (`hb3`, `hm3`).
- `s1fe_top.v`: ring write enables / addresses registered (writes one cycle after fr_done); `a_now`, `aq` and the candidate trigger follow the registered versions; f16 in two stages (leading one, shift), sf16 in three.
- `s1_cand.v`: pick value read from `pk_v` in a new state `C_LOG0` (register address).
- `s1_tail.v`: read address registered (two-cycle read, up to two reads in flight; their slots are excluded from selection, stepping and launch); run-complete compare one cycle early (`eq2`).
- `evt_sched.v`: release decisions registered (`sw_rel_q`, `mb_rel_q`), one cycle skipped after each release.
- Verified: corr / fft BIT-EXACT; all 9 Cipatat cuts BIT-EXACT (0 late / overrun); core PASSED; gsl_mm PASSED (incl. overflow test).

## Quartus after step 4 (29 Nov 2026)
Worst setup slack −4.35 ns (Fmax 69.7 MHz; fast corners pass, +1.74 / +2.46 ns), TNS −9 173 ns, 6 757 failing endpoints. **ALMs 22 534 (54 %, was 32 547)**, registers 25 805, M10K 469, DSP 24. `bqrow` / `hilrow` went to MLAB (12 400 bits). Remaining: xspec_unit DSP adder + rnd_sh (−4.35), s1_feat histogram (−3.47), ring data → drsb (−2.40), s1_cand C_KIND alive mask (−2.06), r_q → s1_tail (−1.94), s1_stream trackers (−1.63), small rest (−0.6 … −0.05).

## Step 5 done (29 Nov 2026) — awaiting a new Quartus run
- `xspec_unit.v`: XCORR rounding split into add (S4) and shift / clamp (S5); delay line one stage; latency 7 unchanged.
- `s1_feat.v`: `hist` → MLAB with registered read; increments read in the third stage, written one cycle later with the previous write forwarded; A_D4 reads through the same port (`h_q`); new wait state `A_D4W`. BB values from the selected code with one negate each (`dbb`, `dabs`, `drsb`, `dsb2`).
- `s1_cand.v`: alive mask in a new state `C_KIND2` from a registered window length.
- `s1_tail.v`: qdata registered (three reads in flight); launch adds constant-folded.
- `s1_stream.v`: tracker S_TR1 split (`S_TR1B`), `lv == 0` registered.
- `evt_sched.v`: dispatch on a registered head / deadline check (`hd_q`, `hd_ok_q`), skipped after a dispatch, an empty queue or an x/y update.
- `fe_cond.v`: phase·9 and sign registered for the ROM addresses.
- Verified: corr / fft BIT-EXACT; all 9 Cipatat cuts BIT-EXACT; core PASSED; gsl_mm PASSED.

## Quartus after step 5 (29 Nov 2026)
Worst setup slack **−0.44 ns** (slow 85 °C; slow 0 °C −0.12 ns), **Fmax 95.8 MHz**, TNS −18.8 ns, **136 failing endpoints** in two groups. Fast corners pass (+3.4 / +4.2 ns), hold passes. ALMs 21 645 (52 %), registers 22 909, M10K 469 (85 %), DSP 24. `hist`, `bqrow`, `hilrow` in MLAB.

| Slack (ns) | Endpoints | Path |
|---:|---:|---|
| −0.44 | 121 | s1_feat R_P5: `sjd3 − rp0 − ri10` → `rr[rch]` (two subtractions) |
| −0.20 | 15 | s1_stream issue: channel `c` → working-row / field select → (w ± field) → DSP input |

## Step 6 done (29 Nov 2026) — awaiting a new Quartus run
- `s1_feat.v`: `rpi = rp0 + ri10` precomputed in R_P5S; `rr[rch] <= sjd3 − rpi`.
- `s1_stream.v`: one more MAC stage — issue (A) only selects and registers coefficient / fields / input; stage B does w ± field into the multiplier registers; C product; D result. Stage D is 3 cycles after issue, exactly when the channel's next step is issued; band / envelope drains 3 cycles. Stream ≈ 450–470 cycles per frame.
- Verified: all 9 Cipatat cuts BIT-EXACT; core PASSED; gsl_mm PASSED.

Note (29 Nov 2026): the first Quartus run after step 6 was identical to step 5 because the step-6 `s1_stream.v` / `s1_feat.v` had not reached the repo (the write picked up the previous version). Rewritten and checked by checksum against the tested copies; all other RTL files in the repo match the tested versions.

## Quartus after step 6 (29 Nov 2026)
Worst setup slack **−0.18 ns** (slow 85 °C; slow 0 °C −0.21 ns), **Fmax 98.2 MHz**, TNS −0.52 ns, **8 failing endpoints**, all in s1_feat: `ph` → `clen` (A_E: ph + T15, clamp to hi + 1, minus ph − T5, in one cycle) and `AI` → `sb` (A_BEGIN: AI + T10, clamp). Fast corners +3.9 / +4.5 ns. ALMs 21 510 (51 %), registers 23 009, M10K 469, DSP 24.

## Step 7 done (29 Nov 2026) — awaiting a new Quartus run
- `s1_feat.v`: new state `A_BEGIN0` registers AI ± T10 before A_BEGIN; A_E registers ph − T5 and ph + T15, new state `A_E1` clamps and forms clen (both subtractions in parallel with the compare).
- Verified: all 9 Cipatat cuts BIT-EXACT; core PASSED; gsl_mm PASSED. Repo copy checked by checksum after the write.

## DE10-Nano fit check (29 Nov 2026, from the step-6 report; not compiled for that device)
DE10-Nano FPGA: Cyclone V SE 5CSEBA6U23**I7** — 41 509 ALMs, 553 M10K, 112 DSP (same M10K / DSP as the DE10-Standard's 5CSXFC6D6F31C6, 401 fewer ALMs), **speed grade 7** (DE10-Standard: 6), no FPGA-side SDRAM (1 GB DDR3 behind the HPS).
- Resources: gsl_core 21 510 ALMs (≈ 52 %), 469 M10K (85 %), 24 DSP → fits.
- Clock: 98.2 MHz on −6 suggests roughly 80–85 MHz on −7 (estimate, to be confirmed by a compile). The design does not need 100 MHz: stream ≈ 470 cycles per 10 µs frame (≥ 47 MHz), correlation job 71.5k cycles (0.9 ms at 80 MHz, budget 2 ms). Plan for 80 MHz (FRAME_DIV 800).
- System: no room for Nios V code RAM (M10K) and no FPGA SDRAM → use the HPS (as in `claude/cyclonev-hardware-bom.md`): gsl_mm on the HPS lightweight bridge, event data / replay through HPS DDR3 (f2sdram or FPGA-to-HPS bridge). New board top and pin file needed (gsl_top / create_project.tcl are DE10-Standard).

## Quartus after step 7 (29 Nov 2026)
Built from the step-7 sources (repo `s1_feat.v` checksum = tested copy). Worst setup slack **−0.472 ns** (slow 85 °C; slow 0 °C −0.398 ns), **Fmax ≈ 95.5 MHz**, TNS −6.34 ns, **67 failing endpoints**. Fast corners +3.5 / +4.2 ns; hold met. ALMs 21 500 (51 %), registers 23 116, M10K 469 (85 %), DSP 24.
- The step-7 targets are gone: no `ph` → `clen` or `AI` → `sb` path fails.
- New failures are paths that met timing before (placement moved; with M10K at 85 % the fitter's spread is a few tenths of a ns):
  - s1_cand `ri0/ri1` → `mg_p` (−0.47, 17 endpoints): C_MERGE reads `rw_p[k][ri]` through a 24-way mux, compares, and the result (`takeh`, fan-out 41) selects `mg_p`.
  - s1_feat `sbi` → `sb` (−0.45): A_A forms sbi + T3, compares with hi1 and muxes into `sb`.
  - s1_feat `r_ph` / `rec_hf` → `sj` (−0.26): F_POST's 4-way duplicate check gates the `sj` load.

## Step 8 done (29 Nov 2026) — awaiting a new Quartus run
- `s1_cand.v`: new state `C_MERGE0` registers the two head rows and their valid flags; C_MERGE compares registered values (one extra cycle per merged row; the merge runs once per 64-point block).
- `s1_feat.v`: F_POST → F_POST (duplicate check into `pdup`) + `F_POST1` (class, SW-onset setup); A_A → A_A (a_, b_ and `bgt` = b > hi1, registered) + `A_A1` (window load). One extra cycle per candidate and per `at()` call (≈ 30–60k cycles per candidate).
- Verified: all 9 Cipatat cuts BIT-EXACT (incl. shot-17, 1.95 M frames); gsl_core PASSED (shot-01, 04, 15, 17). Repo copies checked by checksum after the write (s1_cand.v e06b4adc…, s1_feat.v 83f384b0…).

## Quartus after step 8 (29 Nov 2026)
Worst setup slack **−0.379 ns** (slow 85 °C; slow 0 °C −0.264 ns), TNS −0.379 ns, **1 failing endpoint** (2 at 0 °C). Fast corners +3.8 / +4.3 ns. ALMs 21 366 (51 %), registers 23 235, M10K 469, DSP 24.
- The three step-7 groups (s1_cand merge, s1_feat `sbi` → `sb`, duplicate check → `sj`) are gone.
- Remaining: s1_feat `sjd3` → `st` (9 levels): the loop-exit equalities `sjd3 == r_ph − T2` / `pk` / `w1m1` / `rp` (F_SWON, F_MB4, R_P2, R_P5) feed the state-register next-state logic (fan-out 13: st.A_D, A_B, A_C, F_MB2, A_E2 …). The next paths after it have +0.02 ns, also `sjd3` → `st`.

## Step 9 done (29 Nov 2026) — awaiting a new Quartus run
- `s1_feat.v`: the four equalities are computed one cycle earlier from `sjd2` into registers (`eq_sw3`, `eq_pk3`, `eq_w13`, `eq_rp3`), aligned with `sjd3`; their bounds are constant while each loop runs (`swlim` = r_ph − T2 set in F_POST1). No extra cycles.
- Verified: all 9 Cipatat cuts BIT-EXACT; gsl_core PASSED. Repo copy checked by checksum (s1_feat.v 0e1bb455…).

## Quartus after step 9 (29 Nov 2026) — 100 MHz met
**All corners pass.** Worst setup slack **+0.393 ns** (slow 85 °C; slow 0 °C +0.203 ns), **Fmax ≈ 104 MHz**, TNS 0, 0 failing endpoints. Hold +0.088 ns (worst corner), fast corners +3.9 / +4.5 ns. ALMs 21 392 (51 %), registers 23 239, M10K 469 (85 %), DSP 24.
- Worst remaining paths (+0.39 … +0.5 ns): s1_stream MAC product → `bo` / `W` (DSP output into the result stage), s1_cand `sq` → `mp`.
- Margin is small (0.4 ns): a fuller design (gsl_mm, board system) may move placement; check gsl_mm next (`quartus_sh -t syn_check.tcl gsl_mm`, `quartus_sta -t timing_paths.tcl gsl_syn_gsl_mm`).
- From 16.9 MHz (28 Nov) to 104 MHz in 9 steps; ALMs 25 722 → 21 392, M10K 472 → 469, DSP 31 → 24; every step bit-exact against the models.

## gsl_mm build (29 Nov 2026, step-9 RTL) — 100 MHz met
`quartus_sh -t syn_check.tcl gsl_mm`: **all corners pass.** Setup +0.327 ns (slow 85 °C; slow 0 °C +0.193 ns, ≈ 103 MHz), hold +0.098 ns, recovery / removal pass. Worst paths: s1_stream MAC product → `W` (as in gsl_core).

| | gsl_core | gsl_mm | Of |
|---|---:|---:|---:|
| ALMs | 21 392 | 21 585 (52 %) | 41 910 |
| Registers | 23 239 | 25 912 | |
| M10K | 469 | **508 (92 %)** | 553 |
| DSP | 24 | 24 | 112 |

M10K by block (gsl_mm): s1fe rings 295 (r_bb 128, r_hf / r_hf5 / r_lf5 / r_ec 32 each, r_lfd 16, small 9, s1_stream 12, cand / FIFO 5); cap rings 108 (SW 72, MB 36); gcc_engine 48 (FFT buffers 40); gsl_mbox 39 (ring 32, lag-window RAM 6); replay_src 7; fe_cond 5; mb_decim 3; evt_sched 3.

**45 M10K left for the Platform Designer system.** The planned Nios V system (`soc/board`) has 128 KB on-chip RAM ≈ 128 M10K, plus JTAG UART / JTAG master FIFOs and CPU caches → does not fit as specified (≈ 95 M10K short). Fits if the program runs from the 64 MB SDRAM with small caches and a small (or no) on-chip RAM; otherwise the s1fe rings must shrink (r_bb 12-bit floats, shorter rings).

## DE10-Nano build option (29 Nov 2026)
`syn_check.tcl` takes the board and clock as arguments (any order): `quartus_sh -t syn_check.tcl gsl_core de10nano [80mhz]`.
- de10std: 5CSXFC6D6F31C6, C6, junction 0..85 °C (as before; revision names unchanged, e.g. gsl_syn_gsl_core).
- de10nano: 5CSEBA6U23I7, I7, junction −40..100 °C (industrial corners); revisions gsl_syn_<top>_nano[_<N>mhz].
- The clock constraint is written per revision to `<rev>.sdc` (gsl_syn.sdc kept for the old revisions).
- New `syn_compare.tcl`: `quartus_sh -t syn_compare.tcl gsl_core [80mhz]` → `output_files/gsl_core_board_compare.txt` (device, ALMs, registers, M10K, DSP, worst setup / hold per corner, Fmax, resources by block).

## gsl_core on DE10-Nano vs DE10-Standard, 100 MHz (29 Nov 2026, step-9 RTL)
| | DE10-Standard 5CSXFC6D6F31C6 (C6, 0..85 °C) | DE10-Nano 5CSEBA6U23I7 (I7, −40..100 °C) |
|---|---|---|
| ALMs | 21 392 / 41 910 (51 %) | 21 365 / 41 910 (51 %) |
| Registers | 23 239 | 23 317 |
| M10K | 469 / 553 (85 %) | 469 / 553 (85 %) |
| DSP | 24 / 112 | 24 / 112 |
| Worst setup slack | +0.203 ns (slow 0 °C) | **−1.507 ns** (slow −40 °C); −0.934 ns at slow 100 °C |
| TNS | 0 | −1 037 ns (−40 °C), 1 144 failing endpoints |
| Fmax | 102.1 MHz | **86.9 MHz** (91.5 MHz at 100 °C) |
| Hold | +0.088 ns | +0.072 ns |

- Resources are the same: both parts have 41 910 ALMs, 553 M10K, 112 DSP (the earlier note "401 fewer ALMs" was wrong).
- The DE10-Nano is ≈ 15 % slower: speed grade 7, and the industrial range adds the −40 °C corner, which is its worst (low-temperature inversion at 1.1 V).
- Failing groups (DE10-Nano, 100 MHz): s1_stream MAC → W (−0.93, 850 endpoints), s1_tail (−0.89), s1_feat rise-time (−0.79), fe_cond MAC (−0.72), s1_cand scan (−0.69), xspec_unit (−0.38), gcc_loader (−0.35), ring data → s1_feat (−0.11). Spread over the whole design: closing 100 MHz on −7 would need another round of pipelining in many blocks.
- The design does not need 100 MHz (stream ≈ 470 cycles per 10 µs frame, correlation 71.5k cycles per job). 80 MHz (12.5 ns) leaves ≈ 1 ns on the DE10-Nano's worst path. Next: `syn_check.tcl gsl_core de10nano 80mhz`, `syn_check.tcl gsl_core 80mhz`, `syn_compare.tcl gsl_core 80mhz`.

## gsl_core at 80 MHz, both boards (30 Nov 2026)
| | DE10-Standard | DE10-Nano |
|---|---|---|
| ALMs / M10K / DSP | 21 312 / 469 / 24 | 21 338 / 469 / 24 |
| Worst setup slack (12.5 ns) | +2.56 ns (slow 85 °C) | **+0.56 ns** (slow −40 °C); +0.84 ns at 100 °C |
| Fmax | 100.6 MHz | 83.7 MHz |
| Hold | +0.049 ns | +0.078 ns |
| Meets 80 MHz | yes | yes |

- DE10-Nano: 80 MHz closes with 0.56 ns margin at its worst corner (−40 °C), all corners pass.
- Running at 80 MHz changes the cycle budgets, not the RTL: stream ≈ 470 of 800 cycles per 10 µs frame (FRAME_DIV 800 at 100 kHz), correlation job 71.5k cycles = 0.89 ms (budget 2 ms). Clock-dependent settings (FRAME_DIV, any cycle-based timeouts) must be set for 80 MHz in the board build.
- Board-level difference to keep in mind for gsl_mm / the processor system: the DE10-Nano has no FPGA-side SDRAM (only the HPS DDR3), so a Nios V there cannot run from SDRAM; with gsl_mm at 508 M10K only 45 M10K remain for its program RAM.

## s1fe at 50 kHz to free M10K (30 Nov 2026) — awaiting Quartus
User decision: Stage-1 detector at 50 kHz (other options declined: 12k rings, smaller mailbox, 12-bit broadband floats).
- New `frontend/hb_dec2.v`: 23-tap half-band ÷2 (Q17, pass 0–15 kHz ±0.0014 dB, stop ≥ 35 kHz ≤ −77 dB), one multiplier, 99 cycles per output; output m centred on input 2m (delay removed), s24 = x << 8 at DC.
- `core/gsl_core.v`: fe_cond → hb_dec2 → s1fe (`s1fe_cfg.vh` = `s1fe_cfg_50k.vh`, rings 2^13 = 164 ms, SLACK 80 ms as before). All s1fe times doubled into 100 kHz units (ev_ts, differences, rise, tails), so evt_sched, gsl_mm, the mailbox format and the processor side are unchanged (times are even: 20 µs steps). SW ring (100 kHz) and MB ring (20 kHz) unchanged.
- Expected M10K: s1fe rings 295 → ≈ 165 (hf/hf5/lf5/ec 32 → 16 each, broadband 128 → 64, quiet 2 → 1), gsl_mm ≈ 508 → ≈ 378, i.e. ≈ 175 free.
- Verification: hb_dec2 RTL = model (random + saturation, Verilator and Icarus); gsl_core PASSED (streams, s1fe records, jobs, engine results bit-exact vs the updated core_model; shots 01/04/15/17); gsl_mm PASSED incl. overflow test.
- Shots vs Python Stage 1 at 100 kHz (`core/cmp_python50.py`): Cipatat 9 cuts — 8/9 same with both the 50 kHz chain and the old 100 kHz s1fe (shot-04: both FPGA versions pair all 5 burst blasts, Python 3 of 5); Cipatat_synth 38 files — 50 kHz 36/38, old 100 kHz 34/38. The two 50 kHz differences also occur at 100 kHz: shot-01 60/10 real (Python's tie-break picks an echo; FPGA nearer the truth) and shot-06 300/40 real (FPGA pairs a later candidate, 3.160 s vs 2.435 s). Onsets vs Python: median 0.04 ms (Cipatat).
- `core/Makefile`, `soc/Makefile` could not be written from here (protected); the edited copies were handed to the user to copy in.

## After s1fe at 50 kHz (30 Nov 2026)
**gsl_mm, DE10-Standard, 100 MHz:** M10K **374 / 553 (68 %, was 508) → 179 free**; ALMs 21 935 (52 %), registers 27 884, DSP 25 (hb_dec2 adds one). Timing: setup +0.084 ns at slow 85 °C but **−0.174 ns at slow 0 °C** (hold met). `timing_paths.tcl` only reports the default (85 °C) corner, so it listed 0 failing paths; its 30 worst paths are all fe_cond: coefficient ROM (M10K, unregistered output) → 18×18 multiply → `acc` (8.7 ns). Same group failed on the DE10-Nano at 100 MHz (−0.72 ns).
**gsl_core, DE10-Nano, 80 MHz:** M10K **335 / 553 (61 %, was 469)**, ALMs 21 849, DSP 25; setup +0.55 ns (slow −40 °C), +1.05 ns (100 °C); hold met.

## Step 10 (30 Nov 2026) — awaiting a new Quartus run
- `frontend/fe_cond.v`: ROM and history read data registered once more before the multiplier (`m_a`, `m_b`); taps accumulated at t = 3..11, round at 12, DC blocker at 13, store at 16 (17 cycles per channel, 68 + 1 per frame; was 65). Same arithmetic.
- Verified: gsl_core PASSED (fe_cond / mb_decim streams, s1fe records, jobs, engine results bit-exact; shots 01/04/15/17). Repo copy checked by checksum (fe_cond.v 04356a7d…).

## gsl_mm after step 10 (30 Nov 2026) — 100 MHz met, 179 M10K free
DE10-Standard, 100 MHz: **all corners pass.** Setup +0.372 ns (slow 85 °C), +0.496 ns (slow 0 °C), ≈ 104 MHz; hold +0.094 ns (worst); recovery / removal pass. M10K **374 / 553 (68 %) → 179 free**, ALMs 21 979 (52 %), registers 27 887, DSP 25.
Compared with the first gsl_mm build (29 Nov, 100 kHz s1fe): M10K 508 → 374, slack +0.33 → +0.37 ns. The fe_cond ROM path is gone from the critical list.
