# GSL project — hand-off, December 2026

Summary of the work done with Claude from late November to 13 December 2026, the state the repository is in, the rules that apply, and what is left. Companion files:

- `publication/PUBLICATION_PLAN.md` — the papers: plan, status of each draft, what each still needs.
- `Claude outputs/TODO-2026-12.md` — the technical backlog (Python, Verilog, generator, hardware).
- Patent notes are **not** in the repo on purpose (see section 8).

---

## 1. Standing rules

| Rule | Detail |
|---|---|
| Deletion | Ask Edes before deleting or moving anything. |
| Naming in the repo | Names of the original sensor maker, the recorder format and the country of origin may appear only **outside** the GitHub repo folder. Inside it, use "PILAR-V" and "Cipatat" only. |
| Hardware | There is no board on hand, only pictures. Do not ask for hardware checks. |
| Privacy | Edes's e-mail address is private. |
| Accuracy targets | Stationary is the default unless a moving platform is stated. |

**Accuracy targets (RMS, 1 Dec 2026)**

| Installation | Azimuth | Elevation | Range |
|---|---|---|---|
| Stationary (default) | 2° | 3° | 10 % |
| Moving (vehicle) | 5° | 5° | 15 % |

**Project limits:** outdoor only; supersonic bullets (Mach ≥ 1.1 at shock emission); calibre ≤ 12.7 mm; range 50–1000 m (closer = friendly); bursts ≤ 600 rpm; array 2.0 m and gun 1.5 m above ground by default. Full list: `python/project.md` and the Claude project doc `claude/gunshot-project-rules.md`.

---

## 2. Repository state

**Last commit known to Claude:** `403eeea` ("change name"), pushed, local = origin. Later edits (papers, reference folder) were written to the working tree; check `git status` before the next commit.

### 2.1 `verilog/` reorganisation (3–4 Dec 2026)

Board-independent layout:

```
verilog/
├── rtl/        all RTL and det_cfg_<fs>.vh
├── rom/        coefficient ROMs ($readmemh)
├── model/      bit-true Python models and ROM generators
├── sim/        testbenches, check scripts, one Makefile   <- run here
├── syn/        Quartus scripts, gsl_mm_hw.tcl
├── boards/     de10_standard/, de10_nano/
└── docs/       specifications, SIMULATION.md, implementation_report.md
```

Module renames: `s1fe_top → det_top`, `s1_stream/cand/feat → det_stream/cand/feat`, `s1_tail → sw_tail`, `s1_ram → det_ram`, `fe_cond → filt_cond`, `hb_dec2 → filt_hb_dec2`, `mb_decim → filt_mb_dec5`, `cap_ring → ring_cap`, `gcc_engine/gcc_loader/xspec/xspec_unit/peak_search → xc_engine/xc_loader/xc_xspec/xc_xspec_unit/xc_peak`, `fft2048 → fft_2048`, `fft2048_bfly → fft_bfly`, `fft2048_twiddle_rom → fft_twiddle_rom`, `gsl_replay_dma → replay_dma`. ROMs, models, check scripts and testbenches were renamed to match.

Verified after the reorganisation: `make core` outputs byte-identical to the old layout on 4 recordings; `make soc` passed, including the overflow test. `sim/Makefile` targets: `roms romcopy fft xc det det-all det-compare core core-compare soc all clean`.

### 2.2 Open repository issues (flagged, not changed)

| Issue | Where | Suggested action |
|---|---|---|
| RTL and models are ignored (`rtl/*`, `model/*` in `verilog/.gitignore`) but older commits still contain the old RTL | `verilog/.gitignore`, git history | Decide public or private; if private, history needs rewriting before publishing the repo |
| The detector paper says the RTL is public | `publication/Paper-Detector.md` §10 | Change the wording or publish the RTL |
| Two Claude project docs copied into the `verilog/` root (`fpga-processor-partition.md`, `quartus-syn-review.md`) | `verilog/` | Move to `verilog/docs/` (ask first) |
| Root `README.md` has a product link that breaks the naming rule | `README.md` line 5 | Edes to decide |
| Online implementation-report doc and `docs/img` architecture PNG still use old module names | Claude Doc, `verilog/docs/img` | Update |
| Paper drafts are git-ignored (`publication/.gitignore`: `Paper*.md`) | `publication/` | Keep a backup outside git |
| Older paper copies exist: `publication/Paper-Detector-1.md`, `Claude outputs/Paper-Generator.md`, `Claude outputs/Paper-Ranging.md` | — | The current drafts are the ones in `publication/` (5 Dec 2026) |

### 2.3 ADC interface (DE10-Standard GPIO header)

AD7606B in serial mode. Pins from `GPIO[10]` (PIN_AG1, header pin 13, CS) to `GPIO[24]` (PIN_AE9, header pin 27, GPS PPS); clock `CLOCK_50` on PIN_AF14. The `adc_if` module and the `gsl_top` ADC ports are **not written yet**.

---

## 3. Key results (where the numbers come from)

Sources: `python/project.md`, `sound/*/metadata.md`, `verilog/docs/implementation_report.md`, Claude project docs.

**Reference detector, Cipatat development set (PILAR-V sensor, 9 recordings, 88–764 m)**

| Quantity | Result |
|---|---|
| Rounds found | all (MINIMI burst 5/5 at ~800 rpm, 88 m sequence 5/5) |
| Azimuth | 2.28° RMS (target 2°, slightly over) |
| Elevation | 2.0° RMS (earlier check) |
| Range, 8 recordings at 300–764 m | 3.6 % RMS (constant-speed formula: 34 % RMS) |
| Range, 88 m sequence | +11 to +17 % |
| Calibre category / class | 9/9 / 9/9 (Stage 3) |
| Synthetic distances (38 files) | all located; range −7.6 to +1.9 % |

**FPGA (Cyclone V, DE10-Standard):** bit-exact against the Python models at every level; same shots as Python on 8/9 real and 36/38 synthetic files; 21,979 ALMs (52 %), 374 M10K, 25 DSP; timing met at 100 MHz (≈104 MHz Fmax); DE10-Nano meets 80 MHz; correlation job 0.71 ms. Not run on a board yet; processor software (Milestone C) not written.

**Generator vs Cipatat:** shockwave shape r = 0.82–0.94, unfitted peak within ±20 % on 6/9, Whitham duration within ~7 %, shock-to-blast delay 5.1 % RMS with drag; blast shape median r 0.86 with the far-field shape; **blast level 2–80× too strong** (Kinney–Graham extrapolated).

---

## 4. Findings from this period

### 4.1 Exact range equation with drag (verified)

For a decelerating bullet:

d = [c·Δt − x·(1/Mₑ − 1/M̄)] / (1 − m̂·ŝ)

x = path length to the shock emission point, Mₑ = local Mach there, M̄ = mean Mach over the path. Verified to 1×10⁻¹³ on 3,847 random geometries with `gs_gen_physic.shock_geometry_drag`. The correction is always positive with drag, so the constant-speed formula always overestimates range (perfect inputs, 10 m miss: 5.56 +10.7 % at 200 m, +106 % at 600 m; 12.7 +50 % at 1000 m). Equivalent in substance to Lo & Ferguson 2012 eqs. 20–22, but in closed form in the measured vectors.

### 4.2 Muzzle-blast source level and directivity (Claude project doc `claude/mb-source-calibration.md`)

- Against the Dutch defence emission data, Beck 2011 and Hirsch 2013: the generator's 2 g charge matches 7.62 mm and .338 at 90° within ~1 dB, is 4–9 dB too strong for 5.56 mm and 10–17 dB too strong behind the shooter.
- Directivity model W(θ) = W₉₀ (1 + e_W cos θ)³ reproduces Hirsch's 30·lg(1 + e_W cos θ) rule within ~1 dB; fitted e_W 0.46–0.66 (rifles, MGs), 0.2–0.3 (braked sniper rifles), −0.11 (Barrett).
- Proposed per-calibre W₉₀: 5.56 ≈ 0.4–0.8 g, 7.62×51 ≈ 1.5 g, .338 ≈ 1.6 g, 12.7 ≈ 8 g. **Not implemented.**

### 4.3 Shockwave level and rise time

- Sadler 1998 measured 5.56 shocks 5–10 dB below the generator's Whitham level (150/142/134 dB p-p at 1/7/22 m); possibly their 125 kHz bandwidth. Check against Stoughton 1997.
- Bass 1987: real rise times are 2–18 µs for 40 Pa–2.8 kPa shocks, so the Stage-1 limit of 0.10 ms only risks rejecting shocks weaker than ~40 Pa (miss distance > ~100 m). Tested so far to 60 m.

### 4.4 IM73A135 data sheet (Claude project doc `claude/im73a135-feasibility.md`)

Matches the earlier model (±1 dB sensitivity, 135 dB SPL AOP, 21 dB(A) self-noise). New: low-frequency cutoff 20 Hz typ., group delay 52 µs at 250 Hz; the tolerance implies a cutoff of ~13–27 Hz between parts, i.e. **23–48 µs group-delay spread at 300 Hz** on blast TDOAs, far above the 3 µs error-budget allocation. Needs per-channel phase calibration or matched parts; prefer the 300–3000 Hz blast band.

---

## 5. Literature

- `publication/reference/` holds 67 items; `citation.md` gives the full IEEE citation of each, by topic, with the drafts that cite it (G/D/R); `Readme.md` gives one-line usage notes.
- Not cited anywhere (deliberately): Zhang 2020, Sanders, Aravindaguru 2019, Simon 2004 (SenSys), Nesar 2024, Maher 2008, Cler 2003, Xue 2019, Steward 2012, the Peutz shotgun report.
- Still to obtain: ISO 17201-1/-2; Weber 1939 thesis; Westine 1969; optionally Raspet 1998 (*Handbook of Acoustics*), Embleton 1996, Albert & Liu 2010, Gershman & Böhme 1997, Schmidt/Gion/Fansler 1980, Rasmussen 2010.
- Most important prior art: Lo & Ferguson 2012 and Ferret (Bédard & Paré 2003) for ranging; Lédeczi 2005, Völgyesi 2007, Sallai 2011 for the FPGA design; Hirsch 2013 for directivity.

---

## 6. Publications

See `publication/PUBLICATION_PLAN.md`. Three drafts exist (`Paper-Generator.md`, `Paper-Detector.md`, `Paper-Ranging.md`, all updated 5 Dec 2026); six publications are planned.

---

## 7. What is left (short list)

Full backlog with details: `Claude outputs/TODO-2026-12.md`.

1. **Cipatat publication permission** — blocks every paper using it.
2. **Ranging paper:** one-pass rerun of Table 6 with per-shot values; held-out shots; Lo & Ferguson baseline; bias figure.
3. **Generator:** implement per-calibre W₉₀ and directivity; repeat the validation.
4. **Detector code:** closure retry with secondary peaks (Python) + two peaks per pair from `xc_peak` (Verilog); microphone phase calibration; adaptive rise limit.
5. **Hardware:** `adc_if` and `gsl_top` ADC ports; Milestone C processor software; board run.
6. **Repository hygiene:** items in section 2.2.
7. **Patent:** decide before submitting any paper (section 8).

---

## 8. Patent (notes kept outside the repo)

Possible patent candidates were discussed on 9 Dec 2026. The notes are kept **only** in the Claude project (`claude/patent-notes-2026-12.md`) and in the chat outputs, not in the repo, because writing them into a repository that may be public would itself be a disclosure. Key point: file before submitting any paper and before making the repo public; check what is already public on GitHub.

---

## 9. Working notes for the next session

- The repo is on Edes's computer (`D:\GitHub\GSL`), reached through the device bridge. Stage files to read them; write back with `expectedMtimeMs`; re-stage and compare MD5 after every write.
- Makefiles in the repo are write-protected on the device: deliver them as files with a "THIS FILE GOES TO" header.
- Claude project docs hold the long-lived notes: `gunshot-project-rules.md`, `mb-source-calibration.md`, `im73a135-feasibility.md`, `fpga-processor-partition.md`, `array-geometry-design.md`, `bullet-library.md`, dataset metadata docs.
- Web search was disabled for the organisation during this period; DOIs were taken from the PDFs themselves.
