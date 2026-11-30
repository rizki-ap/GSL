# GSL detector – Verilog implementation report

30 Nov 2026 · RSR GSL project

## Summary

The FPGA build `gsl_mm` runs the whole GSL detector front half in RTL — signal conditioning, Stage-1 SW/MB event detection and Stage-2 GCC-PHAT/XCORR TDOA — and hands events and lag results to a Nios V processor through a 64 KB Avalon-MM window. On the DE10-Standard (5CSXFC6D6F31C6) it closes timing at 100 MHz in every corner and uses 21,979 ALMs (52 %), 374 of 553 M10K (68 %) and 25 of 112 DSP blocks.

- **Bit-exact:** every block matches its Python bit-true model sample for sample in Verilator and Icarus; the whole core is bit-exact on the Cipatat recordings and on 12/12 rec-m16 synthetic cases.
- **Same shots as the Python detector:** 8/9 Cipatat recordings and 36/38 synthetic cases with the 50 kHz Stage-1 chain (the floating-point reference runs at 100 kHz).
- **Timing:** worst setup slack +0.372 ns (slow 85 °C) and +0.496 ns (slow 0 °C), hold +0.094 ns, at a 10 ns clock. The design needs about 36 MHz, so 80 MHz on the DE10-Nano also works.
- **Memory headroom:** moving Stage 1 to 50 kHz freed 134 M10K; 179 M10K remain for Nios V code and data.
- **Processor:** Nios V/g in Platform Designer. The HPS is unused; it could take over with no RTL change.

## Architecture

The 100 kHz conditioned stream from `fe_cond` splits three ways. The SW ring keeps it at 100 kHz, `hb_dec2` halves it to 50 kHz for Stage 1, and `mb_decim` cuts it to 20 kHz for the MB ring. Stage-1 events become correlation jobs that read their windows back from the two rings.

![gsl_core inside gsl_mm: block diagram](img/impl_architecture.png)

*From verilog/core/gsl_core.v and soc/gsl_mm.v.*

The highlighted blocks are the 50 kHz Stage-1 path, added on 30 Nov to free M10K. Stage-1 times are doubled back into 100 kHz units inside `gsl_core`, so the scheduler, mailbox format and software did not change.

Repository layout (`verilog/`):

| Folder      | Contents                                                                                                                         |
| ----------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `frontend/` | `replay_src`, `timebase`, `fe_cond`, `cap_ring`, `mb_decim`, `hb_dec2`                                                           |
| `detect/`   | `s1fe_top`, `s1_stream`, `s1_cand`, `s1_feat`, `s1_tail`, `s1fe_model.py`, `gen_s1fe.py`, rate configs                           |
| `corr/`     | `gcc_engine`, `gcc_loader`, `fft2048` (+ butterfly, twiddle ROM, buffers), `xspec`, `xspec_unit`, `peak_search`, `corr_model.py` |
| `core/`     | `gsl_core`, `evt_sched`, `core_model.py`, `core_check.py`, `cmp_python50.py`, ROM hex files                                      |
| `soc/`      | `gsl_mm`, `gsl_mbox`, `gsl_replay_dma`, `c1_interface.md`, `gsl_mm_hw.tcl`, `board/` (Nios V system, `main.c`, scripts)          |
| `quartus/`  | `syn_check.tcl`, `syn_compare.tcl`, `timing_paths.tcl`                                                                           |
| `docs/`     | Design notes                                                                                                                     |

## Python model it is based on

The RTL implements Stage 1 and Stage 2 of the floating-point Python detector, through a layer of bit-true Python models that the testbenches compare against word for word.

| Layer              | File                               | What it is                                                                                                                          |
| ------------------ | ---------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| Reference detector | `python/gs_det_events.py`          | Stage 1: `classify` / `detect_shots` — band envelopes, noise trackers, candidate peaks, SW/MB classification, SW-on and MB-on times |
| Reference detector | `python/gs_det_tdoa.py`            | Stage 2: `xcorr_tdoa` — windowed GCC-PHAT or band-weighted XCORR per mic pair, peak lag and side lobe                               |
| Parameters         | `python/det_config.ini`            | Thresholds, bands, window lengths, max lags; `[tdoa]` values become the CSR reset values                                            |
| Bit-true model     | `verilog/detect/s1fe_model.py`     | Integer Stage 1, rate-specific constants from `gen_s1fe.py` (50k, 100k, 48k, 51.2k)                                                 |
| Bit-true model     | `verilog/corr/corr_model.py`       | Integer FFT2048 with block floating point, cross-spectrum, peak search                                                              |
| Bit-true model     | `verilog/core/core_model.py`       | Whole core: `fe_cond_model`, `mb_decim`, `hb_dec2_model`, `S1FE(50000)`, `s1_to_x`, scheduler, engine                               |
| Equivalence check  | `cmp_python.py`, `cmp_python50.py` | Runs `detect_shots` with the event list replaced by the FPGA model; compares class and SW/MB times within 2 ms                      |

Changes made to the reference so that it can run in real time on a stream:

- Causal IIR filters and biquads instead of zero-phase filtering.
- Streaming noise floors (decimated trackers) instead of whole-record percentiles.
- Fixed-length rings: each candidate is evaluated within a 164 ms history and an 80 ms slack.
- |H|² band weighting and a local peak interpolation in the correlator instead of full-length upsampling.

Work split (FPGA / processor partition, F = FPGA block, P = processor block):

- **FPGA, F1–F7:** conditioning, ring capture, Stage-1 features and classification, tail tracking, job scheduling, GCC/XCORR, peak search.
- **Processor, P1–P7:** P1 (SW/MB classifier) has moved into `s1_feat`. P2–P7 stay in software: shot assembly and SW↔MB pairing, onsets and T\_N, sub-sample TDOA refinement from the lag window, directions, range and calibre drag fit (needs the Nios V/g FPU), fusion and reporting.

## Module reference

Every module runs on one clock `clk` with an active-low asynchronous reset `rst_n`. Sample buses pack channels `{ch0, ch1, ch2, ch3}` with ch0 in the top bits. A frame is one 4-channel sample at 100 kHz, every `FRAME_DIV` = 1000 clocks at 100 MHz.

### frontend/

| Module       | Inputs                                                                                                                                                  | Outputs                                                                                      | Function                                                                                                                                                       |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `replay_src` | `run`, `src_sel` (1 replay, 0 ADC), `rp_wr_en`, `rp_wr_data[63:0]`, `adc_valid`, `adc_data[63:0]`                                                       | `src_valid`, `src_data[63:0]` (4 × s16), `frame_tick`, `rp_level`, `rp_full`, `rp_underflow` | Source select. In replay mode it pops one frame from a 1024-deep FIFO every `FRAME_DIV` clocks, so recorded data plays at exactly the live sample rate         |
| `timebase`   | `src_valid`, `ts_clear`                                                                                                                                 | `src_ts[63:0]`, `ts64`                                                                       | 64-bit sample counter; every sample carries its index as timestamp                                                                                             |
| `fe_cond`    | `src_valid`, `src_data`, `src_ts`, `cfg_gain[63:0]` (4 × Q2.14), `cfg_offset[63:0]` (4 × s16), `cfg_dtrim[35:0]` (4 × s9, 1/128 sample), `cfg_dcblk_en` | `x_valid`, `x_data[71:0]` (4 × s18), `x_ts[63:0]`                                            | Per-channel offset, gain, fractional-delay trim (9-tap FIR from `fe_fdelay.hex`) and DC blocker. One shared multiplier, 17 cycles per channel                  |
| `cap_ring`   | `we`, `waddr`, `wdata`, `raddr`                                                                                                                         | `rdata` (registered)                                                                         | Simple dual-port RAM ring. Used for the SW ring (8192 × 72, 82 ms at 100 kHz) and the MB ring (4096 × 72, 205 ms at 20 kHz)                                    |
| `mb_decim`   | `x_valid`, `x_data[71:0]`, `x_ts`                                                                                                                       | `y_valid`, `y_data[71:0]`, `y_ts`, `y_idx[31:0]`                                             | 63-tap FIR and ÷5 decimator, 100 → 20 kHz, for the MB correlation ring                                                                                         |
| `hb_dec2`    | `x_valid`, `x_data[71:0]`                                                                                                                               | `z_valid`, `z_data[95:0]` (4 × s24)                                                          | 23-tap half-band and ÷2, 100 → 50 kHz, feeding Stage 1. Output m is centred on input 2m, so the delay is already removed. One multiplier, 99 cycles per output |

### detect/ (Stage 1, `s1fe_top`)

`s1fe_top` takes `x_valid`, `x_data[95:0]` (4 × s24 at 50 kHz) and emits event records (`ev_*`), tail records (`tl_*`) and health counters (`cf_ovf_cnt`, `tl_drop_cnt`, `cand_trig_lost`, `late_cnt`). Inside it, streams are written into rings, candidates are queued in a FIFO, and features are read back from the rings:

| Module      | Inputs                                                                                      | Outputs                                                                                                                                                                                                                                                                              | Function                                                                                                                                                                 |
| ----------- | ------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `s1_stream` | `x_valid`, `x_data[95:0]`                                                                   | per frame `fr_done`, `fr_n`, bands `fr_hf`, `fr_hf5`, `fr_lf5`, `fr_ec`, `fr_bb` (4 × F16 each), `fr_raw[123:0]`, noise trackers `fr_nt0..3`, quiet flag `fr_q`                                                                                                                      | Causal biquad filter bank (broadband, SW 1–4 kHz, MB 150–1000 Hz, tail), envelopes as 16-bit log-floats, moving sums, streaming noise floors. About 470 cycles per frame |
| `s1_cand`   | `trig`, `trig_t`, trackers `nt_hf5`, `nt_lf5`, `nt_ec`, ring data `rd_data[15:0]`           | `rd_addr`, `rd_kind`, candidate `c_valid`, `c_idx`, `c_kind` (hf / lf), `c_nh`, `c_nl`, `c_ne`, `busy`, `trig_lost`                                                                                                                                                                  | Scans the decimated HF5/LF5 rings in blocks, merges the two peak lists in time order, keeps peaks ≥ 10 dB over the noise floor                                           |
| `s1_feat`   | `a_now`, candidate FIFO (`cf_empty`, `cf_idx`, `cf_kind`, `cf_n*`), ring data `rdata[63:0]` | `cf_pop`, `rsel`, `raddr`; event `ev_valid`, `ev_idx`, `ev_kind`, `ev_idx_hf`, `ev_idx_lf`, `ev_snr_h`, `ev_snr_l`, `ev_crest`, `ev_rise`, `ev_hfx`, `ev_prom`, `ev_cls` (0 -, 1 SW, 2 MB?), `ev_sw_on`, `ev_mb_pk`, `ev_mb_on`, `ev_nrec`, `ev_stop`; `tl_go`, `tl_idx`, `late_cnt` | Feature sequencer: SNRs, crest, rise time, HF excess, prominence, SW/MB classification, sustained SW onset and MB peak/onset search. Starts a tail tracker for each SW   |
| `s1_tail`   | `go`, `go_idx`, quiet ring (`aq`, `aq_ok`, `qdata`)                                         | `qaddr`, `tl_valid`, `tl_idx`, `tl_tail`, `tl_cap` (2 s limit), `drop_cnt`                                                                                                                                                                                                           | Follows the quiet flag after each SW and reports where its echo tail ends; up to 4 trackers                                                                              |

### core/

| Module      | Inputs                                                                                                                                                                                                                                                                                | Outputs                                                                                                                                                                           | Function                                                                                                                                                                                                          |
| ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `evt_sched` | stream timestamps `x_ts`, `y_ts`, `y_idx`; event `ev_valid`, `ev_cls`, `ev_sw_on`, `ev_mb_on`; processor job `hj_req`, `hj_type`, `hj_band`, `hj_tag`, `hj_start`, `hj_len`, `hj_maxlag`, `hj_tstep`; window config `cfg_sw_*`, `cfg_mb_*`, `cfg_job_en`, `cfg_mb_bands`, `cfg_lwext` | `ev_id`, `hj_ack`, job `job_valid`, `job_type`, `job_band`, `job_host`, `job_id`, `job_start`, `job_len`, `job_maxlag`, `job_tstep`, `job_lwext`; `late_*`, `late_cnt`, `ovf_cnt` | Turns each SW event into one SW job and each MB? event into one job per enabled MB band. Waits until the whole window is in its ring, then dispatches. Drops a job as LATE if the ring has already overwritten it |
| `gsl_core`  | `run`, `src_sel`, replay FIFO write, ADC samples, all 31 configuration values, processor job                                                                                                                                                                                          | conditioned streams, `ev_*` (with `ev_ts` in 100 kHz units), `tl_*`, `job_*`, `late_*`, `res_*`, lag window `lw_*`, `busy`, s1fe health counters                                  | Top of the detector: wires everything below together. Converts the 50 kHz Stage-1 times to 100 kHz units (×2)                                                                                                     |

### corr/ (Stage 2, `gcc_engine`)

`gcc_engine` takes one job (`job_type`, `job_band`, `job_host`, `job_id`, `job_start`, `job_len` 1–2048, `job_maxlag`, `job_lwext`, `job_tstep`) plus `cfg_mode` (PHAT / XCORR) and band limits. It reads its window from the SW or MB ring and returns `res_lag[47:0]` (6 pairs × s8), `res_pk[107:0]`, `res_side[107:0]`, exponents `res_exp_z`, `res_exp_r`, shifts `res_sh` and the lag window `lw_we`, `lw_idx`, `lw_data`. About 71.5k cycles per job.

| Module                         | Inputs                                                                                                         | Outputs                                                                           | Function                                                                                                                                                                  |
| ------------------------------ | -------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `gcc_loader`                   | `ld_start`, `ld_base`, `ld_len`, `ld_tstep`, `ring_rdata[71:0]`                                                | `ring_raddr`, `z_we`, `z_waddr` (bit-reversed), `z0_wdata`, `z1_wdata`            | Reads the window, applies the Tukey(0.2) taper, packs 4 real channels into 2 complex buffers                                                                              |
| `fft2048`                      | `fft_start`, `fft_inverse`, `fft_buf_sel`, buffer read data                                                    | buffer read/write ports, `fft_busy`, `fft_done`, `fft_bfp_exp`, `fft_err`         | In-place radix-2 FFT/IFFT, 2048 points, block floating point. Sub-blocks `fft2048_bfly` (butterfly, 4 DSP multiplies) and `fft2048_twiddle_rom`                           |
| `fft_buf_bank` / `fft_sdp_ram` | engine and client ports per buffer                                                                             | read data, `cl_conflict`                                                          | Five 2048 × 36 complex buffers shared between the FFT and its clients                                                                                                     |
| `xspec` (+ `xspec_unit`)       | `xp_start`, `cfg_band_lo`, `cfg_band_hi`, `cfg_floor`, `cfg_mode`, `cfg_wbank`, `z0_exp`, `z1_exp`, Z0/Z1 data | `w_we[2:0]`, `w_waddr`, `w_wdata`, `xp_sh`, `xp_busy`, `xp_done`                  | Unpacks the 4 channel spectra, forms the 6 pair cross-spectra, applies PHAT (1/√ with `rsqrt1024.hex`) or the XCORR band weight (`xcw_100k.hex`) with per-pair auto shift |
| `peak_search`                  | `ps_start`, `ps_maxlag` L, `ps_lwext` E, W0–W2 data                                                            | `w_raddr`, `pk_lag`, `pk_val`, `pk_side`, lag window `lw_we`, `lw_idx`, `lw_data` | Finds the peak lag within ±L for each pair, the largest off-peak side lobe, and exports the ±(L+E) correlation samples for refinement in software                         |

### soc/

| Module           | Inputs                                                                                                                                                                | Outputs                                                                                    | Function                                                                                                                                          |
| ---------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `gsl_mm`         | Avalon-MM slave `avs_address[13:0]`, `avs_read`, `avs_write`, `avs_writedata`; master `avm_waitrequest`, `avm_readdata`, `avm_readdatavalid`; `adc_valid`, `adc_data` | `avs_readdata`, `avs_readdatavalid` (fixed latency 2), `avm_address`, `avm_read`, `irq`    | Processor wrapper: CSRs, configuration registers, mailbox, replay DMA around `gsl_core`                                                           |
| `gsl_mbox`       | message sources `ev_*`, `tl_*`, `job_*`, `late_*`, `res_*`, `lw_*`; `rd_addr`, `rd_ptr`, `clr`                                                                        | `rd_data`, `wr_ptr`, `level`, `drop_cnt`, `drop_sticky`                                    | Serialises every message into an 8192 × 32 ring with a type/length header. Buffers each lag window in `lwram` until its RES header can be written |
| `gsl_replay_dma` | `enable`, `loop`, `base`, `nframes`, `fifo_level`, Avalon read data                                                                                                   | `avm_address`, `avm_read`, `fifo_we`, `fifo_wdata[63:0]`, `pos`, `loops`, `done`, `primed` | Streams a recording from SDRAM into the replay FIFO, optionally looping                                                                           |

## System integration: core, gsl\_mm, Nios V and HPS

`gsl_core` has no bus and no notion of which processor sits above it; `gsl_mm` adds a single Avalon-MM slave (registers and mailbox), an Avalon-MM read master (replay) and one level interrupt. Any Avalon host can drive it, so the Nios V and HPS options differ only in Platform Designer wiring. The full spec is `verilog/soc/c1_interface.md`.

### Register map (byte offsets in the 64 KB slave window)

| Offset                | Name                                                                           | Access       | Content                                                                                                                                                                                   |
| --------------------- | ------------------------------------------------------------------------------ | ------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0x000                 | `ID`                                                                           | RO           | 0x47534C32 ("GSL2")                                                                                                                                                                       |
| 0x004                 | `VERSION`                                                                      | RO           | Build date, BCD 0xYYYYMMDD                                                                                                                                                                |
| 0x008                 | `CTRL`                                                                         | RW           | \[0\] run, \[1\] src\_sel (1 replay), \[2\] soft reset (self-clearing), \[3\] irq\_en, \[4\] replay\_loop                                                                                 |
| 0x00C                 | `STATUS`                                                                       | RO / W1C     | \[0\] replay underflow, \[1\] s1fe late candidate, \[2\] candidate FIFO overflow, \[3\] mailbox drop, \[4\] result error, \[5\] core busy, \[6\] replay done, \[7\] processor job pending |
| 0x010 / 0x014         | `TS_LO` / `TS_HI`                                                              | RO           | Current sample index (reading LO latches HI)                                                                                                                                              |
| 0x018 – 0x02C         | `LATE_CNT`, `OVF_CNT`, `MBOX_DROP_CNT`, `EVENT_CNT`, `RESULT_CNT`, `S1_STATUS` | RO           | Health and activity counters                                                                                                                                                              |
| 0x030 / 0x034 / 0x038 | `MBOX_WR` / `MBOX_RD` / `MBOX_LEVEL`                                           | RO / RW / RO | Mailbox write pointer, read pointer (software writes it after each message), words waiting                                                                                                |
| 0x040 – 0x050         | `RP_BASE`, `RP_NFRAMES`, `RP_POS`, `RP_LOOPS`, `RP_LEVEL`                      | RW / RO      | Replay recording address and length in SDRAM, progress                                                                                                                                    |
| 0x060 – 0x06C         | `HJ_CTRL`, `HJ_START`, `HJ_LEN`, `HJ_TSTEP`                                    | RW           | Processor-submitted correlation job (e.g. an MB retry on another window or band)                                                                                                          |
| 0x100 – 0x178         | 31 configuration values                                                        | RW           | Front-end gain, offset, delay trim, DC blocker; PHAT/XCORR mode; job enables; SW and MB window, max lag and taper; lag window extension; band limits                                      |
| 0x8000 – 0xFFFF       | Mailbox                                                                        | RO           | 8192 × 32-bit message ring                                                                                                                                                                |

### Mailbox messages

Each message starts with a header word holding type, length and id.

| Type | Message | Words             | Content                                                                                                                                                          |
| ---- | ------- | ----------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1    | EV      | 16                | One Stage-1 event: timestamp, class, SNRs, crest, rise, HF excess, prominence, SW-on, MB peak and onset                                                          |
| 2    | TL      | 5                 | SW echo-tail end relative to the SW, 2 s cap flag                                                                                                                |
| 3    | JOB     | 2                 | A job was dispatched: type, host flag, band, ring start                                                                                                          |
| 4    | LATE    | 2                 | A job was dropped because its window had left the ring                                                                                                           |
| 5    | RES     | 19 + 6·(2(L+E)+1) | Peak lag, peak value and side lobe for the 6 pairs, exponents, shifts and the lag window. 1585 words for an SW job (L = 114, E = 16); 493 for an MB job (L = 23) |

### Nios V board flow (current)

- **Platform Designer system `gsl_sys`:** Nios V/g, 128 KB on-chip RAM, JTAG UART, sysid, LED PIO, SDRAM controller (64 MB) and a JTAG-to-Avalon master.
- **Addresses:** `gsl.s0` at 0x0800\_0000; SDRAM at 0x0C00\_0000; `gsl.m0` (replay DMA) is connected to `sdram.s1`.
- **Software:** `main.c` reads the mailbox and prints EV and RES records (`GSLR` / `GSLL` lines). `gsl_sc.tcl` loads a recording into SDRAM over JTAG and starts replay. `board_check.py` compares the printed records with the bit-true model.
- **Build:** `soc/board/create_project.tcl` builds the Quartus project; `soc/gsl_mm_hw.tcl` is the Platform Designer component.

### HPS option (not used, no RTL change)

- **Slave:** `gsl.s0` on the lightweight HPS-to-FPGA bridge, so the registers appear at 0xFF20\_0000.
- **Master:** `gsl.m0` on an FPGA-to-HPS SDRAM port, so replay reads recordings from HPS DDR3.
- **Interrupt:** `irq` on `f2h_irq0`.
- **Software:** the same register and message code runs on Linux through `mmap` or a UIO driver.
- **Memory:** this frees the Nios V on-chip RAM M10K and gives a faster floating-point processor for the drag fit.

## Implementation results

The current `gsl_mm` build meets 100 MHz in all corners on the DE10-Standard. It leaves 179 M10K free, enough for the Nios V system's 128 KB on-chip RAM plus caches.

### Verification

- **Block level (Verilator and Icarus):**
  - `s1fe` is bit-exact against `s1fe_model.py` at 50 and 100 kHz.
  - `hb_dec2` is bit-exact against `hb_dec2_model`, including saturation.
  - `gcc_engine` is bit-exact on 9 synthetic jobs (SW/MB, each band, taper on and off, ring wrap, quiet input, dead channel, PHAT).
- **Core level:** on Cipatat rec-m16, rec-minimi, rec-ak47-2 and rec-ak47-3 (resampled to 100 kHz), streams, events, tails, jobs, results and lag windows are bit-exact against `core_model.py`, with no late job or overflow. All 12 rec-m16 synthetic distance cases are bit-exact.
- **System level:** the mailbox contents through the CSRs and the replay DMA are identical to the core-level results. A 4-state Icarus run, like ModelSim, found and fixed one X-propagation bug in `gcc_loader`.
- **Against the Python detector (`cmp_python50.py`):**
  - **Cipatat:** the 50 kHz chain finds the same shots on 8/9 recordings. On rec-minimi the FPGA finds all 5 burst blasts; Python finds 3.
  - **Synthetic:** 36/38 cases match, against 34/38 for the old 100 kHz chain. The two misses are the rec-m16 60 m / 10 m tie-break and the rec-steyr 300 m / 40 m pairing, which also miss at 100 kHz.
  - **TDOA:** on the same windows the lag matches `xcorr_tdoa` within one 1/16-sample step.

### Quartus Prime Lite 24.1std, builds

All builds below use `syn_check.tcl` with ports as virtual pins. Fmax = 1 / (clock period − worst setup slack).

| Build                                 | Board, clock           | ALMs   | M10K (of 553) | DSP | Worst setup slack                                             | Fmax      |
| ------------------------------------- | ---------------------- | ------ | ------------- | --- | ------------------------------------------------------------- | --------- |
| `gsl_mm`, Stage 1 at 50 kHz (current) | DE10-Standard, 100 MHz | 21,979 | 374           | 25  | +0.372 ns (slow 85 °C); +0.496 ns (slow 0 °C); hold +0.094 ns | ≈ 104 MHz |
| `gsl_core`, 50 kHz                    | DE10-Nano, 80 MHz      | 21,849 | 335           | 25  | +0.55 ns (slow −40 °C); +1.05 ns (slow 100 °C)                | ≈ 84 MHz  |
| `gsl_mm`, 100 kHz                     | DE10-Standard, 100 MHz | 21,585 | 508           | 24  | +0.327 ns (slow 85 °C)                                        | ≈ 103 MHz |
| `gsl_core`, 100 kHz                   | DE10-Standard, 100 MHz | 21,392 | 469           | 24  | +0.203 ns (slow 0 °C)                                         | 102 MHz   |
| `gsl_core`, 100 kHz                   | DE10-Nano, 100 MHz     | 21,365 | 469           | 24  | −1.507 ns (slow −40 °C), fails                                | 87 MHz    |
| `gsl_core`, 100 kHz                   | DE10-Nano, 80 MHz      | 21,338 | 469           | 24  | +0.56 ns (slow −40 °C)                                        | ≈ 84 MHz  |

### Memory use

![M10K use per block, gsl_mm 50 kHz build](img/impl_m10k_by_block.png)

*Quartus fit report, gsl_mm 50 kHz build, 30 Nov 2026; Nios V RAM from soc/board.*

The two capture rings and the Stage-1 rings take two thirds of the used M10K. The 179 free blocks cover the Nios V 128 KB on-chip RAM with about 50 to spare for caches and JTAG FIFOs.

Required clock: Stage 1 needs about 470 cycles per 20 µs frame (≥ 24 MHz). The correlator needs 71.5k cycles per job, which is ≥ 36 MHz for a 2 ms job budget. Both boards therefore have margin at 80 MHz; the DE10-Nano's I7 speed grade is what stops 100 MHz there.

At 100 kHz the registers grew from 23,239 to 25,912 between `gsl_core` and `gsl_mm`, mostly in the mailbox, CSRs and replay DMA. The 41,910 ALMs, 553 M10K and 112 DSP blocks are the same on both boards.

### Timing closure history

![Fmax per timing-closure step](img/impl_fmax_history.png)

*Quartus timing summaries, steps 0–10 (28–30 Nov 2026).*

The big jumps came from registering M10K outputs (steps 1–3) and moving wide arrays into MLAB (steps 4–5). Steps 6–10 split single long cycles in `s1_feat`, `s1_cand` and `fe_cond`. Every step stayed bit-exact against the models.

## Open items

- [ ] Add the `local_prom` feature to `s1_feat` (EV word 15). The Python fix for the failing synthetic rec-m16 cases uses it, and the RTL does not have it yet.
- [ ] Python `detect_shots` tie-break that makes the rec-m16 60 m / 10 m case differ; and the rec-steyr 300 m / 40 m SW↔MB pairing difference.
- [ ] Clip/overload flag in `fe_cond` (partition F2) and the real ADC interface (`adc_if`); replay is the only source today.
- [ ] Raw event windows are not delivered to the processor, so P3 (per-channel onsets, T\_N) cannot run yet.
- [ ] `timing_paths.tcl` reports only the slow 85 °C corner; extend it to all corners (the 0 °C failure before step 10 was missed this way).
- [ ] Build `gsl_mm` for the DE10-Nano at 80 MHz, and the full Platform Designer system with Nios V on the DE10-Standard, to confirm the M10K headroom with the CPU in place.
- [ ] Resolve the merge-conflict marker in `verilog/.gitignore`.
