# Cipatat synthetic dataset – metadata

New recordings made from single Cipatat development shots. Each shot is moved to a different shooter distance D and miss distance b, and background noise from the same recording is added. Made with `python/util_gen_cipatat_synth.py` (Nov 2026).

| Source | Weapon, calibre | Original scene | Air | Scenes made (D / b, m) |
|---|---|---|---|---|
| `../Cipatat_ori/rec-m16_audio_4ch_cut.wav` | M16, 5.56×45 | 306 m, b 20 m, azimuth 269°, elevation 0° | 26 °C | 306/20 (control), 100/5, 300/10, 300/40, 600/20, 60/10 |
| `../Cipatat_ori/rec-ak47_audio_4ch_cut.wav` | AK47, 7.62×39 | 306 m, b 20 m, azimuth 85°, elevation −1° | 9 °C | 306/20 (control), 100/5, 300/10, 300/40, **440/20**, 60/10 |
| `../Cipatat_ori/rec-steyr_audio_4ch_cut.wav` | STEYR, 12.7×99 | 764 m, b 30 m, azimuth 11°, elevation 2° | 35 °C | 764/30 (control), **1000/30**, 600/20, 300/10, 300/40, 100/5, 60/10 |

- **rec-ak47, no 600 m scene:** 7.62×39 drops below Mach 1.1 at about 455 m (9 °C), so 440 m replaces it. At 500 m and 600 m no shockwave reaches the array.
- **rec-steyr, 1000 m scene:** 12.7 stays supersonic to about 1540 m, so the project's maximum range of 1000 m is included.

## Format

| Property | Value |
|---|---|
| Files | `rec-<weapon>_D<D>_b<bb>_<method>.wav` + `.json` (scene and ground truth) |
| Summary files | `synth_summary.csv` (all files) and `synth_overview_rec-<weapon>.png` (one per source shot) |
| Channels, rate, format | 4 ch, 51 200 Hz, `PCM_24`, the same as the real cuts |
| Length | 5.0 s, the same as the source cut. The SW is at the source's SW time (1.70 / 1.68 / 2.04 s) |
| Scale | Cipatat full-scale units: 1 FS = 1520 Pa (the estimate in `../Cipatat_ori/metadata.md`) |
| Unchanged from the source | Calibre, azimuth, elevation, air temperature, bullet side, PILAR-V geometry |

## Scenes (ground truth from `synth_summary.csv`)

| Scene | SW→MB delay | SW peak, real / model (Pa) | Mach at emission |
|---|---:|---:|---:|
| rec-m16: 306/20, 100/5, 300/10, 300/40, 600/20, 60/10 | 441, 163, 457, 387, 749, 82 ms | 106/140, 324/430, 178/236, 63/84, 91/120, 196/260 | 1.89, 2.42, 1.89, 1.94, 1.32, 2.55 |
| rec-ak47: 306/20, 100/5, 300/10, 300/40, 440/20, 60/10 | 332, 135, 347, 288, 420, 67 ms | 132/191, 417/605, 221/320, 80/116, 117/170, 254/368 | 1.41, 1.85, 1.40, 1.46, 1.18, 1.97 |
| rec-steyr: 764/30, 1000/30, 600/20, 300/10, 300/40, 100/5, 60/10 | 1039, 1288, 860, 461, 388, 156, 77 ms | 124/153, 118/145, 173/213, 308/378, 109/134, 536/657, 320/393 | 1.69, 1.50, 1.84, 2.15, 2.17, 2.39, 2.45 |

- **SW peak, real:** the recorded peak at 51.2 kHz, times the model ratio.
- **SW peak, model:** the ideal Whitham peak before band-limiting.

## The two methods

**`real`: the recording's own events, rescaled.**

1. **Echo coda end:** the end of the shot's echo coda is found from the 150–1000 Hz and 1–4 kHz levels. It is where both bands stay within 2 dB of the pre-shot level for 0.3 s.
   - **rec-m16** is quiet again 0.5 s after the SW.
   - **rec-ak47** rings for 1.5 s (terrain echoes).
   - **rec-steyr never gets quiet inside the file:** it is still 11 dB above the pre-shot level 3 s after the SW. Its whole rest of the file is treated as shot, and its noise comes only from the 2.0 s before the SW.
2. **Cleaned of background noise:** 40 Hz high-pass, then spectral subtraction with 20 ms frames.
3. **Split into two tracks:**
   - **SW track:** from the SW to the coda end, with the ground reflection. The MB core is cut out and the coda on either side crossfaded into its place.
   - **MB track:** from 10 ms before to 200 ms after the blast onset, so it carries the blast's first echoes (rec-steyr: an echo from behind at +140 ms). The coda under it is removed by a second spectral subtraction.
4. **Moved to the new scene:**

| Track or part | Change |
|---|---|
| SW N-wave, ground reflection, first 10 ms | Amplitude × the model SW peak ratio per channel; the N-wave is stretched by the model T_N ratio |
| SW coda after 20 ms (crossfade 10–20 ms) | Kept at its recorded level: it is terrain echoes of the shock along the whole trajectory, which do not depend on the array's miss distance. `--coda-scaling sw` scales it with the SW instead (the earlier behaviour) |
| MB track | Amplitude × D_source / D_new, and the ISO 9613-1 absorption difference (a boost is capped at +6 dB) |
| Timing | Each track is moved by the change in model arrival time on each channel, so the recorded inter-channel timing is kept. The `.json` truth times are the scene's model values |

**`model`: the generator, fitted to the source shot.**

- **Generator:** Stage 1 (`gs_gen_clean_signal.py`): Whitham N-wave with drag, ISO 9613-1 absorption, and a Friedlander blast with the far-field shape from `gen_config.ini [muzzle_blast]`.
- **Ground reflections:** SW and MB both get one, from flat ground with the array 1.25 m above it. A shooter lower than 1.5 m above the array's plane (rec-ak47, rec-steyr) gets the blast reflection from its own local ground.
- **MB scale:** the fitted MB scale is divided by the reflection's peak gain at the source geometry (×1.9).
- **No echo coda.**

**Noise (both methods).** The bed is spliced from the source's noise-only parts in pieces of 0.4–1.2 s with 50 ms crossfades, cut at the same times on all 4 channels. Both versions of a scene share one bed.

## Review (27 Nov 2026)

**Noise.** Band levels (dB SPL, channel mean) before the SW:

| | 20–150 Hz | 150–1000 Hz | 1–4 kHz | 4–20 kHz |
|---|---:|---:|---:|---:|
| rec-m16 recording / synthetic | 90.4 / 90.4–90.6 | 59.1 / 58.4–59.4 | 51.3 / 51.1–51.5 | 46.7 / 46.4–46.9 |
| rec-ak47 recording / synthetic | 76.0 / 76.0–76.2 | 68.0 / 67.8–68.1 | 62.3 / 61.6–63.3 | 54.6 / 53.7–54.9 |
| rec-steyr recording / synthetic | 50.2 / 50.1–51.6 | 39.3 / 39.1–39.4 | 39.3 / 39.2–39.3 | 44.7 / 44.6–44.7 |

- **rec-steyr is a very quiet recording:** 39 dB in the detection bands.
- **Reused noise:** rec-steyr's bed comes from only 2.0 s of pre-shot noise, so each 5 s file reuses parts of it about 2.5 times.
- **rec-ak47 coherence:** the 150–1000 Hz coherence varies between 0.61 and 0.81, because a coherent noise source fades during that recording.

**Control scene against the recording.** Correlation, channel range:

| | SW + 150 ms coda | MB, 20 ms |
|---|---:|---:|
| rec-m16 `real` / `model` | 0.99 / 0.75–0.81 | 0.97–0.98 / 0.42–0.48 |
| rec-ak47 `real` / `model` | 0.99 / 0.71–0.77 | 0.94–0.97 / 0.48–0.59 |
| rec-steyr `real` / `model` | 0.99–1.00 / 0.62–0.69 | 0.99 / 0.86 |

**Delay against the scene.** The model's SW→MB delay at the source geometry is shorter than the measured one:

| Source | Measured | Model | Difference |
|---|---:|---:|---:|
| rec-m16 | 443 ms | 441 ms | −0.5 % |
| rec-ak47 | 344 ms | 332 ms | −3.5 % |
| rec-steyr | 1094 ms | 1039 ms | −5 % |

The files follow the scene.

**Detector.** Full pipeline, PILAR-V, each source's air temperature, detector settings of 27 Nov 2026. Errors are against the scene.

| File | Result | Azimuth / elevation / range error | b (m) | Category |
|---|---|---|---:|---|
| rec-m16 recording (306/20) | SW+MB | +1.0° / −0.4° / −1.8 % | 15.1 | small |
| rec-ak47 recording (306/20) | SW+MB | −2.1° / +1.4° / +3.2 % | 17.4 | medium |
| rec-steyr recording (764/30) | SW+MB | −2.1° / −1.8° / +2.6 % | 12.5 | big |
| `rec-m16_D060_b10_model` | SW+MB | +0.1° / −1.4° / +0.2 % | 9.9 | small |
| `rec-m16_D060_b10_real` | SW+MB | +1.0° / 0.0° / −1.9 % | 8.8 | small |
| `rec-m16_D100_b05_model` | SW+MB | +0.1° / −0.8° / −0.1 % | 4.7 | small |
| `rec-m16_D100_b05_real` | SW+MB | +0.6° / −0.1° / −1.0 % | 3.9 | small |
| `rec-m16_D300_b10_model` | SW+MB | +0.1° / −0.6° / −0.1 % | 9.1 | small |
| `rec-m16_D300_b10_real` | SW+MB | +0.4° / −0.4° / −0.7 % | 8.0 | small |
| `rec-m16_D300_b40_model` | SW+MB | +0.1° / +0.3° / −0.2 % | 39.0 | small |
| `rec-m16_D300_b40_real` | SW+MB | +1.6° / +0.2° / −3.8 % | 32.3 | small |
| `rec-m16_D306_b20_model` | SW+MB | +0.5° / −0.1° / −1.0 % | 17.6 | small |
| `rec-m16_D306_b20_real` | SW+MB | +1.1° / −0.5° / −2.3 % | 15.1 | small |
| `rec-m16_D600_b20_model` | SW+MB | −0.3° / −0.1° / +0.4 % | 19.0 | small |
| `rec-m16_D600_b20_real` | SW+MB | +1.2° / −1.0° / −2.5 % | 12.8 | small |
| `rec-ak47_D060_b10_model` | SW+MB | +0.3° / −1.2° / +0.6 % | 9.6 | medium |
| `rec-ak47_D060_b10_real` | SW+MB | −0.5° / +2.6° / +1.9 % | 10.2 | medium |
| `rec-ak47_D100_b05_model` | SW+MB | +0.4° / −0.7° / −0.5 % | 4.1 | medium |
| `rec-ak47_D100_b05_real` | SW+MB | −0.6° / +2.7° / +1.9 % | 5.5 | medium |
| `rec-ak47_D300_b10_model` | SW+MB | +0.3° / −0.2° / −0.9 % | 7.9 | medium |
| `rec-ak47_D300_b10_real` | SW+MB | −0.9° / +2.5° / +0.7 % | 10.2 | medium |
| `rec-ak47_D300_b40_model` | SW+MB | +0.4° / −0.1° / −1.2 % | 37.3 | medium |
| `rec-ak47_D300_b40_real` | SW+MB | −2.3° / +0.4° / −1.6 % | 37.1 | medium |
| `rec-ak47_D306_b20_model` | SW+MB | +0.3° / −0.1° / −0.6 % | 18.2 | medium |
| `rec-ak47_D306_b20_real` | SW+MB | −2.3° / +0.2° / +0.8 % | 20.4 | medium |
| `rec-ak47_D440_b20_model` | SW+MB | +0.2° / −0.2° / −0.8 % | 17.4 | medium |
| `rec-ak47_D440_b20_real` | SW+MB | −3.2° / −0.1° / −1.6 % | 17.0 | medium |
| `rec-steyr_D060_b10_model` | SW+MB | −0.2° / −2.9° / +0.3 % | 9.8 | big |
| `rec-steyr_D060_b10_real` | SW+MB | −0.4° / −1.6° / −4.5 % | 6.8 | big |
| `rec-steyr_D1000_b30_model` | SW+MB | 0.0° / −1.7° / −0.1 % | 25.9 | big |
| `rec-steyr_D1000_b30_real` | SW+MB | −8.9° / −3.1° / −2.4 % | 15.0 | big |
| `rec-steyr_D100_b05_model` | SW+MB | −0.1° / −2.6° / +0.1 % | 4.6 | big |
| `rec-steyr_D100_b05_real` | SW+MB | +0.5° / −0.5° / −1.9 % | 3.1 | medium |
| `rec-steyr_D300_b10_model` | SW+MB | −0.1° / −2.1° / 0.0 % | 8.9 | big |
| `rec-steyr_D300_b10_real` | SW+MB | −1.1° / −1.0° / −2.4 % | 5.6 | medium |
| `rec-steyr_D300_b40_model` | SW+MB | −0.1° / −2.1° / 0.0 % | 39.0 | big |
| `rec-steyr_D300_b40_real` | SW+MB | +0.8° / −5.1° / −7.6 % | 23.4 | big |
| `rec-steyr_D600_b20_model` | SW+MB | −0.1° / −1.9° / 0.0 % | 17.9 | big |
| `rec-steyr_D600_b20_real` | SW+MB | −0.9° / −3.7° / −2.2 % | 10.3 | big |
| `rec-steyr_D764_b30_model` | SW+MB | 0.0° / −1.9° / +0.2 % | 28.1 | big |
| `rec-steyr_D764_b30_real` | SW+MB | −1.1° / −0.6° / −3.0 % | 15.1 | big |

**Findings:**

1. **All 38 files are located.**
   - **`model`, all 38:** right calibre category; azimuth within ±0.5° and range within ±1.2 %.
   - **Elevation:** the `model` files read 1–3° low for rec-steyr. The merged ground reflection of the blast pulls the blast direction down; the rec-steyr recording itself reads −1.8°.
   - **`real`:** keeps its source's bias. Azimuth is within ±1.6° (rec-m16) and ±3.2° (rec-ak47); rec-steyr is within ±1.1° except 1000 m.
2. **Weak spots, all in the rec-steyr `real` files (its very strong, long terrain echo):**
   - **1000/30, azimuth −8.9°:** the 0.5 Pa blast arrives in a coda that is still about 20 dB above the noise, and the coda's echoes bend the blast's direction.
   - **300/40:** range −7.6 % and elevation −5.1°. At 600/20 the elevation reads −3.7°.
   - **100/5 and 300/10, calibre "medium" instead of "big":** these are the two smallest miss distances, where the SW amplitude was scaled up most.
3. **Synthesis changes made during this review:**
   - **The blast's own echoes now move with the blast** (the MB track is 200 ms instead of 100 ms). Before, rec-steyr's blast echo from behind stayed at its original time in every file, and the detector paired it as the blast (azimuth errors of 124–132°).
   - **The late SW coda keeps its recorded level** instead of scaling with the SW at the array. With the old scaling, the coda of the small-miss-distance scenes (×2.5–4.5) buried the blast, and rec-steyr 100/5 and 300/10 came out SW only.
   - **Effect on earlier files:** the rec-m16 and rec-ak47 `real` files were regenerated with both changes; their results moved by at most 2 % or 1.2°. The rec-ak47 100/5 file therefore no longer contains the 3× coda behind the earlier wrong-pairing case. The detector fix for that case stays.
4. **Detector changes made during this review** (`det_config.ini [detection]`), checked against the 9 Cipatat cuts, 20 C3GD clips, 12 Cadre clips and all synthetic files:
   - **`mb_max_angle_deg = 75`:** with an array, a blast is paired with a SW only if it arrives at most 75° from the SW direction. For a straight bullet the angle is acos(1/M), 25–70°; Cipatat and the synthetic files measure 28–64°. A blast echo from behind arrives 160°+ away.
   - **`mb_tail_min_local_prom_db = 10`:** with one SW, a candidate inside the SW echo tail must still stand at least 10 dB above the 20–60 ms before it. Coda bodies measure 5–9 dB.
   - **Effect:** Stage 1 is unchanged on every recording. Only the synthetic files that had failed change.

## Limits

- **One site per source:** the echo coda and the ground-reflection delay are those of the source position. The late coda keeps its recorded level and timing; a shooter at another distance or a different miss distance would change it in reality.
- **MB shape:** only its level and spectrum change with D, not its waveform or duration.
- **Truth is the model's:** arrival times, delays and Mach come from the generator's ballistic model fitted to the source.

## Reproduce

```
cd python
python util_gen_cipatat_synth.py                                    # rec-m16
python util_gen_cipatat_synth.py --shot 02 --scenes 306:20 100:5 300:10 300:40 440:20 60:10
python util_gen_cipatat_synth.py --shot 06 --scenes 764:30 1000:30 600:20 300:10 300:40 100:5 60:10
```
