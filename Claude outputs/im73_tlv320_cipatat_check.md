# IM73A135 + TLV320ADC6140 on Cipatat-level gunshots (23 Nov 2026)

Question: if the gunshots are as loud as in the Cipatat recordings, what do an Infineon IM73A135 mic and a TI TLV320ADC6140 ADC make of them? Do they clip, and can the detector still locate the shooter?

## Model (from the datasheets)

| Stage | Model |
|---|---|
| Input | The 9 Cipatat development recordings (01–06, 15, 16, 17), converted to Pa with FS = 1520 Pa (±3 dB, see `claude/cipatat-dataset-metadata.md`). Upsampled to 409.6 kHz. |
| IM73A135 response | Typical curves (datasheet Fig. 2 and 3): flat to 10 kHz, +4 dB at 20 kHz, **ultrasonic resonance +26 dB at 34 kHz**, then +13…+19 dB to 80 kHz. Built as a minimum-phase FIR. LFRO 20 Hz. Sensitivity −38 dBV/Pa. |
| IM73A135 overload (normal mode) | Smooth limiter fitted to the datasheet THD points: 1 % at 132 dB and 10 % at 135 dB SPL. The output saturates at **≈ 122 Pa** (1.53 V peak differential); compression starts at about 110 Pa. |
| TLV320ADC6140 | 0 dB gain, 2 Vrms differential full scale = 2.83 V peak = **224.7 Pa**. 192 kHz output (≥ 100 kSPS), linear-phase decimation, 24-bit. DRE and AGC off. ADC noise (113 dB DR) and mic self-noise (21 dB(A)) are far below the recordings' own noise. |
| Fast-front stress case | The Cipatat input stops at 25.6 kHz, so it cannot excite the 34 kHz resonance. An ideal N-wave with a 2–10 µs front does excite it: through the mic response its peak grows **+8 to +11 dB** (+3 dB for a 20 µs front). The stress case therefore lowers the overload ceiling by 10 dB, to ≈ 38 Pa. |

## Is it clipped?

| Shot (miss distance) | SW peak in (Pa) | Out, nominal (Pa) | Mic compressed? | ADC clipped? |
|---|---:|---:|---|---|
| 01 M16 (20 m) | 108 | 117 | slightly | no |
| 02 AK47 (20 m) | 147 | 122 | **yes** | no |
| 03 Dragunov (10 m) | 83 | 94 | no | no |
| 04 MINIMI burst (30 m) | 253 | 123 | **yes** | no |
| 05 AX338 (35 m) | 61 | 67 | no | no |
| 06 STEYR 12.7 (30 m) | 156 | 122 | **yes** | no |
| 15 AK47 (20 m) | 123 | 120 | **yes** | no |
| 16 M16 (24 m) | 88 | 103 | no | no |
| 17 AK47 ×5 (4 m) | 417 | 125 | **yes, hard** | no |

- **The ADC never clips.** The mic saturates at about 122 Pa, which is 5 dB below the ADC's 225 Pa full scale. 0 dB gain is the right setting.
- **The mic compresses the shockwave peak in 6 of 9 shots** (01 only slightly). With real fast fronts (stress case), all 9 are compressed.
- The output peak is sometimes above the input peak (01, 03, 16) because the mic's response rises by +1 to +4 dB at 10–20 kHz.
- **The muzzle blast is never affected.** Its peaks are 1–17 Pa (17 Pa at 88 m in rec-ak47-3), far below 110 Pa.
- **Waveform** (see `im73_tlv320_shot02.png`): the N-wave keeps its front, its zero crossing and its duration T_N. Only the top of each peak is flattened.

## Can the detector still locate the shooter?

Python detector at the Nov 2026 settings. Each shot was run with its own air temperature, the PILAR-V geometry, full scale 224.7 Pa, and the clip level set to the mic ceiling (`sw_clip_pa` = 120 Pa, or 38 Pa in the stress case). Errors are against the Cipatat reference values. The table covers 17 events, because rec-minimi is a 5-round burst and rec-ak47-3 has 5 shots.

| Run | Located (SW+MB) | SW only | Missed | Azimuth RMS | Elevation RMS | Range RMS (excl. 17) | Shot-17 range | Category right |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| A: Cipatat original, 51.2 kHz | 17 | 0 | 0 | 1.8° | 1.2° | 3.5 % | +11 to +17 % | 17/17 |
| B: ideal 192 kHz, no mic model | 14 | 3 | 0 | 2.0° | 1.2° | 6.5 % | +12 to +17 % | 14/14 |
| C: IM73 + ADC6140, 192 kHz | 16 | 1 | 0 | 2.0° | 1.2° | 3.8 % | +15 to +20 % | 16/16 |
| E: as C, decimated to 51.2 kHz | 16 | 1 | 0 | 1.9° | 1.2° | 3.8 % | +13 to +19 % | 16/16 |
| D: stress, 192 kHz | 13 | 1 | 3 | 2.2° | 1.2° | 5.0 % | +12 to +14 % (2 shots) | 9/13 |
| F: stress, decimated to 51.2 kHz | 13 | 1 | 3 | 2.1° | 1.2° | 4.6 % | +15 to +17 % (2 shots) | 9/13 |

**Answer: yes.** With the nominal model, the detector locates every shot as well as on the original recordings:

- **Direction:** azimuth and elevation are unchanged within 0.2°.
- **Range:** within 0.3 points of the original RMS.
- **Category:** every calibre category is still right.
- **Clip handling:** the detector flags the clipped shockwaves and treats their peaks as lower bounds, as designed.
- **The one loss:** round 3 of the rec-minimi burst comes out SW only. Its blast falls in the previous round's echo tail, which makes it a marginal case.

**Stress case (realistic fast fronts):**

- **Direction and range still hold:** azimuth 2.1–2.2° RMS, range 4.6–5.0 % excluding rec-ak47-3.
- **Calibre suffers:** 4 of 13 come out "small" instead of "medium". The flattened peak understates the shockwave amplitude that the calibre fit uses.
- **Very close passes are missed:** 3 of the 5 rec-ak47-3 shots (4 m miss distance, about 400 Pa) are not detected at all. A 400 Pa N-wave flattened at 38 Pa no longer passes the shockwave classifier's crest and rise tests.

**Sample rate:** running the detector directly at 192 kHz (B) lost 3 blasts in the rec-minimi burst, even with no mic model. Its thresholds were tuned at 51.2 kHz. With the mic model it lost 1 at either rate (C, E). The FPGA plan already decimates to about 50–100 kHz before detection; keep it that way, or retune the thresholds for 192 kHz.

## Recommendations

1. **Keep the TLV320ADC6140 at 0 dB gain.** The mic, not the ADC, sets the limit, with 5 dB of ADC headroom left over.
2. **Damp the 34 kHz resonance acoustically** with a mesh, felt or foam over the port, or a small acoustic low-pass in the housing. This removes most of the stress-case overshoot.
   - It could also be cut electrically after the mic, but the overload happens on the membrane, before any electronics, so an electrical filter doesn't prevent it.
3. **When the shockwave is clipped, take the calibre mainly from T_N** (and the shockwave–blast delay), not from the peak. T_N survives clipping; the amplitude term is what flips 7.62 to "small".
4. **For very close passes** (miss distance under about 5 m), relax the crest and rise tests when the shockwave is flagged as clipped, so a flat-topped N-wave still counts as a shockwave.
5. **Measure it.** Record one real shockwave, or a spark N-wave, with the IM73A135 evaluation board (about $75). That gives the true overshoot and the overload behaviour, which are the main unknowns in this model.

## Caveats

- **Input:** the Cipatat signals are band-limited to 25.6 kHz and already include the PILAR-V sensor's own response.
- **Calibration:** FS is 1520 Pa ±3 dB. A lower true FS would mean less clipping.
- **Overload model:** a symmetric, memoryless limiter fitted to two THD points. The real mic's asymmetry and recovery after overload are not modelled.
- **Response:** the resonance comes from the typical curve; parts vary.
