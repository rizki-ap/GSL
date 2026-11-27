# Cipatat synthetic dataset – metadata

New recordings made from single Cipatat development shots. Each shot is moved to a different shooter distance D and miss distance b, and background noise from the same recording is added. Made with `python/util_gen_cipatat_synth.py` (Nov 2026).

| Source | Weapon, calibre | Original scene | Air | Scenes made |
|---|---|---|---|---|
| `../Cipatat/shot-01_audio_4ch_cut.wav` | M16, 5.56×45 | 306 m, b 20 m, azimuth 269° | 26 °C | 306/20 (control), 100/5, 300/10, 300/40, 600/20, 60/10 |
| `../Cipatat/shot-02_audio_4ch_cut.wav` | AK47, 7.62×39 | 306 m, b 20 m, azimuth 85° | 9 °C | 306/20 (control), 100/5, 300/10, 300/40, **440/20**, 60/10 |

For shot-02 the 600 m scene is replaced by 440 m, because 7.62×39 drops below Mach 1.1 at about 455 m (9 °C). At 440 m the shock is emitted at Mach 1.18; at 500 m and 600 m no shockwave reaches the array.

## Format

| Property | Value |
|---|---|
| Files | `shot-NN_D<DDD>_b<bb>_<method>.wav` + `.json` (scene and ground truth) |
| Summary files | `synth_summary.csv` (all files) and `synth_overview_shot-NN.png` (one per source shot) |
| Channels, rate, format | 4 ch, 51 200 Hz, `PCM_24`, the same as the real cuts |
| Length | 5.0 s, the same as the source cut. The SW is at the source's SW time (1.70 s / 1.68 s) |
| Scale | Cipatat full-scale units: 1 FS = 1520 Pa (the estimate in `../Cipatat/metadata.md`) |
| Unchanged from the source | Calibre, azimuth, elevation, air temperature, bullet side, PILAR-V geometry |

## Scenes (ground truth from the `.json` files)

| Scene (D / b) | shot-01: SW→MB delay | shot-01: SW peak (real / model) | shot-01: Mach | shot-02: SW→MB delay | shot-02: SW peak (real / model) | shot-02: Mach |
|---|---:|---:|---:|---:|---:|---:|
| 306 / 20 (control) | 441 ms | 106 / 140 Pa | 1.89 | 332 ms | 132 / 191 Pa | 1.41 |
| 100 / 5 | 163 ms | 324 / 430 Pa | 2.42 | 135 ms | 417 / 605 Pa | 1.85 |
| 300 / 10 | 457 ms | 178 / 236 Pa | 1.89 | 347 ms | 221 / 320 Pa | 1.40 |
| 300 / 40 | 387 ms | 63 / 84 Pa | 1.94 | 288 ms | 80 / 116 Pa | 1.46 |
| 600 / 20 (shot-01), 440 / 20 (shot-02) | 749 ms | 91 / 120 Pa | 1.32 | 420 ms | 117 / 170 Pa | 1.18 |
| 60 / 10 | 82 ms | 196 / 260 Pa | 2.55 | 67 ms | 254 / 368 Pa | 1.97 |

- **SW peak, real:** the recorded peak at 51.2 kHz, times the model ratio.
- **SW peak, model:** the ideal Whitham peak before band-limiting.

## The two methods

**`real`: the recording's own events, rescaled.**

1. **Echo coda end:** the end of the shot's echo coda is found from the 150–1000 Hz and 1–4 kHz levels (50 ms blocks). It is where both bands stay within 2 dB of the pre-shot level for 0.3 s.
   - **shot-01** is quiet again 0.5 s after the SW (2.2 s in the file).
   - **shot-02** rings for **1.5 s** (3.2 s in the file): the shockwave echoes from the surrounding terrain for that long.
2. **Cleaned of background noise:** everything from the SW to the coda end is cleaned with a 40 Hz high-pass, then spectral subtraction with 20 ms frames (β = 3, floor −34 dB). The residual noise is 8–28 dB below the noise bed, and the SW and MB peaks change by less than 0.3 dB.
3. **Split into two tracks:**
   - **SW track:** the N-wave, its ground reflection and the whole echo coda. The MB core is cut out of it and the coda on either side crossfaded into its place.
   - **MB track:** the MB core, from 10 ms before to 100 ms after the onset. The coda underneath it is removed by a second spectral subtraction, using the coda's spectrum from the 80 ms on either side.
4. **Moved to the new scene.** The ratios come from the generator, computed for the new scene against the original one:

| Track | Change |
|---|---|
| SW track | Amplitude × the model SW peak ratio, per channel; the coda scales with the SW. The N-wave (the first T_N + 0.2 ms) is stretched by the model T_N ratio |
| MB track | Amplitude × D_source / D_new, and the ISO 9613-1 absorption difference (a boost is capped at +6 dB) |
| Timing | Each track is moved by the change in model arrival time on each channel, so the recorded inter-channel timing is kept. The `.json` truth times are the scene's model values |

**`model`: the generator, fitted to the source shot.**

- **Generator:** Stage 1 (`gs_gen_clean_signal.py`): Whitham N-wave with exponential drag, ISO 9613-1 absorption, and a Friedlander blast with the far-field shape from `gen_config.ini [muzzle_blast]` (rise time 1.4 µs/m, N-wave fraction r / (r + 400 m)).
- **Scales:** amplitude and duration are those fitted to the source shot by `util_gen_cipatat_clean.py`.
- **Ground reflection, SW and MB:** the array is 1.25 m above flat ground, and the coefficients come from `gen_config.ini`.
  - **MB scale:** the fitted MB scale belongs to the recorded, merged blast, so it is divided by the reflection's peak gain at the source geometry (×1.9).
  - **Reflection delay:** at the source geometry the reflected blast arrives 0.04 ms after the direct one and merges with it. At 60 m it arrives 0.18 ms later, so the front gets a double step, as real close blasts have.
  - **Shooter below the array's plane:** this happens for shot-02 (elevation −1°). Since 27 Nov 2026 the generator then reflects the blast from the ground local to each end, with the shooter 1.5 m above its own ground. Before, it silently dropped the reflection.
- **No echo coda:** this method leaves out the echo coda entirely.

**Noise (both methods).**

- **The bed:** a 4-channel bed spliced from the source's noise-only parts (before the SW, and after the coda end), in random pieces of 0.4–1.2 s joined with 50 ms equal-power crossfades.
- **Same times on all channels:** all four channels are cut at the same times, so the spectrum, the level, the inter-channel coherence and the wind gusts are those of the recording.
- **Same bed for both methods:** both versions of a scene share one bed.

## Review (27 Nov 2026)

**Noise.** Band levels (dB SPL, channel mean) and channel 1–2 coherence before the SW:

| | 20–150 Hz | 150–1000 Hz | 1–4 kHz | 4–20 kHz | Coherence 150–1000 Hz |
|---|---:|---:|---:|---:|---:|
| shot-01 recording | 90.4 | 59.1 | 51.3 | 46.7 | 0.25 |
| shot-01 synthetic (6) | 90.4–90.6 | 58.4–59.4 | 51.1–51.5 | 46.4–46.9 | 0.23–0.26 |
| shot-02 recording | 76.0 | 68.0 | 62.3 | 54.6 | 0.81 |
| shot-02 synthetic (6) | 76.0–76.2 | 67.8–68.1 | 61.6–63.3 | 53.7–54.9 | 0.61–0.81 |

- **shot-02 coherence:** in the 150–1000 Hz band it is 0.81 before the shot but only 0.57–0.68 after the coda. A coherent source, probably machinery, fades during the recording. The bed mixes both parts, so its coherence varies with the pieces it draws.

**Control scene against the recording.** Correlation, channel range, after aligning by cross-correlation:

| | SW + 150 ms coda | MB, 20 ms | SW to coda end |
|---|---:|---:|---:|
| shot-01 `real` | 0.99 | 0.97–0.98 | 0.98 |
| shot-01 `model` | 0.75–0.81 | 0.42–0.49 | 0.74–0.80 |
| shot-02 `real` | 0.99 | 0.89–0.93 | 0.96–0.98 |
| shot-02 `model` | 0.71–0.77 | 0.54–0.66 | 0.70–0.76 |

**Coda and blast levels.** Measured in shot-02, in the 150–1000 Hz / 1–4 kHz bands:

| Window | Recording | Control `real` |
|---|---|---|
| From 30 ms before the blast up to it | 74.0 / 80.9 dB | 74.9 / 81.6 dB |
| 40–200 ms after the blast | 74.0 / 77.4 dB | 73.1 / 76.0 dB |

**Delay against the scene.** shot-02's measured SW→MB delay (344 ms) is 12 ms (3.5 %) longer than its reference scene gives (332 ms). The files follow the scene, so the control blast is 12 ms earlier than in the recording. For shot-01 the gap is 2 ms.

**Detector.** Full pipeline, PILAR-V, each source's air temperature, with the detector fixes of 27 Nov 2026 (see below). Errors are against the scene; "b" is the estimated miss distance.

| File | shot-01: result | shot-01: azimuth / range error | shot-01: b | shot-02: result | shot-02: azimuth / range error | shot-02: b |
|---|---|---|---:|---|---|---:|
| Source recording | SW+MB | +1.0° / −1.8 % | 15.1 | SW+MB | −2.1° / +3.2 % | 17.4 |
| 306/20 real | SW+MB | +1.1° / −2.3 % | 15.1 | SW+MB | −2.5° / +1.5 % | 21.4 |
| 306/20 model | SW+MB | +0.5° / −1.0 % | 17.6 | SW+MB | +0.3° / −0.6 % | 18.2 |
| 100/5 real | SW+MB | +0.6° / −0.9 % | 3.9 | SW+MB | −0.6° / +2.1 % | 5.6 |
| 100/5 model | SW+MB | +0.1° / −0.1 % | 4.7 | SW+MB | +0.4° / −0.5 % | 4.1 |
| 300/10 real | SW+MB | +0.4° / −0.8 % | 8.0 | SW+MB | −2.0° / +1.6 % | 11.4 |
| 300/10 model | SW+MB | +0.1° / −0.1 % | 9.1 | SW+MB | +0.3° / −0.9 % | 7.9 |
| 300/40 real | SW+MB | +1.6° / −3.8 % | 32.3 | SW+MB | −1.0° / −3.9 % | 33.8 |
| 300/40 model | SW+MB | +0.1° / −0.2 % | 39.0 | SW+MB | +0.4° / −1.2 % | 37.3 |
| 600/20 or 440/20 real | SW+MB | +1.2° / −2.4 % | 13.0 | SW+MB | −0.7° / −4.7 % | 12.8 |
| 600/20 or 440/20 model | SW+MB | −0.3° / +0.4 % | 19.0 | SW+MB | +0.2° / −0.8 % | 17.4 |
| 60/10 real | SW+MB | +1.0° / −2.0 % | 8.7 | SW+MB | −0.6° / +2.0 % | 10.2 |
| 60/10 model | SW+MB | +0.1° / +0.2 % | 9.9 | SW+MB | +0.3° / +0.6 % | 9.6 |

**Calibre category:** all right (small for shot-01, medium for shot-02) wherever a shot was located.

**Findings:**

1. **All 24 files are located with the right calibre category.** The `real` files keep their source's bias: +1° for shot-01 and −1° to −2.5° for shot-02. Range stays within ±5 %, and miss-distance estimates follow the source.
2. **The first version of this set exposed two failures, both now fixed (27 Nov 2026):**
   - **shot-02, 100/5 `real`, wrong pairing:**
     - **What happened:** the 17 Pa blast lies inside the SW's 1.5 s terrain-echo tail. A weak noise bump after the tail won, giving 1262 m at −82°.
     - **Detector fix:** `[detection] mb_tail_local_prom_db = 15`. A candidate inside the tail that stands ≥ 15 dB above the 20–60 ms before it, and passes the Mach-cone angle check, is a new event, not part of the tail. Blasts measure 16–36 dB; SW echo bodies and noise inside a coda 6–9 dB.
   - **shot-02, 60/10 `model`, SW only:**
     - **What happened:** the blast rose in under 0.10 ms and was classified as a SW.
     - **Detector fix:** `[detection] sw_like_mb = true`. A SW-like event outside the SW train, at least 30 ms after the first SW, with a blast spectrum (`hf_excess` ≤ 6 dB) is also an MB candidate. Blasts sit at −13..+5 dB, SWs and their echoes at +12..+23 dB. Real Cipatat blasts at 88 m (shot-17) also pass the SW rise test in 3 of 5 cases.
     - **Generator fix:** the MB ground reflection in the model files, described above.
3. **No regressions:** at Stage 1, nothing else changes on the 9 Cipatat cuts, the 20 C3GD and 12 Cadre clips, or the other synthetic files. Model blasts at 30–60 m (shots 01 and 02) are now found; before, everything at 50 m and closer came out SW only.

## Limits

- **One site per source:** the echo coda and the ground-reflection delay are those of the source position. The coda is scaled with the SW, not recomputed for the new geometry.
- **MB shape:** only its level and spectrum change with D, not its waveform or duration.
- **MB reverberation:** reverberation later than 100 ms after the blast stays in the SW track. It scales with the SW rather than the MB.
- **Truth is the model's:** arrival times, delays and Mach come from the generator's ballistic model fitted to the source. The model and measured delays differ by 0.5 % for shot-01 and 3.5 % for shot-02 at the source geometry.

## Reproduce

```
cd python
python util_gen_cipatat_synth.py                                    # shot-01, the 6 scenes above
python util_gen_cipatat_synth.py --shot 02 --scenes 306:20 100:5 300:10 300:40 440:20 60:10
```
