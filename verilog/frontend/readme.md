# frontend — stream-rate blocks

| File | What it is |
|---|---|
| `replay_src.v` | Replay FIFO (1024 frames) and frame cadence (`FRAME_DIV`); ADC pass-through for Milestone D |
| `timebase.v` | 64-bit sample index |
| `fe_cond.v` | Gain, offset, 9-tap fractional-delay trim (`fe_fdelay.hex`), DC blocker; latency 4 samples |
| `mb_decim.v` | 63-tap low-pass (`decim63.hex`), ÷5 → 20 kHz MB stream; delay 31 samples |
| `cap_ring.v` | Capture ring (`sw_ring` 8192, `mb_ring` 4096 words of 4 × s18) |
| `gen_stream_coef.py` | Writes `fe_fdelay.hex` and `decim63.hex` |

Specs: `../docs/fpga_blocks.md` §2. These blocks are verified bit-exact inside `../core` (x and y streams).
