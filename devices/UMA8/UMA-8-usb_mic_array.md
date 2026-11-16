# miniDSP UMA-8 v2 USB mic array

Everything the GSL project knows about the UMA-8 v2, in one place: components, geometry, how it is configured and recorded, and what it can and cannot do for gunshot location.

Files kept next to this one in `devices/`:

| File | Content |
|---|---|
| `UMA-8_v2_product_brief.pdf` | miniDSP product brief (specifications, header pin-out) |
| `Knowles_SPH1668LM4H-1_datasheet.pdf` | Knowles microphone data sheet, rev A (2015) |
| `UMA-8_usb_mic_array.png` | Photo of the board |
| `micArray_VF_v1.4.zip` | miniDSP firmware package: RAW and DSP firmware, DFU tools, Windows driver (see §4) |

User manual (online): https://www.minidsp.com/images/documents/UMA-8%20v2%20User%20manual.pdf

## 1. Components and specifications

### Board (miniDSP product brief)

| Item | Value |
|---|---|
| Processor | XMOS XVF3000 (multicore USB audio processor with embedded DSP) |
| Microphones | 7 × Knowles SPH1668LM4H MEMS, PDM output (PDM-to-I2S in the XMOS) |
| USB audio | UAC 2.0. Driverless on macOS and Linux (ALSA); Thesycon ASIO driver on Windows |
| Recording modes (firmware) | **8-channel RAW** (7 mics + 1 spare PDM port, centre header) **or** stereo with DSP |
| DSP firmware functions | beamforming (up to 20 dB), acoustic echo cancellation (up to 80 dB), noise suppression (up to 20 dB), de-reverb (up to 20 dB) |
| Resolution / sample rate | 24 bit at 11 / 16 / 32 / 44.1 / 48 kHz |
| Other I/O | I2S in/out header (J3); spare PDM mic #8 (CLK, DATA, 3.3 V, GND); XMOS JTAG (J4); UART, I2C (J2); 12 RGB LEDs |
| Power | USB bus powered (DC input option) |
| Size | 90 mm diameter; 14 mm high (20 mm with LED ring) |

### Microphone: Knowles SPH1668LM4H-1 (data sheet rev A)

| Parameter | Value (performance mode, 2.4 MHz clock, 1.8 V) |
|---|---|
| Type | digital MEMS, single-bit PDM, bottom port, omnidirectional |
| Sensitivity | −29 dBFS ± 1 dB at 94 dB SPL, 1 kHz |
| Digital full scale | 0 dBFS ≈ 123 dB SPL, i.e. about **40 Pa peak** |
| Acoustic overload point | **122 dB SPL** (10 % THD, 1 kHz), about **36 Pa peak** |
| THD | 0.1 % at 94 dB SPL; 1.6 % at 120 dB SPL |
| SNR | 65.5 dB(A), so self-noise is about 28.5 dB(A) |
| Frequency response | flat 200 Hz–10 kHz (+0.5 dB at 10 kHz), −1.6 dB at 100 Hz |
| Clock | performance mode 1.024–2.475 / 3.072–4.8 MHz; low-power mode 351–815 kHz |
| Supply | 1.62–3.6 V; 626 µA typical (performance), 236 µA (low power) |
| Temperature | −40 to +100 °C (absolute maximum) |

For comparison, the IM73A135 design-study mic overloads at 135 dB SPL (159 Pa) with about 7.5 dB less self-noise (`claude/im73a135-feasibility.md`).

## 2. Geometry (centre mic = origin)

**Radius in use: r = 42.5 mm.**

- ODAS gives 43 mm, rounded to the nearest mm, so the true value lies between 42.5 and 43.5 mm.
- A ruler measurement on the real board gave 42–42.5 mm; 42.5 mm is consistent with both.
- Still to confirm with calipers: opposite ring mics should be about 85 mm apart.

**Layout and numbering:** from the ODAS config for the miniDSP UMA-8 (introlab/odas, `config/odaslive/minidsp.cfg`). The miniDSP manual and product brief give no mic coordinates, and the manual's mic diagram is missing from the PDF.

**Arrangement:** 1 centre mic plus 6 mics on a circle, 60° apart (a regular hexagon). The mics are bottom-port and fire through the board, so all are at z = 0 (planar).

| Mic | x (m) | y (m) | z (m) | angle from +y |
|---|---|---|---|---|
| 0 (centre) | 0.0000 | 0.0000 | 0 | – |
| 1 | 0.0000 | +0.0425 | 0 | 0° |
| 2 | +0.0368 | +0.02125 | 0 | 60° |
| 3 | +0.0368 | −0.02125 | 0 | 120° |
| 4 | 0.0000 | −0.0425 | 0 | 180° |
| 5 | −0.0368 | −0.02125 | 0 | 240° |
| 6 | −0.0368 | +0.02125 | 0 | 300° |

Exact values: 36.806 mm = 42.5·cos 30°, 21.25 mm = 42.5·sin 30°.

**Derived for TDOA:**

- 4-mic configuration (below): the largest baseline is 73.6 mm, so the maximum TDOA is about 215 µs.
- All 7 mics: the largest baseline is 85 mm, so the maximum TDOA is about 248 µs.
- Adjacent ring spacing is 42.5 mm, so spatial aliasing starts above about 4 kHz.

**Caveats:**

- Numbering, channel order and rotation follow ODAS's convention. ODAS's `xmos.cfg` uses the same hexagon rotated 30° with a different order. Confirm the order on the real board by tapping each mic in RAW-firmware mode (8 channels; channel 8 is the spare PDM port).
- A uniform radius error does not change azimuth. It scales the in-plane slowness, so it mainly biases elevation: about 1 % radius error gives roughly 8° of elevation error near the horizon.

## 3. Configuration in GSL

`-mic_config=UMA8` (`python/det_config.ini` and `python/gen_config.ini`, section `[mic_config.UMA8]`) uses 4 of the 7 mics: #0 (centre), #1, #3 and #5.

- **Triangle:** the three ring mics form an equilateral triangle with 73.6 mm sides; aperture 73.6 mm.
- **`mic_positions`:** `0,0,0; 0,0.0425,0; 0.036806,-0.02125,0; -0.036806,-0.02125,0`
- **`channel_map = 0,1,3,5`:** for 8-channel RAW recordings (detector only).
- **`planar_source_side = above`:** a planar array cannot tell above from below its plane. This sets only the sign of the elevation (sources on the +z side, board lying flat looking up).
- **Generator:** output channels 0–3 = mics #0, #1, #3, #5.
- **Clipping:** `[calibration] sw_clip_pa.UMA8` sets the shockwave clip level used by Stage 1 (see §5).

## 4. Firmware and recording

**Firmware package `micArray_VF_v1.4.zip`** (miniDSP "micArray VF", PCB rev 0.6 or later):

| File | Use |
|---|---|
| `micArray_vf_raw_v1.3_up.bin` | **RAW firmware: 8 channels (7 mics + spare PDM), no DSP. The one GSL needs.** |
| `micArray_vf_spk_v1.4_up.bin` | DSP firmware: stereo out with beamforming, AEC, noise suppression, de-reverb; DOA over HID since v1.2 (azimuth 0–359°); I2S out on the header since v1.1 |
| `miniDSP_UAC2_DFU_Win/miniDSPUAC2Dfu.exe`, `miniDSP_UAC2_DFU_OSX/…` | DFU upgrade tool: Browse → firmware .bin → Start (30–60 s; replug if it stays in "Entering upgrade mode") |
| `Windows_Driver/miniDSP_UAC2_v4.82.0_2020-06-09_setup.exe` | Windows UAC2 / ASIO driver (v2.29.3 for XP/Vista also included) |

- With the RAW firmware the 4 blue LEDs light up.
- Reinstall the Windows driver after changing firmware.
- **Why RAW:** the DSP firmware's beamforming, noise suppression and de-reverb mix and filter the channels and destroy the timing between them.

**Recording:**

- **Sample rate:** 48 kHz, 24 bit (the highest the board offers).
- **`python/util_record_uma8.py`:** records all channels for `-t` seconds (default 4 s) to a WAV, 16 or 24 bit (`-bits`). 24 bit is captured as int32 and written as PCM_24. It looks for an input with ≥ 6 channels whose name contains "minidsp", "uma" or "vocalfusion", trying WASAPI first because MME often caps at 2 channels.
- **`python/util_trigger_record_uma8.py`:** listens continuously and saves a clip around every peak above a threshold.
  - Defaults: −12 dBFS, 0.5 s before and after, clip centred on the actual peak.
  - Output: all clips in one `uma8_events_<time>.wav` with a `.csv` index, or one file per event (`-split`).
  - Options: monitored channels `-mon`, stop after `-n` events or `-max_wait` seconds.
- **Own recordings (9 Nov 2026):** test clips in `python/work/` (`uma8_events_20261109_193533.wav`, 2 events; `uma8_events_20261109_194846.wav`, 1 event). Also `python/uma8_events_20261112_104318.wav` with plots. These are 8 channels at 48 kHz, int32, not gunshots, with no ground truth.

## 5. Suitability for gunshot location

### Clipped shockwaves
The digital full scale (about 40 Pa peak) and the overload point (about 36 Pa) are far below a shockwave's peak pressure near the bullet's path. So bullets passing within about 60–180 m (5.56 to 12.7 mm) clip the shockwave.

**How the pipeline handles it** (Stage 1/3, `python/project.md`, Known Limitations 16):

- **Stage 1** flags a clipped shockwave (`sw_clipped`) when either:
  - the flat top lasts at least `clip_flat_samples` samples, or
  - the peak reaches ≥ 90 % of `sw_clip_pa.UMA8`.

  It then estimates the true peak from the flat-top length (`dP_sw_unclipped_est`).
- **Stage 3** uses the measured peak as a lower bound, plus that estimate with a looser uncertainty (`dp_clip_sigma_log` = 0.5).
- **Stage 4** warns.

**Simulation** (hard clip at 36 Pa, 30 cases, 200/400 m, miss distance 10/30/60 m):

| Handling | Category right | Range RMS |
|---|---|---|
| Clip-aware | 24 of 25 located | 4.3 % |
| Clipped peak taken at face value | 10 of 25 | 5.7 % |

Bearing is unaffected by clipping. Real capsule overload (sigma-delta instability, decimation ringing) may be worse than a clean clip, so check with real shots.

### Small planar aperture
73.6 mm across and flat:

- **Azimuth:** fully determined.
- **Elevation:** poorly conditioned near the horizon.
- **Range and calibre:** the angle between shockwave and blast directions, which they need, is noisy.

### Simulation with the real mic values (16 Nov 2026)
**Setup:**

- Generator, 18 cases: 5.56 to 12.7, at 200–950 m.
- Mic model: 122 dB SPL overload, 40 Pa full scale, 65.5 dB(A) SNR, −1.6 dB at 100 Hz.
- 4 mics at 48 kHz, array 2 m high.

| Code | Located | Azimuth RMS (bearing < 20°) | Az ≤ 2° | Elevation RMS | Range within 10 % | Category right |
|---|---|---|---|---|---|---|
| Old Python | 18 / 18 | 3.8° (16 cases) | 8 | 17° | 12 of 13 given | 9 |
| New Python (15 Nov 2026) | 18 / 18 | 1.2° (15 cases) | 14 | 11° | 15 of 15 given | 12 |

- Every shockwave clipped on all 4 mics.
- **Failures:** three cases come out about 142° off:
  - 12.7 at 950 m and 7.62×39 at 300 m, in both versions (they also fail on the other arrays);
  - 5.56 at 200 m, in the new code only (a regression, not yet investigated).
- **Comparison:** the 0.2 m tetrahedron with IM73A135 mics gets an azimuth RMS of 0.44°, elevation 0.83° and category 15/16 on the same cases (`claude/array-geometry-design.md`).

**Verdict:** good for developing and testing the pipeline (azimuth, detection, range), not for the accuracy target (2° / 2° / 10 %). Elevation is limited by the flat board and calibre by clipping.

### Kabealo dataset (UMA-8 recordings by others)
`sound/Kabealo/` (R. Kabealo et al., Zenodo record 7004819): 40 mono recordings, the mean of the UMA-8 channels, at 9–27 m. 229 labelled shots, muzzle blast only (Raspberry Pi Zero W + UMA-8 v2, Eastern Florida State College range, 2021).

The dataset's 7 channels per recording are stored as separate files, and their relative timing is not physical:

- fixed offsets of 0.4–4 ms between channels, more than the 0.25 ms the array allows;
- or plane-wave fits at 1000–2500 m/s.

So only the mono mix is used, as a negative test set under the supersonic-only rule (`sound/Kabealo/metadata.md`).
