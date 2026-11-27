# VehicleNoise – metadata

Noise recorded by a PILAR-V-geometry 4-mic array mounted on a vehicle, on 7 Oct 2026 (08:01–09:08 UTC). **No gunshots.** Five conditions: engine off, engine idling, and driving at about 20, 40 and 60 km/h (speeds from the recorder's GPS).

This folder holds one 20 s cut per condition, taken from a steady stretch of a longer recording: the cut's band levels are within about 1 dB of the median for its condition. The 18 full-length recordings (13 min in total) and the full analysis are kept outside the repo.

## Files

Band levels: mean over the 4 mics of each mic's RMS, dB re 20 µPa, with FS = 1778 Pa (see Calibration).

| File | Condition | GPS speed (median) | Source recording | MB band 150–1000 Hz | SW band 1–4 kHz |
|---|---|---|---|---:|---:|
| `veh_engine-off_20s.wav` | engine-off | 0.5 km/h | 08:02:28 UTC, from 9 s | 60.2 dB | 51.7 dB |
| `veh_engine-idle_20s.wav` | engine-idle | 0.3 km/h | 08:04:28 UTC, from 27 s | 73.9 dB | 64.6 dB |
| `veh_20kmh_20s.wav` | 20 km/h | 19.4 km/h | 08:10:31 UTC, from 35 s | 88.3 dB | 78.1 dB |
| `veh_40kmh_20s.wav` | 40 km/h | 39.4 km/h | 08:59:00 UTC, from 27 s | 86.1 dB | 76.8 dB |
| `veh_60kmh_20s.wav` | 60 km/h | 57.2 km/h | 09:07:14 UTC, from 15 s | 90.1 dB | 78.9 dB |

Each WAV has a `.json` with the condition, source recording and cut start, mic positions and sensitivities, block temperature and the band levels.

## Format

| Property | Value |
|---|---|
| Channels | 4, mics 1–4 |
| Sample rate | 51 200 Hz |
| Sample format | PCM 24-bit: the recorder's 24-bit words, unchanged (no filtering or resampling) |
| Length | 20.0 s per file |
| Mic sensitivity | 8.8 mV/Pa (header value) |
| Geometry | the same as Cipatat: mics 1–3 on a 0.2055 m radius ring in the horizontal plane, mic 4 0.2412 m above the centre. Use `-mic_config=PILAR-V` (`python/det_config.ini`; the default there is `Tetrahedral-0,3`) |

## Calibration

- **Pa = WAV sample value (−1…1) × FS.**
- **FS = 1778 Pa** reproduces the levels the recording team computed (full scale 159 dB peak).
- A sound-level-meter cross-check reads about 3 dB lower than the array in every condition (meter LAeq 57.1 / 69.6 / 83.7 / 81.5 / 82.7 dB(A) for the five conditions). So FS may be nearer 1260 Pa, or the meter stood somewhere quieter.
- The Cipatat shockwave-based estimate is FS ≈ 1520 Pa (`../Cipatat/metadata.md`).
- **Treat absolute levels as ±3 dB.** Relative levels (between conditions, bands and mics) are exact.

## What the noise is made of (all 18 recordings)

| Condition | A-weighted | < 150 Hz | MB band 150–1000 Hz | SW band 1–4 kHz | 4–20 kHz |
|---|---:|---:|---:|---:|---:|
| engine-off | 58.8 | 70.1 | 60.1 | 50.7 | 45.4 |
| engine-idle | 72.4 | 100.4 | 74.1 | 64.8 | 49.4 |
| 20 km/h | 86.4 | 94.2 | 88.7 | 78.9 | 70.4 |
| 40 km/h | 84.3 | 107.0 | 86.9 | 77.7 | 65.9 |
| 60 km/h | 86.6 | 113.2 | 90.3 | 78.9 | 76.5 |

Values are L50 of 100 ms blocks (Leq for A-weighted), dB re 20 µPa.

- **Below 150 Hz:** at idle, one 40 Hz engine tone, coherent on all mics. At 40–60 km/h, wind: incoherent between mics, rising to 113 dB.
- **MB band:** about 30 dB above engine-off while driving.
  - At idle and 20 km/h it is mostly the vehicle's own engine and drivetrain noise, arriving from one direction: harmonics at 46–77 Hz and 160–250 Hz, coherence 0.7–0.9 between mics 1 and 4.
  - At 60 km/h wind adds to it: coherence drops to 0.4, and mic 2 reads about 6 dB above mic 4.
- **SW band:** about 78–79 dB at all three speeds. It is broadband and incoherent.
- **Steady:** L10 − L90 is 1–4 dB in the detection bands.
- **Headroom:** the loudest sample in any recording is −26 dBFS, so there is no clipping.

## Uses

- **Noise for tests:** add these cuts to the Cipatat shots, or to generator output, at matching levels. They share the Cipatat geometry, sample rate and sensitivity, so they mix sample for sample.
- **False-alarm test:** every event the detector reports here is a false alarm.
- **Indicative detection limits** (from the Cipatat detection margins, simple spherical spreading, ±40 %):
  - **Shockwave:** detection is not limited by this noise.
  - **Muzzle blast** (and so shooter bearing and range): found to about 200–400 m for 5.56 / 7.62 while driving. Heavy calibres reach about 650–950 m. Beyond 1000 m only stationary (engine off or idling).
