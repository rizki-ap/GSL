# C3GD gunshot dataset – metadata (20-clip sample)

Sample of the **Certus Caliber Classification Gunshot Dataset (C3GD) v0.2.0**:

- **Authors:** S. Gurny and R. Quinn, "Descriptor: Certus Caliber Classification Gunshot Dataset (C3GD)", arXiv:2606.18135, June 2026.
- **Source:** Zenodo record 22286299.
- **Licence:** CC BY 4.0. The files are copied unchanged under their original names.
- **Full set:** 12 112 mono clips, 18 calibres, 45 firearms, recorded at 4 outdoor events (USA, 2025–2026) by 12 recorder and phone types at 2–100 m.

The analysis of the whole set (format faults, clipping, label errors, map vs table geometry) is in `Dataset-online/dataset_report.md` §5 and the project doc `claude/c3gd-dataset-metadata.md`.

## Naming

`{ClassId}-{EventId}-{Platform}-{MicId}-{FileId}-{ClipId}.wav`, as in the original set. `labels.csv` gives per file:
- calibre, platform, cartridge, muzzle velocity;
- event, mic, recorder, distance / azimuth from the C3GD tables;
- content, the measured times, and the result of our Stage-1 classifier on the mono clip.

**Azimuth:** 0° = downrange, positive clockwise. Distances and angles are approximate: for several mics the C3GD table disagrees with its site maps.

## Format

- **Mono, 16-bit, 48 kHz.** Each clip starts about 0.1 s before the loudest > 7 kHz event (the clipper's trigger).
- **Clip length:** 1 s, except the `nj_farm` / `ny_gravel_pit` clips. These have 22 050 samples = **0.46 s**, with the trigger at ~46 ms (the clipper ran at a 22.05 kHz setting). Read them at 48 kHz; `duration_secs = 1` in the C3GD metadata is wrong for them.
- **Single microphone:** no direction finding.

## Why these 20

Picked from 181 analysed clips for development value: unclipped, clear content, calibre and recorder variety, plus a few deliberate hard cases.

| # | Content | Calibre | Mic, recorder | Distance, azimuth | SW→MB (measured) | Our Stage 1 (mono) |
|---|---|---|---|---|---:|---|
| 1 | SW + MB | 5.56×45 | bluebell, Comica | 84 m, 0° | 134 ms | SW only |
| 2 | SW + MB | .223 Rem | bluebell, Comica | 84 m, 0° | 114 ms | SW only |
| 3 | SW + MB | 6.5 Creedmoor | bluebell, Comica | 84 m, 0° | 112 ms | SW+MB |
| 4 | SW + MB | 7.62×39 | bluebell, Comica | 84 m, 0° | 113 ms | SW+MB |
| 5 | SW + MB (0.46 s clip) | 6.5 Creedmoor | JON, Galaxy Tab (phone) | 61 m, 34° (map: ~77 m, ~13°) | 65 ms | MB only |
| 6 | SW + MB (0.46 s clip) | 5.56×45 | JON, Galaxy Tab (phone) | 56 m, 27° | 42 ms | MB only |
| 7 | SW + MB (metal target) | 5.56×45 | PIXEL, Pixel 7 (phone) | 80 m, 0° | 83 ms | MB only |
| 8 | SW + MB | 7.62×51 | PIXEL, Pixel 7 | 80 m, 0° | 91 ms | MB only |
| 9 | SW + MB | 7×57 Mauser | PIXEL, Pixel 7 | 80 m, 0° | 102 ms | MB only |
| 10 | SW + MB, slow bullet (564 m/s) | 45-70 | PIXEL, Pixel 7 | 80 m, 0° | 52 ms | MB only |
| 11 | SW and MB merged (short range) | 5.56×45 | lilypad, Samson | 15 m, 45° | – | MB only |
| 12 | SW followed by echoes, occluded mic | 28 Nosler | acorn, MOVO DOM2 | 50 m, −17° | – | MB only |
| 13 | MB only (behind the shooter) | 5.56×45 | ERIN, DJI | 33 m, 143° | – | MB only |
| 14 | MB only | 7.62×51 | ERIN, DJI | 33 m, 143° | – | MB only |
| 15 | MB only, subsonic rifle | .300 BLK (200 gr, 323 m/s) | ERIN, DJI | 33 m, 143° | – | MB only |
| 16 | MB only, pistol | .380 ACP | ERIN, DJI | 33 m, 143° | – | MB only |
| 17 | MB only, revolver: impulsive blast | .38 Special | bluebell, Comica | 84 m, 0° | – | **SW only (false SW)** |
| 18 | .22 LR (near-sonic) | .22 LR | lilypad, Samson | 15 m, 45° | – | SW only |
| 19 | SW in strong wind noise (26 km/h) | 5.56×45 | calla, AKG C44 | 84 m, 0° | – | none |
| 20 | Clipped, with sign-flip glitches (0.46 s clip) | 5.56×45 | CAROL, Tascam | 50 or 100 m, 0° | – | MB only |

**Measured times:**
- **SW:** first sample above 30 % of the 2–8 kHz envelope peak.
- **MB:** onset of the 150–1000 Hz envelope's largest peak more than 30 ms after the SW.
- Both are approximate (±2 ms).

## Uses

- **SW+MB pairs (1–10):** our mono Stage-1 classifier finds both in only 2 of these 10.
  - **1–4:** a clean shockwave with a ~50 ms echo tail, then the blast. The classifier labels the SW as MB, or misses the blast.
  - **5–10:** the phones' SWs fail the rise / crest tests.
  - These are the clips to tune single-channel SW/MB classification on.
  - The delays are usable for checking the pairing, but not for range checks (geometry uncertain, bullet speed at the target unknown).
- **MB-only negatives (13–17):** rifles behind the shooter, a subsonic rifle, a pistol, and a revolver whose blast is impulsive enough to pass as a SW (17).
- **Short-range and difficult cases (11, 12, 18–20):** merged SW/MB, echoes, .22 LR, wind noise, and a clipped / glitched recording. Most of the C3GD set looks like 20, so the detector should at least not crash or report garbage on it.
- **Calibre variety for classification:** 5.56, .223, 6.5 CM, 7.62×39, 7.62×51, 7×57, 45-70, 28 Nosler, .300 BLK, .380, .38, .22 LR.
