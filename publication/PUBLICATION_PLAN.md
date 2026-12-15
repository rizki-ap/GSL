# Publication plan (December 2026)

Status of the paper drafts in `publication/` and the plan for the publications this work can support. Drafts were last updated on 5 Dec 2026. Each draft ends with its own pre-submission checklist; this file collects the plan and the blocking items.

Authors on all drafts: Rizki Ardianto (edes), Denny Darlis, Saladin Prawirasastra (bibin), Telkom University.

---

## 1. Blocking items for every paper

1. **Permission to publish the Cipatat recordings.** They come from a military test range. Obtain written permission to publish results, sensor details and the site name, or anonymise them.
2. **Patent decision first.** Anything published before a patent filing cannot be patented. Decide on the patent (notes in the Claude project, `claude/patent-notes-2026-12.md`) before submitting any paper or making the repository public.
3. **Independent test data.** The detector's Stage-1 thresholds and the generator's far-field blast shape were tuned on the Cipatat development set. Reviewers will call development-set numbers optimistic; held-out shots (new recordings or a second site) are needed.
4. **Regenerate all numbers from one tagged commit** and archive the logs; the drafts transcribe results from `python/project.md`, `sound/*/metadata.md` and `verilog/docs/`.

---

## 2. The six planned publications

| # | Publication | Core claim | Draft | Readiness | Target venues (check quartile on SJR before choosing) |
|---|---|---|---|---|---|
| 1 | **Drag-aware single-array ranging** | Constant-speed range formula = PILAR vector form; exact range equation with drag; always overestimates (34 % vs 3.6 % RMS on real data); joint range + calibre fit from published ballistics | `Paper-Ranging.md` | Nearly ready: needs one-pass rerun, held-out shots, same-data baseline | Applied Acoustics, JASA, IEEE Sensors Journal, Measurement |
| 2 | **Real-time FPGA architecture** | Continuous classifier, event-triggered band-weighted correlation jobs (0.71 ms), bit-exact, 100 MHz on Cyclone V | `Paper-Detector.md` (§4, §7.3–7.5) | Needs the board run (Milestone C) | IEEE TCAS, IEEE TIM, Microprocessors and Microsystems; FPL/FPT conferences |
| 3 | **Physics-based generator validated on test-range recordings** | Analytic generator with drag, far-field blast, ground reflection, noise and ADC model; validated on real multichannel shots | `Paper-Generator.md` | Needs the blast-level fix and repeated validation | Applied Acoustics, JASA |
| 4 | **Muzzle-blast directivity letter** | W(θ) = W₉₀(1 + e cos θ)³ reproduces measured directivity within ~1 dB; per-weapon charges from published emission data | none yet (results in Claude project doc `claude/mb-source-calibration.md`) | Almost ready; quickest win; independent of the Cipatat permission | JASA Express Letters or similar |
| 5 | **Error budget and low-cost array design** | Per-pair TDOA budget (front-end phase, coupling corner, ADC skew, MEMS phase spread) linked to bearing and range; 0.2–0.5 m MEMS tetrahedra meet the targets in simulation | `Paper-Detector.md` §5 + Claude project docs | Simulation done; add the IM73A135 phase-spread term | Conference or Sensors |
| 6 | **Shot assembly in bursts and echoes** | Pairing at the common SW→MB delay plus echo-tail rules finds every round at 800 rpm; PHAT fails on common-mode noise | `Paper-Detector.md` §3.2, §7.8 | Could stand alone as a conference paper or be merged into #1 | Conference |

**Suggested order:** #4 → #1 → #2 (after board run) → #3 (after blast fix); #5 and #6 as conference papers along the way.

**Avoid overlap:** #1, #2 and #3 share data. Each must cite the others and not repeat result tables. When #1 is submitted, shorten the range sections of `Paper-Detector.md` (§2.4, §3.4, §7.1, §7.6) and cite #1 instead.

**Q1 assessment (Dec 2026):** not yet for either long draft. The detector/ranging work is closest; the generator needs its blast fixed first.

---

## 3. Draft status

### 3.1 `Paper-Ranging.md` (paper #1)

Done:
- Equivalence proof, validity bracket, conditioning (Table 1).
- Exact range equation with drag (eq. 5) and closed-form bias (eq. 6); verified numerically.
- Bias table with perfect inputs (Table 3), ballistic library (Table 2), detection and reporting bounds.
- Real-data results (Tables 5–8), comparison with Lo & Ferguson 2012, Ferret, Cheinet & Broglin, Ferguson 2007.

Still to do:
- Rerun Table 6 in one pass from a tagged commit; add per-shot values (mean and worst are `[ ]`).
- Held-out shots.
- Baseline on the same shots: the scalar form with Method-A Mach and amplitude-based miss distance, and Lo & Ferguson's power-law drag model with our library.
- Figure of the bias (eq. 6) against range and miss distance; per-shot bar chart.
- Renumber references in order of first appearance ([23]–[27] appended).

### 3.2 `Paper-Detector.md` (papers #2, #5, #6)

Done:
- Full system description, error budget, real and synthetic results, FPGA implementation results.
- Related work and discussion updated with the literature of 4–5 Dec 2026 (references [33]–[54]); rise-time paragraph rewritten using Bass 1987.

Still to do:
- Board run (Milestone C) and Table 14 on hardware.
- Field trial with the project's own array (Tables 18–19 are `[ ]`).
- Regenerate Fig. 1 with the current pipeline.
- Per-channel onsets and `local_prom` in the hardware event record.
- Fix the code-availability statement (RTL currently git-ignored).
- Split into papers #2/#5/#6 once #1 is out; renumber references.

### 3.3 `Paper-Generator.md` (paper #3)

Done:
- Rewritten on 4 Dec 2026 to match the code: Whitham with bullet length, drag, Kinney–Graham blast with far-field shape, ground reflection, three-stage pipeline.
- Validation moved to Cipatat with real numbers (Tables 3–6); muzzle-blast source check (§5.4).

Still to do:
- Implement per-calibre W₉₀ and directivity; repeat Table 3's blast columns; quantify the far-field excess.
- Pool spectral results over all shots (Table 4 has `[ ]`); closest-point-of-approach timing comparison.
- Obtain the recorder's input range (amplitude scale is an estimate, ±3 dB).
- Regenerate Figs. 3–4; measure runtime.
- Read refs [13] and [14] in full; renumber references.

---

## 4. Reference collection

- `publication/reference/citation.md`: full citations of all 67 files, with which draft cites each.
- `publication/reference/Readme.md`: usage notes per reference.
- Still to obtain: ISO 17201-1/-2 (needed for #4), Weber 1939, Westine 1969; optional extras listed in the hand-off file.
