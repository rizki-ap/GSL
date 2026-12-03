# Processor interface specification (gsl_mm, Nios V)

- **Processor:** Nios V/m (bare-metal C), Quartus Prime Lite 22.1 or newer, DE10-Standard
- **Status:** implemented and verified in simulation (`gsl_mm.v`, `gsl_mbox.v`, `gsl_replay_dma.v`; see `readme.md`)
- **Version:** 2026-11-16 (v2: `s1fe` events, xcorr engine, processor jobs; v1 2026-10-12 carried the `sw_det` / `mb_det` records)

The FPGA side stays processor-neutral (Avalon-MM), so this interface would also work from the HPS lightweight bridge if that is ever wanted.

---

## 1. System (Platform Designer)

```
CLOCK_50 ─ PLL ─┬─ clk_sys 100 MHz ─────────────────────────────────────────┐
                └─ sdram_clk 100 MHz (phase per Terasic DE10-Standard demos)│
                                                                             │
 Nios V/m ──┐                                                                │
 JTAG master┼── Avalon-MM interconnect ──┬── on-chip RAM 128 KB (code, data) │
 (System    │                            ├── JTAG UART (results, logs)       │
  Console)  │                            ├── interval timer (profiling)      │
            │                            ├── sysid                           │
            │                            ├── SDRAM controller ── 64 MB SDRAM │
            │                            └── gsl_mm slave (64 KB window)     │
            │                                                                │
 gsl_mm DMA master ──────────────────────── SDRAM controller (recordings)    │
 gsl_mm IRQ ─────────────────────────────── Nios V                           │
```

| Component | Purpose |
|---|---|
| Nios V/m | Runs the processing software (C2) |
| On-chip RAM 128 KB | Code and data (Nios V/m has no cache, so running from SDRAM would be slow) |
| SDRAM controller, 64 MB | Recordings for replay (8 bytes per frame: 0.8 MB per second at 100 kHz) |
| JTAG-to-Avalon master | System Console loads recordings, reads and writes registers for debug |
| JTAG UART | Result and log output to the host |
| Interval timer | Measures per-event processing time |
| `gsl_mm` | `gsl_core` + registers + result mailbox + replay DMA (this document) |

The concrete system for the DE10-Standard (instance names, connections, base addresses: `gsl_mm` at 0x0800_0000, SDRAM at 0x0C00_0000) is in `board/readme.md`, step 2.

---

## 2. `gsl_mm` — blocks

| Block | Function |
|---|---|
| CSR (in `gsl_mm.v`) | Control, status, counters, the 31 configuration values, replay, mailbox and processor-job registers |
| `gsl_mbox` | Serialises `s1fe` events and tails, job dispatches, late jobs and engine results (with lag windows) into a ring of 32-bit words the processor reads; IRQ while not empty |
| `gsl_replay_dma` | Avalon-MM read master: streams frames from SDRAM into `replay_src`, with loop mode; stops the frame cadence cleanly at the end of a non-looping recording |
| `gsl_core` | `../core/gsl_core.v` (`../docs/fpga_blocks.md`) |

---

## 3. Register map (Avalon-MM slave, 32-bit words, byte offsets)

### 3.1 Control, status, counters, processor jobs (0x000 – 0x0FF)

| Offset | Name | Access | Bits |
|---|---|---|---|
| 0x000 | `ID` | RO | `0x47534C32` ("GSL2") |
| 0x004 | `VERSION` | RO | Build date, BCD `0xYYYYMMDD` |
| 0x008 | `CTRL` | RW | [0] run, [1] src_sel (1 = replay), [2] soft_reset (self-clearing: clears `gsl_core` state, mailbox, counters), [3] irq_en, [4] replay_loop |
| 0x00C | `STATUS` | RO / W1C | [0] rp_underflow (sticky), [1] s1fe late candidate seen (`S1_STATUS.late` ≠ 0), [2] s1fe candidate FIFO overflow seen, [3] mbox_drop (sticky), [4] res_err seen (sticky), [5] core busy, [6] replay_done, [7] processor job pending |
| 0x010 | `TS_LO` | RO | Current sample index (`x_ts`), low word (reading it latches `TS_HI`) |
| 0x014 | `TS_HI` | RO | High word |
| 0x018 | `LATE_CNT` | RO | Jobs dropped as late (`evt_sched`) |
| 0x01C | `OVF_CNT` | RO | Events whose jobs were dropped, pending FIFO full |
| 0x020 | `MBOX_DROP_CNT` | RO | Messages dropped, mailbox full |
| 0x024 | `EVENT_CNT` | RO | [15:0] s1fe events, [31:16] tails |
| 0x028 | `RESULT_CNT` | RO | Engine results |
| 0x02C | `S1_STATUS` | RO | [31:24] late candidates (must stay 0), [23:16] tail drops, [15:8] candidate FIFO overflows, [0] trigger lost |
| 0x030 | `MBOX_WR` | RO | Write pointer (word index, 0 … 8191) |
| 0x034 | `MBOX_RD` | RW | Read pointer; the processor writes it after consuming a message |
| 0x038 | `MBOX_LEVEL` | RO | Words waiting |
| 0x040 | `RP_BASE` | RW | SDRAM byte address of frame 0 (8-byte aligned) |
| 0x044 | `RP_NFRAMES` | RW | Frames in the recording |
| 0x048 | `RP_POS` | RO | Frames delivered in the current pass |
| 0x04C | `RP_LOOPS` | RO | Completed passes (loop mode) |
| 0x050 | `RP_LEVEL` | RO | Replay FIFO level |
| 0x060 | `HJ_CTRL` | RW | Write submits a processor job: [0] type (0 SW, 1 MB), [2:1] weight bank, [31:16] tag (the job's id in its JOB / RES / LATE messages). Ignored while one is pending. Read: [16] pending |
| 0x064 | `HJ_START` | RW | Window start, `x_ts` low word (100 kHz samples; MB windows are converted to the nearest 20 kHz sample) |
| 0x068 | `HJ_LEN` | RW | [11:0] window length (samples of the job's stream), [22:16] max lag L |
| 0x06C | `HJ_TSTEP` | RW | [23:0] taper step (`round(2^24 / (0.1·(len − 1)))`, 0 = no taper) |

Processor job: write `HJ_START`, `HJ_LEN`, `HJ_TSTEP`, then `HJ_CTRL`; wait for `STATUS[7]` = 0 before the next one. The window must already be in the past and still in its ring (SW 82 ms, MB 205 ms), else the job comes back as LATE.

### 3.2 Configuration (0x100 – 0x178)

One register per value, **in the same order as `core_cfg.txt`**, at `0x100 + 4·k` for k = 0 … 30. Reset values: `det_config.ini [tdoa]` at 100 kHz with the PILAR-V aperture (`../core/core_model.py`, `CFG`). Signed values are written sign-extended.

| k | Offset | Value | Width | Reset |
|---|---|---|---|---|
| 0–3 | 0x100–0x10C | `fe_gain[0..3]` (Q2.14) | 16 | 16384 |
| 4–7 | 0x110–0x11C | `fe_offset[0..3]` | s16 | 0 |
| 8–11 | 0x120–0x12C | `fe_dtrim[0..3]` (1/128 sample) | s9 | 0 |
| 12 | 0x130 | `fe_dcblk_en` | 1 | 1 |
| 13 | 0x134 | `mode` (1 XCORR, 0 PHAT) | 1 | 1 |
| 14 | 0x138 | `job_en` ([0] SW jobs, [1] MB jobs) | 2 | 3 |
| 15 | 0x13C | `mb_bands` ([0] band A 300–3000 Hz, [1] band B 150–1000 Hz) | 2 | 3 |
| 16–19 | 0x140–0x14C | `sw_pre`, `sw_len`, `sw_maxlag`, `sw_tstep` | 12, 12, 7, 24 | 150, 450, 114, 373657 |
| 20–23 | 0x150–0x15C | `mb_pre`, `mb_len`, `mb_maxlag`, `mb_tstep` (20 kHz samples) | 12, 12, 7, 24 | 100, 700, 23, 240017 |
| 24 | 0x160 | `lwext` (lag window extension E) | 5 | 16 |
| 25–27 | 0x164–0x16C | `sw_band_lo`, `sw_band_hi`, `sw_floor` (bins; floor PHAT only) | 11, 11, 7 | 0, 1024, 0 |
| 28–30 | 0x170–0x178 | `mb_band_lo`, `mb_band_hi`, `mb_floor` | 11, 11, 7 | 0, 1024, 0 |

Change configuration only while `CTRL.run = 0` (followed by a soft reset). `s1fe`'s own thresholds are build-time constants (`../detect/s1fe_cfg.vh` = `s1fe_cfg_50k.vh`, from `det_config.ini` through `gen_s1fe.py`).

### 3.3 Mailbox RAM (0x8000 – 0xFFFF)

8192 words, read-only: word i at `0x8000 + 4·i`. Messages wrap around the end of the ring.

---

## 4. Mailbox messages

Every message starts with a header word; a message is either written completely or dropped (`MBOX_DROP_CNT`), never partially.

**Header:** `[31:28]` type, `[27:16]` length in words (header included), `[15:0]` event id (EV) or job id (JOB, LATE, RES: the event id, or the tag for a processor job).

| Type | Message | Length | Payload after the header |
|---|---|---|---|
| 1 | EV (s1fe event) | 16 | see below |
| 2 | TL (SW echo-tail end) | 5 | ts_lo, ts_hi (the SW's `idx_hf`), tail end − idx_hf (s32), cap (1 = 2 s limit) |
| 3 | JOB dispatched | 2 | `{type << 31 \| host << 30 \| band << 28 \| ring start[12:0]}` |
| 4 | LATE (job dropped) | 2 | `{type << 31 \| host << 30 \| band << 28}` |
| 5 | RES (engine result) | 19 + 6·(2(L+E)+1) | see below |

**EV (type 1):**

| Word | Content |
|---|---|
| 1–2 | ts (64 bit, `x_ts` base): the SW-band peak `idx_hf` |
| 3 | `{stop << 12 \| nrec << 8 \| kind << 4 \| cls}`; cls 0 '-', 1 SW, 2 MB?; kind 0 SW band, 1 MB band |
| 4–8 | relative to `idx_hf` (s32): candidate index, MB-band peak, SW onset, MB peak, MB onset |
| 9–13 | snr_h, snr_l, crest, hf_excess, prominence (s18 sign-extended; L units, dB = L × 0.005880) |
| 14 | rise: sum of the two middle channels' rise times, samples (rise_ms = rise / 2 / fs × 1000) |

All EV / TL times are in x_ts (100 kHz) samples. s1fe runs at 50 kHz behind `hb_dec2` (since 2026-11-30), so they are even: event times, onsets and rise have 20 µs steps. Correlation results (RES) are unaffected.
| 15 | reserved (0) |

**RES (type 5):**

| Word | Content |
|---|---|
| 1 | `{type << 31 \| err << 30 \| host << 29 \| band << 27 \| E << 16 \| L}` |
| 2 | Exponents: `{er2 << 20 \| er1 << 15 \| er0 << 10 \| ez1 << 5 \| ez0}` |
| 3–4 | Coarse lags, s8 each: pairs 0–3 in word 3 (pair 0 in [7:0]), pairs 4–5 in word 4 |
| 5–10 | Peak values, pairs 0–5 (s18, sign-extended) |
| 11–16 | Sidelobes, pairs 0–5 (u18) |
| 17–18 | XCORR shifts, 6 bits per pair: pairs 0–3 in word 17, pairs 4–5 in word 18 |
| 19 … | Lag window, lag-major: for m = −(L+E) … +(L+E), the 6 pair values (s18, sign-extended) |

Lengths with the defaults: SW result (L = 114, E = 16): 1585 words; MB result (L = 23, E = 16): 493 words. The 8192-word ring holds about 5 SW results.

**What the processor does with them** (Python `gs_det_tdoa.py` / `detect_shots`):
- Shot assembly from EV / TL: SW train, MB candidates, SW↔MB pairing, bursts.
- TDOA per pair: refine the peak in the lag window (Hann-windowed sinc, 1/16 sample, peak within −L … L; `../corr/corr_model.py`, `refine`). Lag in seconds = samples / fs (SW 100 kHz, MB 20 kHz).
- MB band: keep the band (A or B) whose TDOAs have the smallest worst closure residual.
- MB retry: if that closure exceeds `mb_closure_tol_s` (50 µs), submit processor jobs with ½ and ¼ of the window (`HJ_*`) and keep the most consistent set.

**Ordering:** messages appear in the order the events occur, except when several sources are waiting at the same moment: then late job, result, job dispatch, event, tail. A result is emitted when the engine finishes; its lag window is staged inside `gsl_mbox` during the peak search.

**Pair order:** (0,1) (0,2) (0,3) (1,2) (1,3) (2,3); lag > 0 means the second channel lags.

---

## 5. Replay DMA

- **Frame format in SDRAM:** 64-bit little-endian words, the same `{ch0, ch1, ch2, ch3}` s16 frames as `../core/core_*.hex` (ch0 in bits 63:48), stored consecutively from `RP_BASE`.
- **Refill:** the DMA keeps the replay FIFO between 512 and 1000 frames, reading as 32-bit Avalon transfers (two per frame).
- **Non-looping:** after `RP_NFRAMES` frames it stops fetching; when the FIFO drains it stops the frame cadence and sets `replay_done`, so the end of a recording is not an underflow.
- **Looping** (soak test): it wraps to `RP_BASE` and increments `RP_LOOPS`. Timestamps keep counting, so the same shots repeat every pass, offset by the recording length.
- **What a pass reproduces.** Not bit-identical events: the `s1fe` noise trackers, filter states and the ÷5 decimation phase carry over the wrap.
- **Bandwidth:** 800 kB/s, a tiny fraction of the SDRAM's ~200 MB/s.

---

## 6. Verification (simulation)

| Check | Method | Result |
|---|---|---|
| Cipatat rec-m16, rec-minimi at 100 kHz | Replayed from an SDRAM model (random wait states) through the DMA; a bus-model processor configures `gsl_mm`, submits the processor jobs through `HJ_*` and rebuilds every message into the `../core` log lines | **Identical** to `../core`, in the same order (779 and 3066 lines); x and y streams byte-identical |
| Overflow | Processor 20000 cycles slower per word (rec-minimi) | 11 messages dropped and counted; the 8 of 17 results that arrived are complete and identical |
| Registers | ID read, configuration written and read back over the bus | used by every run |

## 7. Needed from you later (C3, board stage)

1. **The exact Quartus version** (for example 22.1std or 23.1std), and whether the IP Catalog shows **"Nios V/m Microcontroller"** (and **"Nios V/g"**, which has an FPU).
2. **The Terasic DE10-Standard System CD** pin assignments (`DE10_Standard_golden_top` `.qsf`), so the top level uses the board's real pin names (CLOCK_50, DRAM_*, LEDR, KEY, …).
