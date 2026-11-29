# frontend — stream-rate blocks

| File | What it is |
|---|---|
| `replay_src.v` | Replay FIFO (1024 frames) and frame cadence (`FRAME_DIV`); ADC pass-through for Milestone D |
| `timebase.v` | 64-bit sample index |
| `fe_cond.v` | Gain, offset, 9-tap fractional-delay trim (`fe_fdelay.hex`), DC blocker; latency 4 samples |
| `mb_decim.v` | 63-tap low-pass (`decim63.hex`), ÷5 → 20 kHz MB stream; delay 31 samples |
| `hb_dec2.v` | 23-tap half-band ÷2 → 50 kHz s1fe input (s24, = x << 8 at DC); output m centred on input 2m (delay removed); pass 0–15 kHz ±0.0014 dB, stop ≥ 35 kHz ≤ −77 dB; 99 cycles per output, one multiplier |
| `cap_ring.v` | Capture ring (`sw_ring` 8192, `mb_ring` 4096 words of 4 × s18) |
| `gen_stream_coef.py` | Writes `fe_fdelay.hex` and `decim63.hex` |

Specs: `../docs/fpga_blocks.md` §2. These blocks are verified bit-exact inside `../core` (x and y streams; `hb_dec2` through the s1fe event records, and standalone against `core_model.hb_dec2_model` incl. saturation).
