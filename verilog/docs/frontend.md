# Stream-rate blocks (replay, timebase, filters, capture rings)

Files: RTL in `../rtl/`, ROMs in `../rom/`, models and generators in `../model/`, testbenches and check scripts in `../sim/` (one `Makefile` there).

| File | What it is |
|---|---|
| `replay_src.v` | Replay FIFO (1024 frames) and frame cadence (`FRAME_DIV`); ADC pass-through for Milestone D |
| `timebase.v` | 64-bit sample index |
| `filt_cond.v` | Gain, offset, 9-tap fractional-delay trim (`filt_fdelay.hex`), DC blocker; latency 4 samples |
| `filt_mb_dec5.v` | 63-tap low-pass (`filt_mb_dec63.hex`), ÷5 → 20 kHz MB stream; delay 31 samples |
| `filt_hb_dec2.v` | 23-tap half-band ÷2 → 50 kHz det input (s24, = x << 8 at DC); output m centred on input 2m (delay removed); pass 0–15 kHz ±0.0014 dB, stop ≥ 35 kHz ≤ −77 dB; 99 cycles per output, one multiplier |
| `ring_cap.v` | Capture ring (`sw_ring` 8192, `mb_ring` 4096 words of 4 × s18) |
| `gen_filt_coef.py` | Writes `filt_fdelay.hex` and `filt_mb_dec63.hex` |

Specs: `../docs/fpga_blocks.md` §2. These blocks are verified bit-exact inside `make core` (x and y streams; `filt_hb_dec2` through the det event records, and standalone against `core_model.filt_hb_dec2_model` incl. saturation).
