Sound Dataset from multiple gunshot for Algorithm development

- https://cadreforensics.com/audio/download/
- https://zenodo.org/records/7004819
- https://data.jrc.ec.europa.eu/dataset/011799a6-80c1-4416-ae15-17116e2fc32f#description

- https://zenodo.org/records/22286299 (C3GD)

- Kabealo (Zenodo record 7004819) collection setup : https://www.sciencedirect.com/science/article/pii/S235234092300210X


## Folders (Nov 2026)

| Folder | Contents |
|---|---|
| `Cipatat_ori/` | PILAR-V test-range recordings, 4 ch, 51.2 kHz, 5.56 mm to 120 mm at 88-1470 m, named `rec-<weapon>_audio_4ch_cut.wav`. See `Cipatat_ori/metadata.md` |
| `Cipatat_clean/` | Clean (noise- and reverberation-free) synthetic twins of the Cipatat development recordings. See `Cipatat_clean/metadata.md` |
| `Cipatat_synth/` | Cipatat shots 01 (5.56), 02 (7.62×39) and 06 (12.7) moved to new shooter and miss distances (60–1000 m, 5–40 m), two ways (`real`: the recorded events rescaled; `model`: the generator), with noise spliced from the same recording; JSON ground truth. See `Cipatat_synth/metadata.md` |
| `Cadre/` | Sample of the Gunshot Audio Forensics Dataset (cadreforensics.com): M16 shots, experiment 17 A/B. See `Cadre/metadata.md` |
| `Kabealo/` | Edge-collected gunshot audio by R. Kabealo et al. (Zenodo record 7004819, zenodo.org/records/7004819): 40 mono recordings, AR-15 / Glock 17 / .38 / 12 gauge at 9-27 m, 229 labelled shots; muzzle blast only (detection and classification tests). Named after its collector, since several datasets come from Zenodo. See `Kabealo/metadata.md` |
| `NIJ/` | AR-15 and .308 shots at 500 kHz, 12 mics on a 3 m semicircle around the gun (NIJ grant 2014-DN-BX-K034). See `NIJ/metadata.md` |
| `C3GD/` | 20 clips of the Certus Caliber Classification Gunshot Dataset (C3GD v0.2.0, Gurny & Quinn 2026, CC BY 4.0): mono 48 kHz, 12 calibres at 15-84 m. Includes 10 shockwave + blast pairs, blast-only negatives, and hard cases (wind, clipping, a false SW). See `C3GD/metadata.md` |
| `VehicleNoise/` | No gunshots: noise of a PILAR-V-geometry 4-mic array on a vehicle, engine off / idle / 20 / 40 / 60 km/h, 20 s per condition, 4 ch, 51.2 kHz. For noise-robustness and false-alarm tests. See `VehicleNoise/metadata.md` |
