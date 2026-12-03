# corr — correlation engine (Stage-2 TDOAs)

One job = one 4-channel window from a capture ring → 6 coarse TDOAs, peak values, sidelobes and a lag window for the processor's sub-sample refinement. Follows `python/gs_det_tdoa.py`: method `xcorr` (default: cross-correlation of the band-passed, Tukey-tapered windows) or `gcc_phat`.

```
gcc_loader (ring -> Tukey taper -> Z0, Z1) -> fft2048 x2 -> xspec (XCORR weight | PHAT) -> fft2048 IFFT x3 -> peak_search
```

```
make          # ROMs, 9 synthetic jobs, bit-exact + TDOA vs gs_det_tdoa.xcorr_tdoa -> ALL CHECKS PASSED
make fft      # fft2048 unit test (Icarus)
```

- **Version:** 2026-11-16. Spec: `../docs/fpga_blocks.md` §3.2–3.6.
- **Cycles per job:** 71,492 (SW) / 71,128 (MB) in XCORR mode = 0.71 ms at 100 MHz; PHAT ≈ 65,300.

## Files

| File | What it is |
|---|---|
| `gcc_engine.v` | Sequencer: LOAD, FFT ×2, XSPEC, IFFT ×3, PEAK; per-job type, band (weight bank), taper step, max lag L, lag-window extension E |
| `gcc_loader.v` | Ring → packed, bit-reversed FFT inputs with the Tukey(0.2) taper (`taper256.hex`) |
| `xspec.v`, `xspec_unit.v` | Unpack, 6 cross-spectra, XCORR (band weight \|H\|², 2 passes with a per-pair shift) or PHAT weighting, band mask, IFFT packing |
| `peak_search.v` | Argmax and sidelobe over ±L, lag window over ±(L+E) |
| `fft2048.v`, `fft2048_bfly.v`, `fft2048_twiddle_rom.v`, `fft_buf_bank.v`, `fft_sdp_ram.v` | 2048-point block-floating-point FFT / IFFT and its buffers (`fft2048_readme.md`) |
| `gen_corr_rom.py` | XCORR weight banks `xcw_<fs>.hex` (SW 1–8 kHz; MB 300–3000 and 150–1000 Hz at fs/5; flat) and `taper256.hex`; `taper_step(len)` |
| `gen_twiddle2048.py`, `gen_rsqrt_rom.py` | Twiddle and PHAT rsqrt ROMs |
| `corr_model.py` | Bit-true model of the engine (`engine()`), the processor refinement (`refine()`), and the Python references (`xcorr_repo`, `gcc_phat_repo`) |
| `fft2048_model.py` | Bit-true FFT model |
| `tb_gcc_engine.v`, `corr_check.py` | Engine unit test |
| `tb_fft2048.v` | FFT unit test |

## Results (2026-11-16)

| Job | Bit-exact | FPGA vs `xcorr_tdoa` (worst pair) | vs truth |
|---|---|---|---|
| SW xcorr, taper, ring wrap | yes | 0.00 µs | 0.36 µs |
| SW xcorr, no taper | yes | 0.00 µs | 0.08 µs |
| SW xcorr, quiet input (amplitude 40 LSB) | yes | 0.00 µs | 5.0 µs (noise) |
| SW PHAT | yes | — | — |
| MB band A, ring wrap / band B / ½ window / flat / dead channel | yes | ≤ 3.1 µs (one 1/16-sample step at 20 kHz) | ≤ 3.1 µs |

## Notes

- **Lag-window extension E** (default 16): the processor's windowed-sinc interpolation needs taps beyond ±L. Without it, low-band MB peaks near ±L were biased by up to 35 µs.
- **XCORR shifts:** pass A finds the largest \|G·w\| per pair, pass B writes `G·w >> sh` so each pair fills the s16 range; `res_sh` reports the shifts (a pair with sh 0 and zero peak is a dead channel).
- **Mean removal** of `xcorr_tdoa` is not done: every weight bank is 0 at DC and the taper leaves no significant leakage into the bands.
