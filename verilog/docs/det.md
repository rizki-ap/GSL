# det — Stage-1 feature front end (SW / MB event detector in the FPGA)

The Python Stage 1 shockwave / muzzle-blast classifier (`python/gs_det_events.py`, `[detection] method = classify`) as FPGA blocks. It is the event source of `../rtl/gsl_core.v` (it replaced the threshold detectors `sw_det` / `mb_det`). Status: RTL bit-exact against its Python model in simulation (Verilator), standalone and inside `gsl_core` / `gsl_mm`; not yet through Quartus.

- **Version:** 2026-11-15 (connected to `gsl_core` 2026-11-16)
- **Sample rate:** parameterised. `gen_det.py` writes the constants for 50 kHz (`det_cfg_50k.vh`), 100 kHz (`det_cfg_100k.vh`), 48 kHz (`det_cfg_48k.vh`) and 51.2 kHz (`det_cfg_51k2.vh`, Cipatat tests). Copy the one you want to `det_cfg.vh`.
- **In gsl_core (since 2026-11-30): 50 kHz**, behind the half-band ÷2 `../rtl/filt_hb_dec2.v`; `det_cfg.vh` = `det_cfg_50k.vh`. Rings 2^13 (164 ms, same queue margin `SLACK` 80 ms), about half the memory of the 100 kHz build. `gsl_core` converts the 50 kHz indices to 100 kHz units.
- **Partition:** blocks F3–F5 of `claude/fpga-processor-partition.md`. Shot assembly (SW↔MB pairing, burst rules, directions) stays on the processor (P2).

## Files

Files: RTL in `../rtl/`, ROMs in `../rom/`, models and generators in `../model/`, testbenches and check scripts in `../sim/` (one `Makefile` there).

| File | Purpose |
|---|---|
| `gen_det.py` | Filter / Hilbert coefficients, window lengths, alignment delays, thresholds, LUTs → `det_cfg_<fs>.vh`, `det_bq_<fs>.hex`, `det_ap.hex`, `det_log.hex`, `det_exp.hex` |
| `det_model.py` | Bit-true integer model (numba if installed) |
| `det_cmp_python.py` | Model vs `gs_det_events.py`: shots found with the FPGA events, onsets |
| `det_check.py` | RTL vs model, every event and tail record (Verilator or Icarus) |
| `det_top.v` | Top level, rings, candidate FIFO, `det_ram` |
| `det_stream.v` | Per-frame stream: filters, Hilbert envelopes, moving sums, noise trackers, quiet flag |
| `det_cand.v` | Candidate peaks (greedy selection of `peak_list`) |
| `det_feat.v` | Feature engine: features, class, SW onset, MB peak and onset |
| `sw_tail.v` | SW echo-tail end |
| `tb_det.v` | Testbench (plays `in.hex`, logs records) |
| `../sim/Makefile` | `make roms`, `make det WAV=…`, `make det-all`, `make det-compare` |

## Blocks

```
x (4 ch, s24) ─► det_stream ─► rings (aligned to Python sample index) ─► det_cand ─► FIFO ─► det_feat ─► event records
                  per frame                                                                   └────► sw_tail ─► tail records
```

### det_stream (every frame)
Per channel, four causal 4th-order Butterworth band-passes (4 resonator sections each, Q3.29, `y = g(x − x₂) − a₁y₁ − a₂y₂`):

| Band | Use (Python) |
|---|---|
| broadband 20 Hz–15 kHz | rise time of the front (`xbb`) |
| SW 1–4 kHz | `hf`, `hf5` envelopes |
| MB 150–1000 Hz | `lf5` envelope, `ec` (causal 1 ms envelope for the MB onset) |
| tail 50 Hz–4 kHz | echo-tail quiet flag (`env_bb`) |

The SW, MB and tail bands get a Hilbert envelope: an IIR phase splitter (two chains of 4 allpass sections in z⁻², 90° ± 0.7° from 50 Hz up), magnitude `floor(sqrt(I² + Q²))`, summed over the 4 channels. Moving sums (not divided, every feature is a ratio): `hf` 0.1 ms, `hf5` 5 ms of `hf`, `lf5` 5 ms, `ec` 1 ms, `bb` 10 ms.

**Noise floors.** Python uses the median of each envelope over the whole recording; streaming hardware cannot. Each floor is a median tracker on the log value (step 50 octaves/s for the first 250 ms, then 1 octave/s).

**Alignment.** A stream's value at frame n is written to its ring at the Python sample index n − D. D = filter group delay at the band centre + Hilbert delay + moving-average centring (`np.convolve(mode="same")`). So ring indices compare directly with the Python code's indices.

### det_cand (every 64 decimated points, about 5 ms)
The greedy selection of `peak_list` on the decimated `hf5` (exclusion 5 ms) and `lf5` (10 ms) envelopes: take the largest remaining value, exclude ±E around it, repeat. It runs on a window of the last 64 + 3·E_LF points. Points older than the 3·E_LF margin are final. Picks ≥ 10 dB above the noise floor become candidates, in index order. Decimation: 8 at 100 kHz, 4 at 48 / 51.2 kHz (powers of two).

### det_feat (per candidate, once all rings reach idx + 48 ms)
`EventFeatures.at` with the re-centring loop and the duplicate check of `classify_events`:

- **Features:** `snr_hf`, `snr_lf`, `crest`, `rise` (`_rise_ms`, the two middle channels of 4), `hf_excess`, `prominence`.
- **Prominence background:** the median of the decimated `lf5` 250–50 ms before the peak (radix select).
- **Class:** SW, MB? or '-', with the det_config thresholds 25 / 14 dB, 0.10 ms, 11 / 12 / 6 dB.
- **SW onset:** `onset(hf, idx_hf, 2 ms, 30 %)`.
- **MB peak and onset:** `onset_sustained` on `ec`, with the back limit after a preceding SW, as `detect_shots`.

About 30–60 k cycles per candidate (0.3–0.6 ms at 100 MHz).

### sw_tail
The end of the SW echo tail (`detect_shots`): the first 2 ms step from idx_hf + 10 ms after which the 50 Hz–4 kHz envelope stays within 10 dB of its floor for 30 ms. Up to 4 at once.

## Interface

**Input:** `x_valid` (one strobe per frame), `x_data` = {ch0, ch1, ch2, ch3} s24.

**Event record** (`ev_valid`). Indices are sample indices in the input time base, already aligned. L values are log2 in units of 2⁻¹⁰ octave (dB = L × 0.005880).

| Field | Meaning |
|---|---|
| `idx`, `kind` | Candidate index, origin (0 SW band, 1 MB band) |
| `idx_hf`, `idx_lf` | SW-band peak (event time), MB-band peak |
| `snr_h`, `snr_l`, `crest`, `hfx`, `prom` | Features (L units, signed) |
| `rise` | Sum of the two middle channel rise times, samples (rise_ms = rise / 2 / fs × 1000) |
| `cls` | 0 '-', 1 SW, 2 MB? |
| `sw_on`, `mb_pk`, `mb_on` | SW onset, MB peak, MB onset |
| `nrec`, `stop` | Re-centring steps taken, stopped by the data limit |

**Tail record** (`tl_valid`): `idx_hf` of the SW, tail end, cap (1 = 2 s limit).

**Status:** `cf_ovf_cnt` (FIFO full), `tl_drop_cnt`, `cand_trig_lost`, `late_cnt` (a candidate waited longer than `SLACK`, so ring data could have been overwritten; must stay 0).

The processor then does what `detect_shots` does with the events:
- the SW train (within 12 dB of the strongest);
- MB candidates, with the tail allowance in bursts;
- SW↔MB pairing at the common delay;
- direction checks, using correlation jobs.

## Number formats

- **F16** (ring storage): {e[5:0], m[9:0]}; e = 0 → m, else (1024 + m)·2^(e−1). Unsigned compare of the codes = compare of the values.
- **Signed F16** for broadband samples: {sign, e[4:0], m[9:0]}.
- **L(v)** = msb·1024 + LOG_LUT[next 10 bits].
- **Noise trackers:** 2⁻²⁰ octave.

## Resources and timing (estimates, not synthesised)

- **Stream:** one 32×32 multiplier (single-cycle multiply-accumulate; needs a pipeline stage for 100 MHz timing closure) and a 2-bit-per-cycle square root. About 620 cycles per frame, so `FRAME_DIV` ≥ 640 (1000 at 100 kHz, 2083 at 48 kHz).
- **Memory:** rings of ≥ 100 ms (`SLACK` ≥ 40 ms of queueing). About 2.3 Mbit at 100 kHz (≈ 230 M10K: 4 × 16k × 16 bit envelopes, 16k × 64 bit broadband, 8k × 16 bit decimated MB). About 1.2 Mbit at 48 kHz.
  - With the existing 133 M10K, the 100 kHz build needs about 70 % of the 5CSXFC6's 553 M10K.
  - Shrinking the broadband ring (12-bit floats) or running at 48 kHz brings this down.
- **Register arrays:** `det_stream` filter / Hilbert state rows (16 × 310 bit, 12 × 620 bit), moving-sum histories (about 70 kbit), and the 256-bin median histogram in `det_feat`.

## Verification

### RTL vs model (bit-exact)
`det_check.py` compares every event and tail record (`FRAME_DIV` 700, i.e. faster than real time):

| Recordings | fs | Frames | Events / tails | Result |
|---|---|---|---|---|
| Cipatat 01, 02, 03, 04, 05, 06, 15, 16, 17 (whole cuts) | 51.2 kHz | 2.6 M | 265 / 16 | bit-exact |
| Cipatat 01, 04, 15, 17 resampled | 100 kHz | 1.4 M | 82 / 9 | bit-exact |
| Cipatat 01, 04, 15, 17 resampled | 48 kHz | 0.66 M | 83 / 10 | bit-exact |

In every run there was no frame overrun, no FIFO overflow, no lost trigger and no late candidate (`late_cnt` = 0).

### Model vs Python Stage 1
`det_cmp_python.py` runs `gs_det_events.detect_shots` twice: once as is, and once with the event list replaced by the FPGA events. It then compares the shots (class, SW and MB times within 2 ms) and the FPGA onsets.

Results on the 9 Cipatat development cuts at 51.2 kHz:
- **Shots:** 7 of 9 cuts give the same shots.
- **Onsets of the matching shots:** median 0.04 ms, max 2.6 ms.

The two differences are borderline cases where Python itself changes with the sample rate:
- **rec-minimi, round 3** (800 rpm burst): the FPGA rise time is 0.098 ms vs Python 0.117 ms (limit 0.10), so a blast with a sharp front becomes an SW and round 3 stays SW-only. Python at 100 kHz loses rounds 2 and 3 instead.
- **rec-ak47-3, round 2:** the blast picked is 2.1 ms later; it lies in round 1's blast decay.

Resampled to 100 kHz and 48 kHz (rec-m16, rec-minimi, rec-ak47-2, rec-ak47-3): same picture.

### Known differences from the Python code
- **Causal filters.** Python filters zero-phase. The FPGA removes a constant group delay per band, but the delay varies inside a band: the MB envelope can be a few ms late for low-frequency (large-calibre, distant) blasts. The rise time is measured on a causal broadband signal.
- **Noise floors:** trackers instead of the whole-recording medians.
- **Candidates:** greedy selection in blocks on a decimated grid (0.08 ms), without Python's top-k cap.
- **LF-width feature not computed:** its rule is off in det_config (`sw_max_lf_width_ms = 0`).
- **One MB band** (det_config default). A second band needs another band filter, envelope and rings.
- **MB onset back-limit:** uses the last FPGA SW events, not the SW train.

## Open items
- Pipeline the multiply-accumulate and the 48-bit priority encoders for 100 MHz; run Quartus.
- Clear rings and histories on soft reset (simulation relies on power-up zeros).
- Area: shared log ROM, smaller broadband ring, RAM instead of the state-row registers.
