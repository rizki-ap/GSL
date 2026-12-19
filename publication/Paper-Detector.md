# Two-Event Acoustic Gunshot Detection and Shooter Localization with a Single Tetrahedral Array: Algorithms and Real-Time FPGA Architecture

> **Draft status (4 Dec 2026).** Companion to Paper 1 (`Paper-Generator.md`), which covers signal generation. This paper covers the detection side of the repository at commit `403eeea` (after the board-independent reorganisation and module renames of 3–4 Dec 2026): the Python reference detector (`python/gs_det_*.py`, `det_config.ini`) and the FPGA implementation (`verilog/`, summarized in `verilog/docs/implementation_report.md`).
> **Results** in Section 7 are transcribed from the repository's verification logs and analysis notes (`python/project.md`, `sound/*/metadata.md`, `verilog/*/readme.md`, `verilog/docs/implementation_report.md`). Regenerate them from a tagged commit before submission.
> **Literature (4 Dec 2026).** Related work, the discussion and the limitations now cite the references added to `publication/reference` (compact FPGA prior art, shockwave detection and rise time, loop-consistency checks, calibre and range from the shockwave, accuracy benchmarks).
> **Real recordings.** Section 7 now includes test-range recordings made with a PILAR-V sensor (Cipatat dataset). A field trial with the project's own array has not been made; those values are written as `[ ]`. Items marked **TODO** need action. See the checklist at the end (delete before submission).

---

Author : Rizki Ardianto (edes) ;   Denny Darlis ;   Saladin Prawirasastra (bibin)

Telkom University, Bandung, Indonesia

---

## Abstract

A supersonic gunshot produces two acoustic events at a remote sensor: the ballistic shockwave (SW), radiated from the projectile's Mach cone, and the muzzle blast (MB), radiated from the weapon. A single compact microphone array that measures the propagation direction of both events and the delay between them can estimate the shooter's bearing and range. This paper presents the detection side of an open gunshot-locator design for four-microphone arrays. It comprises a blind four-stage reference detector in Python and a real-time FPGA implementation of its continuous part for a Cyclone V system-on-chip.

The reference detector classifies every event in a recording as SW or MB from its frequency content, impulsiveness, front steepness and prominence. It assembles shots and bursts by pairing each SW with its blast at the common SW-to-MB delay. Six pairwise time differences of arrival (TDOAs) per event are measured by band-limited cross-correlation, with onset-guided shockwave timing and a closure test on the blast. Range comes from a drag-aware fit of the SW direction, the SW-to-MB delay and the N-wave duration against the detector's own sourced ballistic library. We show that the constant-speed range equation used in earlier work is algebraically identical to the vector form $d = c\,\Delta t/(1 - \hat{\mathbf{m}}\cdot\hat{\mathbf{s}})$ of the PILAR system, and that bullet deceleration, not timing, limits its accuracy. On nine test-range recordings made with a PILAR-V sensor (5.56 to 12.7 mm, 88–764 m), every round of a five-round burst and of a five-shot sequence was found. The shooter azimuth error against the survey was 2.28° RMS, the calibre category was right in 9 of 9 recordings, and the range error was 3.6 % RMS over the eight recordings at 300–764 m (+11 to +17 % at 88 m). In an earlier check on eight shots, the constant-speed equation gave a range error of 34 % RMS.

The FPGA design conditions four channels at 100 kHz and runs the Stage-1 event classifier continuously at 50 kHz behind a half-band decimator. It schedules a correlation job for every shockwave and for every blast band, and computes all six band-weighted cross-correlations of a job with two forward and three inverse 2048-point FFTs in 0.71 ms. An Avalon-MM wrapper with a message mailbox and a replay DMA connects it to a Nios V processor. Every block is bit-exact against a Python model. On the real recordings the hardware chain gives the same shots as the Python detector on 8 of 9 recordings, and on 36 of 38 recordings synthesized at new shooter and miss distances. In Quartus Prime it uses 21,979 ALMs (52 %), 374 of 553 M10K blocks and 25 DSP blocks and meets timing at 100 MHz in all corners on the DE10-Standard (Cyclone V SX); it also fits the DE10-Nano at 80 MHz. Validation with the project's own array is `[ ]`.

**Keywords:** gunshot localization, shooter localization, acoustic array, time difference of arrival, cross-correlation, GCC-PHAT, ballistic shockwave, muzzle blast, bullet drag, FPGA, real-time signal processing, direction of arrival

---

## 1. Introduction

Acoustic gunshot detection and localization systems are used for force protection, counter-sniper operations, and urban public safety [1]–[3]. Their appeal is that they are purely passive and inexpensive to produce, and that a single gunshot carries enough acoustic information to estimate where it came from.

A supersonic projectile produces two distinct acoustic events [4]. The **ballistic shockwave** is generated continuously along the trajectory by the projectile's Mach cone. It arrives first, carries most of its energy at high frequency in an N-shaped pressure signature [5], [6], and propagates in a direction fixed by the trajectory and the Mach number. The **muzzle blast** is generated by propellant gases at the muzzle. It arrives later, carries most of its energy below about 500 Hz at ranges of hundreds of metres [4], and propagates from the shooter's position. A compact array that measures the propagation direction of each event and the delay between them can therefore estimate the shooter's bearing from the blast and the range from the delay. This principle underlies the PILAR system [4], the BBN counter-sniper and Boomerang systems [7], [8], and their successors.

Other architectures distribute single-microphone nodes over an area and fuse shockwave and blast detections across the network [9], [10]. Damarla *et al.* locate the shooter from the shockwave-to-blast delay alone at unsynchronized single-microphone nodes and derive its Cramér–Rao bound [46], and a city-wide multilateration network located 96 % of live-fire shots within 15 m when six or more sensors took part [37]. Sensitivity analysis and calibration of such systems have been studied by Akman *et al.* [11], [12]. The design closest to the present one is the soldier-wearable node of Völgyesi *et al.* and Sallai *et al.* [51], [33], built on the FPGA sensor board of an earlier countersniper network [50]: four microphones a few inches apart, sampled at 1 MSPS by an FPGA with a soft-core processor, which measures the direction of both events and reported a single-node bearing error below 1°, range within about 5 % and the calibre right in over 95 % of shots. On the hardware side, FPGA implementations of real-time sound-source localization with phase-transform cross-correlation and beamforming have also been reported for general acoustic sources [13], [14], [45], and gunshot pre-detection algorithms have been compared for low-power VLSI, with wavelet filter banks as the best compromise between detection rate and power [48].

On the signal side, multiscale gradient detectors exploit the steep edges of the N-wave to find it in vehicle noise [36]. Trajectory, calibre and bullet speed have been estimated by fitting a shockwave model [34], and the calibre and event type classified from wavelet features [41]. Range has been obtained from the shockwave alone through the bullet's deceleration [40]. Requiring the TDOAs around closed loops of microphone pairs to add up rejects false correlation peaks in heavy noise [35], data association separates nearly simultaneous shooters [42], and phase-based delay estimation was reported to outperform GCC-PHAT in noise on a two-microphone unit [39]. At Telkom University, an earlier gunshot-direction study used FIR filtering and TDOA estimation to determine the direction of a gunshot [15], and gunshot detection systems combining detection, localization and classification continue to be reported [16].

Published descriptions of complete systems typically report either the algorithm or the field performance. Few connect the localization equations, the onset detectors, a fixed-point real-time implementation and an error budget in one openly reproducible design; [33] comes closest on the hardware side. Commercial systems publish performance tables but not their processing [4], [8].

This paper describes such a design. It is the companion to Paper 1 [17], which presents the physics-based generator used here as the "world" against which the detector is tested. The contributions are:

1. a blind four-stage reference detector that classifies shockwave and blast events by their own features, assembles shots and bursts by SW-to-MB pairing, and measures TDOAs by band-limited cross-correlation with onset-guided shockwave timing and blast closure checks;
2. an analysis of the single-array range equation (the equivalence of the scalar form in Mach number and miss distance with the PILAR vector form, its conditioning and validity bracket) and a drag-aware range and calibre fit that replaces it;
3. an evaluation on real test-range recordings from a PILAR-V sensor, and on synthetic recordings derived from them at new shooter and miss distances;
4. a real-time FPGA architecture that runs the Stage-1 classifier continuously, schedules band-weighted correlation jobs, and delivers events and lag windows to a soft processor through a mailbox, with every block checked bit-exact against a Python model and timing closed in the vendor tools; and
5. a timing and error budget linking per-pair TDOA error, analog front-end design and ADC choice to bearing and range accuracy.

Signal generation is covered in Paper 1. The processor software and the hardware front end are presented as designs and budgets; they are not yet built. Section 2 gives the measurement principle, Section 3 the reference detector, Section 4 the real-time architecture, Section 5 the error budget, Section 6 the evaluation method, Section 7 the results, Section 8 the discussion, Section 9 limitations and future work, and Section 10 concludes.

---

## 2. Measurement Principle

Fig. 1 summarizes the principle with a worked example: a simulated 5.56 NATO shot at Mach 2.74, with the shooter 140 m from the array and 18 m above it, and the bullet passing 16 m from it. A single microphone hears two events (a). The arrival-time differences of the shockwave across the four microphones give its propagation direction (b), and those of the blast give the shooter's azimuth and elevation (c). The delay between the events and the angle between the two directions give the range (d). The N-wave's duration and strength carry the caliber (e). The rest of this section derives each step.

![Fig. 1: decoding overview](fig_decoding_overview.png)

**Fig. 1.** Worked example of single-array decoding (simulated with the generator of Paper 1; 100 kHz, white noise of 0.02 Pa, SNR 39.8 dB). (a) Signal at microphone 0, with the shock-to-blast delay $\Delta t$ = 215.4 ms. (b), (c) Shockwave and blast at the four microphones, each normalized; dotted lines mark the TDOAs to microphone 0 measured by the reference detector (Section 3.3). The worst pair errors against ground truth are 4.2 µs for the shockwave and 4.7 µs for the blast. (d) Top view of the geometry, with the propagation directions $\hat{\mathbf{m}}$ and $\hat{\mathbf{s}}$ at the array and the range equation of Section 2.4. (e) N-waves at microphone 0 for three calibers fired along the same trajectory at their nominal muzzle velocities, with peak-to-peak duration and negative peak; a 9 mm round (Mach 1.08) produces no N-wave. (f) Values decoded blind by the reference detector (Stages 1–3) against ground truth. Range uses the vector form of Section 2.4 with the detector's $\hat{\mathbf{s}}$, $\hat{\mathbf{n}}$ and $\Delta t$. Mach is the angle-only Method A of Section 2.5, which is biased low. The caliber row gives the measured feature only, because the caliber classifier is a demonstration (Section 2.5).

### 2.1 Array Geometry and Conventions

The array is a regular tetrahedron with edge length $L = 0.30$ m. Its microphone positions $\mathbf{p}_0,\dots,\mathbf{p}_3$ are the scaled vertices

$$
\mathbf{p}_i = \frac{L}{\ell}\,\mathbf{v}_i, \quad
\mathbf{v}_0 = (0,\ 0,\ 1),\ \
\mathbf{v}_1 = (0,\ 0.943,\ -0.333),\ \
\mathbf{v}_2 = (-0.816,\ -0.471,\ -0.333),\ \
\mathbf{v}_3 = (0.816,\ -0.471,\ -0.333),
$$

with $\ell = \lVert\mathbf{v}_0 - \mathbf{v}_1\rVert$, so the array is centred on the origin with microphone 0 at the apex. The circumradius is 0.184 m. The largest possible pair TDOA is $L/c = 875$ µs at $c = 343$ m/s.

The six pairs are ordered $(0,1), (0,2), (0,3), (1,2), (1,3), (2,3)$. For pair $(a,b)$ the TDOA is

$$
\tau_{ab} = t_b - t_a ,
$$

so a positive value means that microphone $b$ receives the wavefront later. The same convention is used in the Python code, the RTL and the bit-true models.

The real recordings of Section 6.1 were made with a PILAR-V sensor, which is not a regular tetrahedron. Three microphones lie on a horizontal ring of radius 0.2055 m at 0°, 120° and 240° (0.356 m apart), and the fourth is 0.2412 m above the ring centre. Its largest pair TDOA is about 1.04 ms. Every equation below holds for any four microphones that are not coplanar; only the positions $\mathbf{p}_i$ change.

### 2.2 Two-Event Model

Paper 1 [17] gives the waveform and arrival-time models in detail; only the directional relations are needed here. Let $\hat{\mathbf{t}}$ be the unit bullet direction, $M = v/c$ the Mach number, $\hat{\mathbf{s}}$ the unit propagation direction of the shockwave at the array, and $\hat{\mathbf{m}}$ the unit propagation direction of the muzzle blast at the array (pointing from the shooter towards the array). The shock ray leaves the trajectory at the Mach angle, so [4], [5]

$$
\hat{\mathbf{t}}\cdot\hat{\mathbf{s}} = \frac{1}{M}.
$$

The blast is a spherical wave from the muzzle, so the shooter direction seen from the array is $\hat{\mathbf{n}} = -\hat{\mathbf{m}}$. For a supersonic bullet the shockwave reaches the array first (Paper 1, Section 3.2), and the measured delay is

$$
\Delta t = t_{\mathrm{mb}} - t_{\mathrm{sw}} \ge 0 .
$$

### 2.3 Plane-Wave Direction Estimation

Each TDOA constrains the source to one sheet of a hyperboloid with the two microphones as foci, and a near-field locator intersects these surfaces [18]. At ranges much larger than the aperture the hyperboloids approach their asymptotic cones, and the arrival-time differences become linear in the propagation direction. For a plane wave with unit propagation direction $\hat{\mathbf{k}}$,

$$
\tau_{ab} = \frac{(\mathbf{p}_b - \mathbf{p}_a)\cdot\hat{\mathbf{k}}}{c}.
$$

Stacking the pairs gives $\mathbf{D}\,\mathbf{k} = c\,\boldsymbol{\tau}$, where row $q$ of $\mathbf{D}$ is $(\mathbf{p}_b - \mathbf{p}_a)^{\mathsf T}$ for pair $q$. Two solutions are used:

- **Square solution (reference detector).** The three pairs that contain a reference microphone $r$ give a $3\times3$ system that is solved exactly.
- **Least squares (FPGA and processor path).** All six pairs give $\hat{\mathbf{k}}_{\mathrm{LS}} = (\mathbf{D}^{\mathsf T}\mathbf{D})^{-1}\mathbf{D}^{\mathsf T} c\,\boldsymbol{\tau}$.

The unnormalized solution $\mathbf{k}$ is a scaled slowness vector. Its magnitude is $c/c_{\mathrm{app}}$, where $c_{\mathrm{app}}$ is the apparent propagation speed across the array, so $\lVert\mathbf{k}\rVert \approx 1$ is a consistency check: a value far from one indicates an inconsistent TDOA set or a wavefront that is not plane. The direction is $\hat{\mathbf{k}} = \mathbf{k}/\lVert\mathbf{k}\rVert$. Because $c$ scales every element of $\mathbf{k}$ equally, an error in the assumed sound speed changes $\lVert\mathbf{k}\rVert$ but not $\hat{\mathbf{k}}$. A generator test with air at 40 °C and a detector assuming 343 m/s confirmed this (Section 8.1).

Applied to the blast, $\hat{\mathbf{n}} = -\hat{\mathbf{k}}_{\mathrm{mb}}$, with

$$
\text{azimuth} = \operatorname{atan2}(n_y, n_x), \qquad \text{elevation} = \arcsin(n_z).
$$

Applied to the shockwave, $\hat{\mathbf{s}} = \hat{\mathbf{k}}_{\mathrm{sw}}$. Fig. 1(b) and (c) show the two TDOA sets of the worked example; the blast set gives an azimuth of 149.72° and an elevation of 7.10°, against 149.74° and 7.38° true.

**Far-field validity.** We computed the largest difference between the exact spherical-wave TDOA and the plane-wave TDOA over all six pairs and 20,000 random source directions. It is 1.86 µs at 25 m, 0.93 µs at 50 m, 0.23 µs at 200 m and 0.03 µs at 1500 m. Within the 50–1000 m design range the plane-wave error is therefore below 1 µs, an order of magnitude inside the per-pair budget of Section 5. The shockwave front is conical rather than spherical; its curvature across the array grows as the miss distance shrinks.

> **TODO:** quantify the plane-wave error for the conical shockwave front as a function of miss distance, and score the shockwave direction $\hat{\mathbf{s}}$ in Section 7 (currently only the blast bearing is scored).

**Closure.** For any three microphones, $\tau_{ab} + \tau_{bc} - \tau_{ac} = 0$ holds exactly. The residual of each triangle is a model-free check that identifies an outlier pair before the direction is solved.

### 2.4 Range from the Shockwave-to-Blast Delay

Fig. 2 shows the geometry. It is the same as Fig. 2 of Paper 1, with the sensor replaced by the array centre.

![Fig. 2: shot geometry](gsl_geometry.svg)

**Fig. 2.** Geometry in the plane containing the trajectory and the array (from Paper 1). The muzzle-to-array distance is $d$. The shock that reaches the array is emitted at the detach point, a distance $x$ along the trajectory from the muzzle, and travels a distance $y$ along $\hat{\mathbf{s}}$. In the symbols of Paper 1, $a_i$ is the along-track coordinate $r$ and $r_{\perp,i}$ is the miss distance $b$.

**Vector form.** Following [4], the geometry gives

$$
d\,\hat{\mathbf{m}} = x\,\hat{\mathbf{t}} + y\,\hat{\mathbf{s}},
\qquad
\Delta t = \frac{d}{c} - \left(\frac{x}{v} + \frac{y}{c}\right).
$$

Taking the dot product of the first relation with $\hat{\mathbf{s}}$ and using $\hat{\mathbf{t}}\cdot\hat{\mathbf{s}} = 1/M$ gives $d\,\hat{\mathbf{m}}\cdot\hat{\mathbf{s}} = x/M + y = c\,(x/v + y/c)$. Substituting into the timing relation,

$$
\boxed{\ d = \frac{c\,\Delta t}{1 - \hat{\mathbf{m}}\cdot\hat{\mathbf{s}}}\ }
$$

This needs only the two measured directions and the measured delay. Neither the bullet speed nor the miss distance appears. In the worked example of Fig. 1(d), $\alpha$ = 62.0° and $\Delta t$ = 215.4 ms give $d$ = 139.1 m, against 140.1 m true.

**Scalar form.** The reference detector's constant-speed option (`gs_det_shooter_locator.py`, `[range] model = constant`) solves, for the along-track coordinate $r$,

$$
\Delta t = \frac{\sqrt{r^2 + b^2}}{c} - \frac{r + b\beta}{M c}, \qquad \beta = \sqrt{M^2 - 1},
$$

which is the difference of the blast and shock arrival times of Paper 1, and reports $d = \sqrt{r^2 + b^2}$. In the plane of Fig. 2, $\hat{\mathbf{m}} = (r, b)/d$ and $\hat{\mathbf{s}} = (1/M,\ \beta/M)$, so $\hat{\mathbf{m}}\cdot\hat{\mathbf{s}} = (r + b\beta)/(M d)$ and the two forms are **identical**. We verified this numerically over 5000 random geometries ($1.2 \le M \le 3$, $1 \le b \le 50$ m, ranges up to 1500 m); the largest relative difference was $6\times10^{-13}$.

The practical difference lies in the inputs. The scalar form needs estimates of $M$ and $b$. In the reference implementation $M$ comes from the angle-only Method A (Section 2.5) and $b$ from the shockwave amplitude through an assumed absolute calibration of the microphone chain. Both add error that the vector form does not have. The default solver (Section 3.4) therefore uses the measured directions and delay directly, with a drag-aware bullet model in place of the constant-speed assumption.

**Validity bracket.** As a function of $r$, the right-hand side of the scalar equation has its minimum at $r = b/\beta$, which is the Mach-cone boundary $s_i = 0$ of Paper 1. The physical root lies at $r \ge b/\beta$. A root search starting near $r = 0$ brackets a second, non-physical root whenever $c\,\Delta t < b\,(1 - \beta/M)$, that is, at short range relative to the miss distance. The reference implementation searches $[0.1,\ 5000]$ m; in that case the search fails and the stage reports bearing only. In the random test above this happened in 87 of 5000 geometries. It never returned a wrong root.

> **TODO:** start the bracket at $r = b/\beta$ in `pilar_v_exact()`, or replace the scalar solve with the vector form.

**Conditioning.** Writing $\alpha$ for the angle between $\hat{\mathbf{m}}$ and $\hat{\mathbf{s}}$, $d = c\,\Delta t/(1 - \cos\alpha)$ and

$$
\frac{\delta d}{d} \approx \frac{\delta c}{c} \oplus \frac{\delta\Delta t}{\Delta t} \oplus \cot\!\left(\frac{\alpha}{2}\right)\delta\alpha ,
$$

where $\oplus$ denotes root-sum-square combination. Table 1 evaluates the angle term for $\delta\alpha = 1.3°$, the combined error when both directions are at the 10 µs per-pair limit of Section 5.

**Table 1.** Range sensitivity to direction error ($\delta\alpha = 1.3°$) and the corresponding delay.

| $\alpha$ | Angle term | $\Delta t$ at 50 m | $\Delta t$ at 200 m |
| -------- | ---------- | ------------------ | ------------------- |
| 90°      | 2.3 %      | 146 ms             | 583 ms              |
| 60°      | 3.9 %      | 73 ms              | 292 ms              |
| 45°      | 5.5 %      | 43 ms              | 171 ms              |
| 30°      | 8.5 %      | 20 ms              | 78 ms               |
| 25°      | 10.2 %     | 14 ms              | 55 ms               |

Below $\alpha \approx 25°$ the angle term alone exceeds 10 %: the shooter is firing almost along the line to the array, and the equation is ill-conditioned whatever the hardware.

**Constant-speed assumption.** Both forms assume a bullet travelling at constant speed. With deceleration the shock reaching the array is emitted at a lower local Mach number and later than the constant-speed model predicts. Section 7.6 shows that the formula then overestimates range even with perfect inputs, and Section 7.1 shows the same on real recordings. The reference detector therefore fits a drag-aware model by default (Section 3.4).

### 2.5 Mach Number and Caliber

A single array cannot estimate the trajectory unambiguously from the shockwave alone, because the bullet speed is unknown and the cone relation has two solutions in a plane [4]. The blast resolves this. The reference detector (`gs_det_classify_bullet.py`) estimates $M$ in three ways.

**Method A (angle only).** The bullet travels roughly from the shooter towards the array, so $\hat{\mathbf{t}} \approx \hat{\mathbf{m}}$ and

$$
M_A = \frac{1}{\hat{\mathbf{s}}\cdot\hat{\mathbf{m}}}.
$$

It needs no amplitude calibration but is biased: $\hat{\mathbf{t}}$ and $\hat{\mathbf{m}}$ differ by $\alpha_b$, with $\sin\alpha_b = b/d$.

**Method B (duration and amplitude).** For each calibre in the detector's reference library (bullet diameter $d_b$ and length $L_b$), the measured N-wave peak $\Delta P$ and duration $T_N$ are fitted with Whitham's far-field laws [5],

$$
\Delta P = K_P\,p_0\,\frac{(M^2-1)^{1/8}\,d_b}{L_b^{1/4}\,b^{3/4}},
\qquad
T_N = K_T\,\frac{M\,d_b\,(b/L_b)^{1/4}}{c\,(M^2-1)^{3/8}},
$$

with $p_0$ the ambient pressure, $K_P = 0.53$ and $K_T = 1.82$, the same laws as the generator of Paper 1. Eliminating $b$ leaves $T_N \propto M (M^2-1)^{-1/3} d_b^{4/3} L_b^{-1/3} \Delta P^{-1/3}/c$. Its Mach factor varies only by about ±5 % for $M$ = 1.4–2.6, so $T_N$ and $\Delta P$ fix the miss distance and the calibre well but the Mach number only weakly. Method B therefore uses Method A's Mach number, capped at the calibre's muzzle Mach number, and returns the miss distance and a per-calibre duration misfit. $\Delta P$ in pascals requires the detector's own assumed full-scale calibration (`det_config.ini [calibration]`).

**Method C (geometric correction).** Using $b$ and $M_B$ from Method B, the range $r$ is solved with the scalar equation, giving $\sin\alpha_b = b/\sqrt{r^2 + b^2}$. The bullet direction is then rotated away from $\hat{\mathbf{m}}$ by $\alpha_b$ in the plane of $\hat{\mathbf{m}}$ and $\hat{\mathbf{s}}$,

$$
\hat{\mathbf{t}}_C = \cos\alpha_b\,\hat{\mathbf{m}} + \sin\alpha_b\,\hat{\mathbf{e}}, \qquad
\hat{\mathbf{e}} = -\frac{\hat{\mathbf{s}} - (\hat{\mathbf{s}}\cdot\hat{\mathbf{n}})\hat{\mathbf{n}}}{\lVert \hat{\mathbf{s}} - (\hat{\mathbf{s}}\cdot\hat{\mathbf{n}})\hat{\mathbf{n}} \rVert},
$$

and $M_C = 1/(\hat{\mathbf{s}}\cdot\hat{\mathbf{t}}_C)$.

**Calibre.** Both Method B and the range fit of Section 3.4 are run for every calibre in the library, which holds six calibres from 5.56 to 12.7 mm with sourced dimensions and ballistics (Section 3.1). The calibre is reported as a category (small, medium, big) and optionally as a class (the nominal bore). Calibres of similar $d_b^{4/3}/L_b^{1/3}$ (7.62×39, 7.62×51, 7.62×54R and 8.6×70) cannot be separated by the N-wave alone. Fig. 1(e) shows the underlying feature: along the same trajectory, the peak-to-peak N-wave duration is 0.16, 0.23 and 0.33 ms for 5.56, 7.62 and 12.7 NATO. These calibers also leave the muzzle at different Mach numbers, so duration alone does not separate the effect of size from that of speed.

---

## 3. Reference Detector

The reference detector is a four-stage Python pipeline (Fig. 3). It reads one multichannel `.wav` file and its own configuration file, `det_config.ini`, and nothing else. The installed array is selected by name (`mic_config`): the 0.30 m tetrahedron for simulation, `PILAR-V` for the real recordings, and design-study arrays. The detector defines the algorithms that the FPGA implements and is the baseline against which the hardware path is compared.

```mermaid
flowchart TD
  A["4-channel recording (.wav) + det_config.ini"] --> B["Stage 1: event classification. SW / MB candidates, features, shot assembly (bursts), onsets, T_N, real-time deadline"]
  B --> C["Stage 2: TDOA. Band-limited cross-correlation over 6 pairs; SW onset-guided, MB two bands with closure check"]
  C --> D["Stage 3: locator. SW direction s, MB bearing n, drag-aware range and calibre fit, fused bearing"]
  C --> E["Stage 4: classifier. Mach (methods A, B, C), calibre category"]
  D --> F["Shooter bearing, range, 3-D position, calibre category, flags"]
  E --> F
```

**Fig. 3.** Reference detector. Stages 3 and 4 depend only on Stage 2 and can run in either order.

### 3.1 Separation Rule

The detector is tested against signals from the generator of Paper 1. To keep the reported accuracy honest, no detector computation may use any generator parameter (Table 2). The rule is enforced in the code structure: the `gs_det_*` modules import nothing from the `gs_gen_*` modules, and constants that both sides need, such as the bullet library, are kept as separate copies.

**Table 2.** Separation between generator, detector and scoring.

| Role                                                  | May use                                          | Must never use                                                                |
| ----------------------------------------------------- | ------------------------------------------------ | ----------------------------------------------------------------------------- |
| Generator ("the world")                               | anything                                         | —                                                                             |
| Detector (Python, RTL, FPGA configuration, processor) | its own configuration, its own code, the signals | generator configuration, generator constants or libraries, ground-truth files |
| Scoring                                               | ground truth, to measure errors                  | feeding ground truth back into a detector computation                         |

The detector legitimately knows its own installed geometry, its assumed speed of sound, its thresholds, its own reference library of ammunition types, and its own assumed hardware calibration. It does not know the shooter position, the trajectory, the weapon, the environment, or the generator's hardware model.

Both bullet libraries hold six calibres (5.56×45, 7.62×39, 7.62×51, 7.62×54R, 8.6×70 and 12.7×99 mm). Their muzzle velocities and drag decay lengths are computed independently from published muzzle velocities and G1/G7 ballistic coefficients (`python/ammo_data.csv`, `util_ballistic_library.py`) with a flat-fire point-mass solution. The exponential model $v(s) = v_0 e^{-s/\lambda}$ then matches the G1/G7 time of flight within 1.2 % while the bullet stays above Mach 1.1.

The Stage-1 thresholds were tuned on real recordings (the Cipatat development set of Section 6.1), never on generator output.

**Project limits.** The design covers outdoor use, supersonic bullets (Mach ≥ 1.1 where the shock is emitted), calibres up to 12.7 mm, ranges up to 1000 m and bursts up to 600 rounds per minute. A shot located closer than 50 m is flagged as friendly. A blast without a shockwave is listed but not reported as a shot.

### 3.2 Stage 1: Event Classification and Shot Assembly

Integer PCM input is scaled to $[-1, 1]$. All channels are divided by one common peak so that inter-channel amplitude ratios are preserved. Stage 1 then labels every event in the recording by its own frequency content and time structure (`gs_det_events.py`, method `classify`). A shockwave and a blast are each optional, and a blast does not have to follow a shockwave.

**Candidates.** Candidates are the peaks of the channel-averaged 1–4 kHz envelope and of the 150–1000 Hz (MB-band) envelope that rise at least 10 dB above their noise floor.

**Features.** Each candidate is described by five features:

- the 1–4 kHz level above noise;
- the crest of the 1–4 kHz envelope (peak against its 20 ms surroundings);
- the 10–90 % rise time of the leading pressure excursion (median over channels);
- the high-frequency excess (1–4 kHz level above noise minus MB-band level above noise);
- the prominence (MB-band level against the median of the 50–250 ms before the event).

**Rules.** Table 3 gives the classification rules. Of several shockwaves, the earliest within 6 dB of the strongest starts the shot. The shockwave's first 25 ms and its echo tail are not searched for the blast. The tail lasts until the 50 Hz–4 kHz level stays within 10 dB of the noise floor for 30 ms. This matters because the low-frequency terrain echoes of a strong shockwave look exactly like a blast and can last more than a second. Three exceptions keep near shots:

- a candidate inside the tail is accepted when it stands at least 15 dB above the 20–60 ms before it and arrives at most 75° from the shockwave direction;
- a shockwave-like event outside the shockwave train with a blast spectrum (high-frequency excess ≤ 6 dB) is also a blast candidate, because blasts closer than about 90 m rise as fast as a shockwave;
- with an array, a blast is paired only if it arrives at most 75° from the shockwave direction. The angle between the two is $\arccos(1/M)$, 25–70° for the library; 28–64° was measured.

**Table 3.** Stage-1 classification rules (`det_config.ini [detection]`).

| Event | Rule |
| --- | --- |
| Shockwave | 1–4 kHz level ≥ 25 dB above noise, crest ≥ 14 dB, rise ≤ 0.10 ms |
| Blast candidate | not a shockwave; MB-band level ≥ 11 dB above noise; high-frequency excess ≤ 12 dB; prominence ≥ 6 dB |
| Blast choice | score = prominence − 0.3 × high-frequency excess (clipped to ±15 dB); the earliest candidate within 3 dB of the best score |

**Rise-time limit.** The 0.10 ms rise limit was set from the Cipatat shockwaves (0.04–0.06 ms) and from generated weak shocks near Mach 1.1 (up to 0.095 ms). Bass *et al.* [49] measured rise times of only 2–18 µs for shocks of 40 Pa to 2.8 kPa at 0.2–92 m from the trajectory, explained by weak-shock theory with absorption and molecular relaxation and uncorrelated with turbulence; the 0.04–0.06 ms measured on Cipatat are therefore set mainly by the 51.2 kHz recording and the sensor. Longer rise times, more than 100 µs, are reported only for weak shocks far from the trajectory [6], [36]. A bullet passing farther than about 100 m from the array, whose shock is weaker than about 40 Pa, may therefore fail this test. The tests so far used miss distances up to 60 m. A limit that grows with the N-wave duration, or the multiscale edge products of [36], would remove this restriction.

**Onsets and features.** The onset of an event is the first sample at which its envelope reaches 30 % of the event's peak. The shockwave uses a 0.1 ms envelope of its band. The blast uses the envelope of a causal band-pass filter, because a zero-phase filter rings before the event and moved blast onsets about 20 ms early. Per channel, the stage reports the onset, the shockwave peak $\Delta P$ and the N-wave duration $T_N$. $T_N$ is measured from the front to the rear shock (the two steepest rises) after a 100 Hz high-pass and ×8 upsampling. The earlier estimate, twice the time from the leading peak to the first zero crossing in whole samples, was 20–40 % short.

**Shot assembly.** With `multi_shot`, `detect_shots` finds every shot in the file. Each shockwave is paired with the blast at the **common SW-to-MB delay**: the earliest delay matched by the most shockwaves, within 8 ms or 2 %. Echoes and the blast trains of bursts are therefore not paired. Supersonic rounds need no minimum interval, so bursts faster than the 600 rpm limit are still separated. Sensor networks resolve simultaneous shots by fusing detections across nodes [52], and events from unsynchronized recorders can be associated by their common inter-event delays [54]; with one array, pairing at the common SW-to-MB delay serves the same purpose. For blast-only events, of two blasts closer than 90 ms the weaker is dropped as an echo.

**Real-time deadline.** A shock heard at the array was emitted at a point $s_e$ on the trajectory with the bullet at Mach ≥ 1.1, so the delay to the blast is at most $s_e/c - t_{\mathrm{bullet}}(s_e)$ for any miss distance. With the library at 5 °C and the 1000 m limit, the longest delay of any calibre is 1.45 s, and with a 5 % margin the blast deadline is 1.52 s. Each shot gets an early report at its shockwave (supersonic shot, shockwave direction, a calibre hint) and a final report at the blast plus 30 ms, or at the deadline for a shockwave-only shot.

The earlier per-channel threshold detector (an amplitude threshold for the shockwave, an energy-settling search for the blast) remains available as method `threshold`.

### 3.3 Stage 2: TDOA by Band-Limited Cross-Correlation

For a pair $(a,b)$ with windowed signals $x_a, x_b$, the generalized cross-correlation [20], [21] with a frequency weight $\psi(f)$ is

$$
\hat{R}_{ab}(\tau) = \mathcal{F}^{-1}\!\left\{\psi(f)\,X_b(f)\,X_a^*(f)\right\}(\tau), \qquad
\hat{\tau}_{ab} = \arg\max_{\lvert\tau\rvert \le \tau_{\max}} \hat{R}_{ab}(\tau).
$$

The default method (`xcorr`) correlates the band-passed event, so $\psi(f) = \lvert H(f)\rvert^2$ for a zero-phase band-pass $H$. The bands are 1–8 kHz for the shockwave, and 300–3000 Hz and 150–1000 Hz for the blast. Windows are Tukey-tapered (0.2), and the correlation is interpolated by a factor of 16. The phase transform, $\psi(f) = 1/\lvert X_b X_a^*\rvert$ [20], [22], is kept as method `gcc_phat`. It whitens the cross-spectrum, which sharpens impulsive peaks, but it fails when the background noise is common to all channels. On the Cipatat recordings, inter-channel noise correlation was 0.8–0.9, and PHAT returned about 0 µs for almost every pair.

**Shared-reference windowing.** All four channels of an event are windowed around **one** reference time, the onset detected on a reference channel. Blast windows span 5 ms before to 30 ms after it. If each channel were windowed around its own detected onset, the windows would already be shifted by the onset difference $t_b - t_a$, and the correlation would measure only the residual $\tau_{ab} - (t_b - t_a)$. That residual is close to zero, so the estimator would report $\hat{\tau} \approx 0$ regardless of the true direction.

**Onset-guided shockwave timing.** A 4.5 ms shockwave window also contains the ground-reflected shock. With a large array, the correlation can lock onto the reflection; in the generator, a 1 m array overestimated range by 88–92 % this way. The shockwave TDOA is therefore the difference of the two channels' own Stage-1 onsets, plus a correction from a cross-correlation of short windows (0.3 ms before to 0.6 ms after each onset, lag ±0.15 ms). These windows end before the reflection, and this is the one place where per-channel windows are correct: the onsets carry the delay and the correlation only refines it. With this change the 1 m array located within 2 %.

**Blast closure.** For each blast band, the six TDOAs must satisfy $\tau_{ab} = \tau_{0b} - \tau_{0a}$. When the worst closure residual exceeds 50 µs, the window is shortened to 1/2 and 1/4. This is needed because in a burst the shockwave or an echo of a later round can fall into the 30 ms blast window. The band whose TDOAs close best is kept. This is the zero cyclic-sum condition used by Scheuing and Yang [47] to reject echo-path TDOAs, and the loop-consistency idea of Borzino *et al.* [35], who also retry with secondary correlation peaks and with fewer microphones when a loop does not close; the detector currently only shortens the window.

The six TDOAs of each event, $\Delta t$, $\Delta P$, $T_N$ and the closure residuals are passed to Stages 3 and 4.

### 3.4 Stage 3: Directions, Range and Calibre

**Directions.** Stage 3 solves $\hat{\mathbf{s}}$ and $\hat{\mathbf{n}}$ by least squares over the three pairs that contain the reference microphone, which is exact for four microphones (Section 2.3), and reports $\lVert\mathbf{k}\rVert$ for both.

**Drag-aware range and calibre.** For every calibre in the library, the stage fits the shooter distance $D$ and the trajectory angle with the exponential drag model. The shock is emitted where the local Mach angle meets the array. The fit minimizes the sum of squared normalized residuals of four quantities:

- the angle between $\hat{\mathbf{s}}$ and $\hat{\mathbf{n}}$;
- the delay $\Delta t$ ($\sigma$ = 0.2 ms);
- the logarithm of $T_N$, from the Whitham law of Section 2.5 ($\sigma$ = 0.3);
- the logarithm of the shockwave peak in pascals, which needs the detector's assumed full-scale calibration ($\sigma$ = 0.35).

The angle and the delay alone fix $D$ and the trajectory angle for any calibre that is fast enough. $T_N$ and $\Delta P$ mainly fix the miss distance, and they are what separates calibres. Mäkinen and Pertilä [34] fit trajectory, calibre and speed to a shockwave model in a similar way, with 2–10 % errors on shots at 25–75 m. A coarse grid finds the basins, and Nelder–Mead refines the best few.

The angle uncertainty is computed per shot from the array geometry and the timing errors (3 µs per microphone for the shockwave and 5 µs for the blast, raised to what the shot's closure residuals show), with a 1.0° floor. The reported bearing is the blast direction rotated onto the cone around $\hat{\mathbf{s}}$ that the best fit allows. The raw blast bearing is kept in the output.

The speed of sound comes from the configured air temperature, which also scales each calibre's decay length with air density. The best fit gives the range, the miss distance, the bullet speed and the calibre. The calibre is reported at two levels: the **category** (small < 7.62 mm, medium 7.62 to < 12.7 mm, big 12.7–40 mm), which is always reported, and the optional **class** (the nominal bore number). Shots are flagged `friendly` closer than 50 m and `beyond_max_range` beyond 1000 m. The constant-speed scalar solve of Section 2.4 remains available as `[range] model = constant`.

### 3.5 Stage 4: Mach Number

Stage 4 runs Methods A–C of Section 2.5 on the first shot of the file and reports a best-guess calibre category independently of Stage 3.

**Table 4.** Reference detector parameters (`det_config.ini`).

| Group         | Parameter                                      | Value                                          |
| ------------- | ---------------------------------------------- | ---------------------------------------------- |
| Geometry      | Array preset                                   | `Tetrahedral-0,3` (simulation), `PILAR-V` (real recordings) |
| Physics       | Speed of sound $c$                             | from air temperature (343 m/s at 20 °C)        |
| Detection     | SW band, MB band                               | 1–4 kHz, 150–1000 Hz                           |
|               | SW level, crest, rise                          | ≥ 25 dB, ≥ 14 dB, ≤ 0.10 ms                    |
|               | MB level, HF excess, prominence                | ≥ 11 dB, ≤ 12 dB, ≥ 6 dB                       |
|               | SW–MB pairing tolerance; minimum delay          | 8 ms or 2 %; 30 ms                             |
|               | Blast deadline                                  | auto: 1.52 s                                   |
| TDOA          | Method                                          | `xcorr` (`gcc_phat` optional)                  |
|               | SW band; SW timing                             | 1–8 kHz; onset-guided, ±0.15 ms correction     |
|               | MB bands; MB window                            | 300–3000 Hz and 150–1000 Hz; −5 … +30 ms       |
|               | MB closure tolerance                           | 50 µs                                          |
|               | Interpolation factor                           | 16                                             |
| Range         | Model; Mach minimum                            | drag; 1.1                                      |
|               | Search; report limits                          | 5–1200 m; 50 m (friendly), 1000 m              |
| Calibration   | Assumed peak at full scale                     | 1520 Pa (PILAR-V); 225 Pa (IM73A135 design study) |

---

## 4. Real-Time Architecture

### 4.1 Platform and Partition

The target is a Terasic DE10-Standard board [23] with a Cyclone V SX system-on-chip (5CSXFC6D6F31C6, speed grade C6). It has FPGA fabric with 41,910 ALMs, 553 M10K memory blocks and 112 DSP blocks, a dual-core ARM Cortex-A9 hard processor system (HPS), and 64 MB of SDRAM on the FPGA side. The fabric runs from a single 100 MHz clock. The DE10-Nano [32] (5CSEBA6U23I7) has the same fabric resources in a slower industrial speed grade and is supported as an alternative build (Section 7.4).

The partition follows one rule: **anything that touches samples or timestamps runs in the FPGA; the processor only handles per-event mathematics.** All event times come from the FPGA sample counter, and the processor never timestamps anything. Software scheduling jitter can therefore delay a report but cannot corrupt a measurement. Concretely, the FPGA covers conditioning, the Stage-1 classifier, tail tracking, window capture, job scheduling and correlation. The processor covers shot assembly and SW-to-MB pairing, sub-sample TDOA refinement, directions, the drag-aware range and calibre fit, and reporting.

Development is organized in four milestones:

- **A:** the correlation engine. Built and verified in simulation.
- **B:** the continuous detection chain (`gsl_core`). Built, verified in simulation, synthesized and timing-closed in Quartus Prime.
- **C:** the processor interface (`gsl_mm`: control registers, message mailbox, replay DMA) is built, verified and timing-closed. The Platform Designer system with a Nios V/g soft processor is scripted. The processor software beyond reading and printing the mailbox is designed and budgeted.
- **D:** the ADC interface and analog front end. Designed and budgeted.

No part has yet run on a board. Fig. 4 shows the dataflow.

```mermaid
flowchart LR
  SRC["replay_src / adc_if (D)"] --> TB["timebase"] --> FE["filt_cond (100 kHz)"]
  FE --> SWR["SW ring 8192 x 72 (100 kHz)"]
  FE --> HB["filt_hb_dec2 (÷2)"] --> S1["det: Stage 1 at 50 kHz"]
  FE --> DEC["filt_mb_dec5 (÷5)"] --> MBR["MB ring 4096 x 72 (20 kHz)"]
  S1 --> ES["evt_sched"]
  SWR --> GE["xc_engine: loader, 2 FFT, xc_xspec (XCORR / PHAT), 3 IFFT, xc_peak"]
  MBR --> GE
  ES --> GE
  S1 --> MX["gsl_mbox (C)"]
  ES --> MX
  GE --> MX --> CPU["Nios V / HPS (C)"]
  CPU -->|"jobs, config"| ES
```

**Fig. 4.** FPGA dataflow. Blocks marked (C) or (D) belong to those milestones. `replay_src` plays recordings from SDRAM, through the replay DMA, in place of the ADC.

### 4.2 Sampling and Window Sizing

The four channels are sampled simultaneously at 100 kHz. Shockwave energy extends to about 10 kHz, so this rate allows a gentle anti-alias filter near 25 kHz with small group delay (Section 5.3). The shockwave capture ring keeps the full rate, and the blast path is decimated by 5 to 20 kHz, which is safe because blast energy at range lies below a few kilohertz [4]. The Stage-1 classifier needs nothing above 15 kHz (Section 3.2), so it runs at 50 kHz behind a half-band decimator. That halves its ring memory.

**Table 5.** Correlation windows (the defaults of Section 3.3). A single FFT size serves both paths. Circular wrap within $\pm\tau_{\max}$ is avoided because $N_{\mathrm{FFT}} \ge$ window + maximum lag.

| Path         | Rate    | Window       | Samples | Maximum lag      | $N_{\mathrm{FFT}}$ |
| ------------ | ------- | ------------ | ------- | ---------------- | ------------------ |
| Shockwave    | 100 kHz | −1.5 … +3 ms | 450     | 114 (1.14 ms)    | 2048               |
| Muzzle blast | 20 kHz  | −5 … +30 ms  | 700     | 23 (1.15 ms)     | 2048               |

The maximum lags cover the 1.04 ms geometric limit of the PILAR-V sensor and the 0.875 ms limit of the 0.30 m tetrahedron. Window lengths, offsets, lags and tapers are run-time registers.

### 4.3 Front-End Conditioning (`filt_cond`)

Each channel passes through an offset, a Q2.14 gain, a 9-tap fractional-delay FIR and a DC blocker. The delay trim covers ±1 sample in 1/128-sample steps, with an error of at most 0.025 sample (0.25 µs) below 20 kHz, and is an exact unit impulse at zero trim. It is intended for per-channel calibration of front-end delay mismatch (Section 5.3). The DC blocker uses shifts only, with a 1.94 Hz corner. One shared multiplier serves the four channels, 17 cycles per channel. The latency is a constant 4 samples on every channel and is subtracted from the timestamps, so every downstream time refers to the moment the sound reached the microphone.

### 4.4 Stage-1 Classifier (`filt_hb_dec2`, `det_*`)

**Decimation.** `filt_hb_dec2` is a 23-tap linear-phase half-band filter (pass band to 15 kHz with 0.0014 dB ripple, stop band from 35 kHz at ≤ −77 dB) followed by ÷2. Output $m$ is centred on input $2m$, so the filter delay is removed by construction. One multiplier computes all four channels in 99 cycles per output.

**Streams and rings.** `det_*` implements the `classify` method of Section 3.2 sample by sample, with causal filters in place of the reference's zero-phase ones and streaming noise trackers in place of whole-record statistics. `det_stream` runs a biquad filter bank (broadband, 1–4 kHz, 150–1000 Hz and the tail band), Hilbert envelopes and moving sums, in about 620 cycles per frame against 2,000 available at 50 kHz. It stores the envelopes in rings as 16-bit logarithmic floats. A stream's value is written at the reference detector's aligned sample index (filter, Hilbert and averaging delays removed), so ring indices compare directly with the Python code. The rings hold 164 ms ($2^{13}$ samples), of which 80 ms is queueing slack.

**Candidates and features.** `det_cand` scans the decimated 1–4 kHz and MB-band rings in blocks, merges the two peak lists in time order and keeps peaks at least 10 dB above the noise floor. `det_feat` evaluates each candidate once all rings reach 48 ms past it. It computes the features and class of Table 3, the sustained shockwave onset, and the blast peak and onset, and emits one event record. A candidate that waited longer than the slack is counted; this counter must stay zero. `sw_tail` follows up to four shockwave echo tails and reports where each ends (capped at 2 s).

Stage-1 times are doubled into 100 kHz units inside `gsl_core`, so their resolution is 20 µs. They select the correlation windows; the TDOAs themselves come from the 100 kHz and 20 kHz rings. Shot assembly (Section 3.2) uses the event and tail records and runs on the processor.

### 4.5 Capture Rings and Job Scheduling (`ring_cap`, `filt_mb_dec5`, `evt_sched`)

The decimator `filt_mb_dec5` is a 63-tap linear-phase FIR (Kaiser window, $\beta = 6$, cut-off 7 kHz) with unit DC gain, 0.02 dB ripple up to 4 kHz and more than 71 dB rejection from 16 kHz. Its 31-sample group delay is removed from the output timestamps.

Both streams are written continuously into dual-port rings: 8192 × 72 bits for the shockwave path (82 ms at 100 kHz) and 4096 × 72 bits for the blast path (205 ms at 20 kHz). The scheduler assigns each event an identifier. It turns every shockwave into one shockwave job, and every blast candidate into one job per enabled blast band. A job is released once the last sample of its window is in the ring. A job whose window start could be overwritten during loading is dropped and reported as late. The processor can also submit jobs of its own, for example a blast retry on a shorter window or another band after a failed closure test (Section 3.3).

### 4.6 Correlation Engine (`xc_engine`)

A job turns one four-channel window into six correlations with only five transforms:

1. **Load** (`xc_loader`). The window is read from the ring and Tukey-tapered. Two real channels are packed into each complex sequence, $z_0 = x_0 + j x_1$ and $z_1 = x_2 + j x_3$, written in bit-reversed order and zero-padded to 2048 points.
2. **Two forward FFTs** (`fft_2048`). The FFT is radix-2 decimation-in-time, in place, with 18-bit data and twiddles and block floating point. It performs one butterfly per clock (11,264 butterflies) and takes 11,321 cycles per transform.
3. **Cross-spectra and weighting** (`xc_xspec`). The channel spectra are separated with the standard two-for-one identity [24],
   $$X_A[k] = \tfrac{1}{2}\left(Z[k] + Z^*[N-k]\right), \qquad X_B[k] = \tfrac{1}{2j}\left(Z[k] - Z^*[N-k]\right).$$
   The six cross-spectra $G_{ab} = X_b X_a^*$ are formed and weighted.
   - **XCORR mode** (default) applies the $\lvert H\rvert^2$ weight of the job's band from a ROM bank (shockwave 1–8 kHz; blast 300–3000 Hz or 150–1000 Hz), in two passes with a per-pair output shift.
   - **PHAT mode** normalizes to constant magnitude with a reciprocal-square-root ROM, scaling both components by the same real factor so the phase is exact.
4. **Three inverse FFTs.** Two Hermitian-symmetric cross-spectra are packed into one complex sequence, $W = G_A + jG_B$, so that $\mathcal{F}^{-1}\{W\} = r_A + j r_B$ yields two real correlations at once.
5. **Peak search** (`xc_peak`). For each pair over $\pm L$, the engine reports the integer-lag peak, its value, and the largest $\lvert r\rvert$ off the peak (the sidelobe). It also returns the correlation over $\pm(L+E)$, with $E = 16$, so that the processor's interpolator has taps beyond the search range. Without the extension, low-band blast peaks near $\pm L$ were biased by up to 35 µs.

Sub-sample refinement is done by the processor with a windowed-sinc interpolator on a 1/16-sample grid, which is valid because the correlation is band-limited.

**Table 6.** Measured cycle counts per job.

| Step                                          | Cycles (SW / MB)    |
| --------------------------------------------- | ------------------- |
| 2 × FFT + 3 × IFFT                            | 5 × 11,321          |
| Load, cross-spectra (two passes), peak search | 14,887 / 14,523     |
| **Job total, XCORR mode**                     | **71,492 / 71,128** |
| Job total, PHAT mode                          | ≈ 65,300            |

At 100 MHz a job takes 0.71 ms. With the 2 ms job budget, the engine needs at least 36 MHz, and the Stage-1 stream needs at least 24 MHz.

### 4.7 Processor Interface (`gsl_mm`)

`gsl_core` has no bus and no notion of which processor sits above it. `gsl_mm` adds one Avalon-MM slave for the registers and mailbox (64 KB window, fixed read latency 2), one pipelined Avalon-MM read master for replay, and one level interrupt. The registers cover control and status, health counters, the 31 configuration values (front-end gains, offsets and delay trims, mode, windows, lags, tapers and bands), the replay recording address and length, and processor-submitted jobs.

The mailbox `gsl_mbox` serializes everything the processor needs into an 8192-word ring of 32-bit words. There are five message types:

- **EV** (16 words): one Stage-1 event with its timestamp, class, features, shockwave onset and blast peak and onset.
- **TL** (5 words): a shockwave echo-tail end.
- **JOB** (2 words): a job was dispatched.
- **LATE** (2 words): a job was dropped.
- **RES** ($19 + 6(2(L+E)+1)$ words, 1585 for a shockwave job and 493 for a blast job): peak lags, peak values and sidelobes of the six pairs, exponents and shifts, and the lag windows.

The replay DMA `replay_dma` streams a recording from SDRAM into the replay FIFO at exactly the live frame rate, optionally looping. This lets the whole chain run on a board from recordings before the ADC exists.

The Platform Designer system contains a Nios V/g processor [31] (RISC-V with a single-precision FPU), 128 KB of on-chip RAM, a JTAG UART, the 64 MB SDRAM controller and `gsl_mm`. The same component can instead sit on the HPS lightweight bridge with replay from HPS memory, with no RTL change.

### 4.8 Processor Stage (Milestone C, Planned)

The processor's per-event tasks are those of Section 3 that do not touch samples:

- shot assembly from EV and TL messages, with the pairing and burst rules of Section 3.2;
- sub-sample refinement of the lag windows, and closure and peak-to-sidelobe tests, with blast retries submitted as processor jobs;
- least-squares directions $\hat{\mathbf{s}}$ and $\hat{\mathbf{n}}$;
- the drag-aware range and calibre fit with the fused bearing;
- reporting.

The fit is the costly part. A single-precision re-implementation on a 40 × 30 grid matched the double-precision code within 0.21 % in range and 0.08° in bearing on 49 shots, with the same calibre category on all of them. With the FPU latencies of the Nios V/g, it is estimated at 0.17–0.45 s per shot at 100 MHz, inside the 1.52 s blast deadline.

**Table 7.** Differences between the reference detector and the FPGA path.

| Function              | Reference detector              | FPGA / processor path                                     | Reason                                    |
| --------------------- | ------------------------------- | --------------------------------------------------------- | ----------------------------------------- |
| Operation             | One recording, offline          | Continuous stream, bursts                                 | Real-time requirement                     |
| Filters               | Zero-phase (forward-backward)   | Causal, delays removed from ring indices and timestamps   | Streaming                                 |
| Noise floor           | Whole-record statistics         | Streaming decimated trackers                              | Streaming                                 |
| Stage-1 rate          | Recording rate                  | 50 kHz behind a half-band decimator                       | Halves ring memory (134 M10K)             |
| Event history         | Whole recording                 | 164 ms rings, 80 ms slack                                 | Memory                                    |
| Correlation weighting | $\lvert H\rvert^2$ of the zero-phase band-pass, on the band-passed recording | Same weight applied to the tapered window in the frequency domain | One FFT size, no per-band filters |
| Sub-sample refinement | 16 × interpolated correlation   | Windowed sinc, 1/16 sample, on the returned lag window    | Cost                                      |
| Range fit             | Double precision, fine grid     | Single precision, 40 × 30 grid (planned)                  | Soft-processor FPU                        |
| Timestamps            | Sample index of the recording   | 64-bit sample counter, front-end and decimator delays removed | $\Delta t$ accuracy                   |

---

## 5. Error Budget

### 5.1 Performance Targets

The published PILAR performance table [4] gives ±2° azimuth, ±5° elevation, and range within ±10 % up to 200 m, ±20 % up to 600 m and ±30 % up to 1200 m. That table was obtained with **two** arrays, whereas this design uses one, so it is an ambitious reference rather than a like-for-like specification. The project's own accuracy targets are RMS errors over the 50–1000 m range, for two installations:

**Table 8.** Accuracy targets (RMS). Stationary is the default.

| Installation | Azimuth | Elevation | Range |
| --- | --- | --- | --- |
| Stationary (fixed mast or site) | 2° | 3° | 10 % |
| Moving (vehicle-mounted) | 5° | 5° | 15 % |

The moving targets allow for heading-reference error, platform motion and vehicle noise. Unless stated otherwise, results in this paper are compared with the stationary targets. Burst capability is set at 600 rounds per minute (one shot per 100 ms), and every shot must be reported within about 1.55 s of its shockwave (Section 3.2).

### 5.2 Direction Sensitivity

A Monte Carlo study (20,000 trials per direction, azimuth swept 0–110°, independent Gaussian errors on the six pair TDOAs, least-squares solution) gives the worst-case 95th-percentile direction errors in Table 9.

**Table 9.** Direction error versus per-pair TDOA error.

| $\sigma$ per pair | Azimuth 95 % (el 0°) | Azimuth 95 % (el 20°) | Elevation 95 % |
| ----------------- | -------------------- | --------------------- | -------------- |
| 1 µs              | 0.09°                | 0.10°                 | 0.09°          |
| 2 µs              | 0.18°                | 0.20°                 | 0.18°          |
| 5 µs              | 0.46°                | 0.49°                 | 0.46°          |
| 10 µs             | 0.91°                | 0.98°                 | 0.92°          |
| 20 µs             | 1.84°                | 1.95°                 | 1.83°          |

The rule of thumb is about 0.1° per microsecond of pair TDOA error. The regular tetrahedron is one of the optimum three-dimensional geometries for TDOA localization in the Cramér–Rao sense [38], consistent with the nearly equal azimuth and elevation errors in Table 9. With several arrays, hybrid TDOA and angle-of-arrival solutions reach the bound in closed form [53]. Azimuth, not elevation, is the binding constraint. Systematic errors such as microphone position or front-end phase do not average down like random errors, so the allocations below are treated as combined bias and noise.

### 5.3 TDOA Allocation and Front-End Requirements

A per-pair budget of 10 µs (95 %) gives about 0.9° of azimuth. Combined with 1° for a vehicle heading reference and 0.8° for a 5 m/s crosswind ($\arctan(5/343)$), the root-sum-square is about 1.6°, inside ±2°.

**Table 10.** Per-pair TDOA allocation (95 %).

| Contributor                               | Allocation | Requirement                       |
| ----------------------------------------- | ---------- | --------------------------------- |
| TDOA estimator (noise, echoes)            | 6 µs       | 100 kHz, sub-sample refinement    |
| Front-end phase mismatch between channels | 3 µs       | see below                         |
| Microphone position tolerance             | 3 µs       | ±1 mm per capsule (1 mm ≈ 2.9 µs) |
| Fixed-point FFT and PHAT                  | 1 µs       | bit-true comparison               |
| ADC inter-channel skew                    | 0.5 µs     | simultaneous-sampling ADC         |
| **Root-sum-square**                       | **7.4 µs** | ≈ 0.7° azimuth                    |

**Coupling high-pass.** A first-order high-pass with corner $f_c$ leads the signal by $\tau = \arctan(f_c/f)/(2\pi f)$. The current front-end notes specify a 16 Hz corner. At 300 Hz, where the blast carries much of its energy, that is a 28.3 µs lead, and a ±20 % capacitor spread makes it ±5.6 µs between channels. A 2 Hz corner reduces this to 3.5 ± 0.7 µs.

**Anti-alias filter.** Low-frequency group delay is $\sum_i 1/(Q_i\,2\pi f_{0,i})$. The current 2nd-order 7 kHz Butterworth has 32.2 µs; a 4th-order 25 kHz Butterworth has 16.6 µs, and 5 % component mismatch then costs 0.83 µs.

**Gain stage.** An op-amp with 1 MHz gain-bandwidth at a gain of 11 adds about 1.8 µs with ±0.5 µs part-to-part spread. A part with at least 10 MHz makes this negligible.

**ADC.** A multiplexed ADC delays channel $i$ by $i$ conversion times. Simulation of the board's on-board 12-bit multiplexed converter gave 2–7 µs of growing skew. It is deterministic, but it must be calibrated to below 0.5 µs. A 16-bit simultaneous-sampling converter such as the AD7606B [25] removes the problem. Dynamic range also favours it: a 50 m blast is about 20 times the level of a 1000 m blast.

The residual capsule and vent response is unknown and is best handled by a one-time per-channel calibration against a common source [11], applied through the `filt_cond` gain and delay trims.

### 5.4 Delay Budget

$\Delta t$ enters range directly, $\delta d/d = \delta\Delta t/\Delta t$. The allocation is $\max(0.5\ \text{ms},\ 0.5\,\%\ \text{of}\ \Delta t)$. The 0.5 ms floor keeps the error below 3 % at 50 m for $\alpha \ge 30°$; at long range, 0.5 % of $\Delta t$ remains far inside the ±30 % specification. A ±2 °C air-temperature sensor contributes about 0.35 % through $c$.

---

## 6. Evaluation Method

### 6.1 Data

**Table 11.** Data used in the evaluation.

| Data | Source | Content | Used for |
| --- | --- | --- | --- |
| Generator | Paper 1 [17] | 4 channels, 100 kHz; Whitham N-wave and far-field blast with ISO 9613-1 absorption, ground reflection, exponential drag, outdoor noise layers and discrete echoes | correlation-engine jobs, drag study, design-study arrays |
| Cipatat (real) | test range, PILAR-V sensor | 4 channels, 51.2 kHz, 24 bit; 17 shots at 88–764 m with surveyed shooter azimuth, elevation, distance and miss distance | reference detector, FPGA equivalence |
| Cipatat_synth | derived from Cipatat | 38 recordings: three Cipatat shots moved to new shooter and miss distances (60–1000 m), with the recording's own noise | reference detector, FPGA equivalence |
| Kabealo [28], [29] | public | 40 single-channel UMA-8 recordings at 9–27 m, 229 labelled shots, blast only | blast detection, negative test |

**Cipatat.** The recordings were made on a military test range with a PILAR-V acoustic sensor at 1.2–1.3 m above ground. They were compiled from at least 12 sensor units between 2014 and 2025, so site, weather and unit differ from shot to shot. Each recording stores its air temperature. The reference values come from the range's own survey.

The **development set** is the ten recordings with calibres up to 12.7 mm. Eight are single shots: two M16 (5.56 mm), three AK-47 (7.62×39), a Dragunov (7.62×54R), an AX338 (8.6×70) and a Steyr (12.7×99) at 300–764 m. One is a five-round MINIMI burst (7.62×51) at 304 m, fired at about 800 rpm. One is a sequence of five AK-47 shots at 88 m with a 4 m miss distance. A tenth cut (rec-steyr-2) ends before the blast and serves as a shockwave-only case. Recordings of larger calibres (14.5 mm to 120 mm, RPG-7) are outside the project limits and are not used.

The Stage-1 thresholds were tuned on this set, so it is a development set, not an independent test.

**Cipatat_synth.** Three development shots (rec-m16, rec-ak47, rec-steyr) were moved to new scenes ($D$, $b$). In the `real` method, the recording's own shockwave and blast are rescaled, stretched and re-timed with the generator's ratios. In the `model` method, they are regenerated with levels fitted to the recording. Both methods put the result on a four-channel noise bed cut from the same recording, and each file has its own ground truth.

### 6.2 Verification Levels

1. **Block level.** `fft_2048`, `xc_xspec`, `det_*` and `filt_hb_dec2` against double-precision references and bit-true Python models: DC, tones, arbitrary complex inputs, inverse round trip, saturation, plane-wave N-wave and blast signals, and a dead-microphone case.
2. **Correlation engine.** Synthetic and generator jobs in both modes, with ring addresses that wrap around.
3. **Core.** `gsl_core` playing recordings continuously, including the classifier, scheduler and engine. The real recordings are resampled to 100 kHz for this.
4. **System.** `gsl_mm` with the replay DMA and the mailbox read back through the registers.
5. **Equivalence with the reference.** The hardware's event list, from the bit-true chain, replaces Python's Stage 1, and the shots are compared (`core_cmp_python.py`).
6. **Implementation.** Quartus Prime Lite 24.1 synthesis, fitting and static timing analysis in all four slow and fast corners.

At levels 1–4 the RTL is compared **bit-exact** with a bit-true Python model: the conditioned and decimated streams, every event and tail record, every job, and every engine result including the lag windows. Results were confirmed in two simulators (Verilator 5.020 and Icarus Verilog 12, the latter with four-state logic as in ModelSim).

### 6.3 Metrics

- **Bearing error:** azimuth and elevation of the reported shooter direction against the survey. Azimuth is clockwise from north. One heading offset (1.1°) is fitted for the PILAR-V sensor and used for all shots.
- **Range error:** reported range against the surveyed distance, in percent.
- **Calibre:** category and class against the weapon fired.
- **Same shots:** the hardware and the reference give the same number of shots, the same classes, and SW and MB times within 2 ms.
- **TDOA error:** worst absolute error over the six pairs, per event; for the engine, the fixed-point error against a double-precision reference on the same windows.

---

## 7. Results

### 7.1 Reference Detector on Real Recordings

**Table 12.** Reference detector on the Cipatat development set (PILAR-V geometry, per-recording temperature).

| Quantity | Result |
| --- | --- |
| Rounds found | every round: MINIMI burst 5 of 5, 88 m sequence 5 of 5; single shots all found |
| Shockwave-only cut (rec-steyr-2) | detected; no range, as expected |
| Azimuth error against the survey | 2.28° RMS (9 recordings) |
| Elevation error against the survey | 2.0° RMS (earlier check on 8 shots) |
| Range error, 8 recordings at 300–764 m | 3.6 % RMS |
| Range error, 88 m sequence | +11 to +17 % (all 5 shots) |
| Calibre category (Stage 3 / Stage 4) | 9 of 9 / 9 of 9 |
| Calibre class (Stage 3 / Stage 4) | 9 of 9 / 8 of 9 |
| Burst azimuth (MINIMI, 5 rounds) | −0.5° to −2.3° |

Onset-guided shockwave timing, the two-band blast TDOA and the fused bearing (Section 3.3, 3.4) reduced the azimuth error from 2.88° to 2.28° RMS and the range error from 3.9 % to 3.6 %. They reduced the 88 m error from +20.9 % to +12.6 %. Against the stationary targets of Section 5.1, elevation (2.0°) and range (3.6 %) are met; azimuth (2.28°) is slightly above the 2° target.

The 88 m sequence is the hardest case. Its shockwave direction is biased: the top microphone leads by 70–160 µs, giving an elevation of 2–4° instead of 0°. At 88 m each degree of shockwave angle moves the range by about 3 m. Its measured SW-to-MB delay is also 7 ms longer than the survey geometry gives, so the survey itself may be off.

**Range method.** In an earlier check on eight development shots, the constant-speed equation of Section 2.4 with the measured directions and delay overestimated range by 30 % on average (34 % RMS, worst 50 % for 12.7 mm at 764 m). The drag-aware model with the surveyed miss distance gave 6.4 % RMS, or 3.7 % with each recording's own temperature and the doubtful Dragunov reference corrected. The ballistic library reproduces the measured SW-to-MB delays at the surveyed geometry within ±1 % for 5.56 mm, −3.5 to −7 % for 7.62×39 and −5 % for 12.7 mm.

**Calibre.** The variant (7.62×51 against 7.62×54R) swaps on two recordings, as expected for two nearly identical bullets. The category from the shockwave alone, which the early report uses, was right on only 7 of 10 recordings. It is therefore a hint and is not used to shorten the blast deadline.

### 7.2 Synthetic Distances

**Table 13.** Reference detector on Cipatat_synth (all 38 files located).

|  | rec-m16 `real` | rec-ak47 `real` | rec-steyr `real` | `model`, all three shots |
| --- | --- | --- | --- | --- |
| Located | 6 / 6 | 6 / 6 | 7 / 7 | 19 / 19 |
| Azimuth error | +0.4 to +1.6° | −0.5 to −3.2° | −1.1 to +0.8°; −8.9° at 1000 m | within ±0.5° |
| Range error | −0.7 to −3.8 % | −1.6 to +1.9 % | −1.9 to −4.5 %; −7.6 % at 300 m / 40 m | within ±1.2 % |
| Calibre category | small 6/6 | medium 6/6 | big 5/7 | 19/19 |

The weak spots are all in the 12.7 mm `real` files. That recording has a very strong, long terrain echo, still 20 dB above the noise 1.3 s after the shockwave. At 1000 m, the 0.5 Pa blast sits in that coda and its direction is bent by 8.9°.

Three Stage-1 rules of Section 3.2 came from these files and the 88 m sequence: the local-prominence test inside the echo tail, the blast-spectrum test for shockwave-like events, and the 75° pairing angle. The real recordings did not change at Stage 1 when they were added.

### 7.3 Hardware Against the Reference

**Table 14.** FPGA chain against its bit-true model and against the Python detector.

| Check | Result |
| --- | --- |
| RTL against bit-true model, core (4 Cipatat recordings at 100 kHz) | bit-exact: streams, events, tails, jobs, results, lag windows; no late job, overflow or late candidate |
| RTL against bit-true model, system (`gsl_mm`) | mailbox contents identical to the core level |
| RTL against bit-true model, synthetic (12 rec-m16 files, Stage 1 at 100 kHz) | 12 / 12 bit-exact |
| Same shots as Python, Cipatat | 8 / 9 |
| Same shots as Python, Cipatat_synth | 36 / 38 (34 / 38 with Stage 1 at 100 kHz) |
| TDOA against Python on the same windows | SW ≤ 4.4 µs; MB 300–3000 Hz ≤ 6.3 µs (one case 28 µs); MB 150–1000 Hz ≤ 37.5 µs |

None of the differences in shot detection is a hardware fault:

- **MINIMI burst:** on the 100 kHz resampled signal, the hardware events find all five blasts and Python's own Stage 1 finds three.
- **rec-m16 at 60 m / 10 m:** three Python candidates share one onset. The pairing takes the first and weakest of them, which loses to a blast echo; the hardware does not produce that weak event.
- **rec-steyr at 300 m / 40 m:** the hardware pairs it differently, and does so with Stage 1 at both rates.

The larger blast differences in the 150–1000 Hz band arise because the hardware applies the band weight to the tapered window, while Python band-passes the whole recording. Closure residuals were the same or smaller on the hardware side.

### 7.4 Implementation

**Table 15.** Quartus Prime Lite 24.1 results. All builds use virtual pins for the detector ports. Fmax = 1 / (clock period − worst setup slack) over all corners.

| Build | Board, clock | ALMs | M10K (of 553) | DSP | Worst setup slack | Fmax |
| --- | --- | --- | --- | --- | --- | --- |
| `gsl_mm`, Stage 1 at 50 kHz | DE10-Standard, 100 MHz | 21,979 (52 %) | 374 | 25 | +0.372 ns; hold +0.094 ns | ≈ 104 MHz |
| `gsl_core`, Stage 1 at 50 kHz | DE10-Nano, 80 MHz | 21,849 | 335 | 25 | +0.55 ns | ≈ 84 MHz |
| `gsl_mm`, Stage 1 at 100 kHz | DE10-Standard, 100 MHz | 21,585 | 508 | 24 | +0.327 ns | ≈ 103 MHz |
| `gsl_core`, Stage 1 at 100 kHz | DE10-Nano, 100 MHz | 21,365 | 469 | 24 | −1.507 ns (fails) | 87 MHz |

Memory, not logic, is the scarce resource. In the current build, the two capture rings take 108 M10K and the Stage-1 rings 144 M10K, two thirds of the 374 used. The FFT buffers take 40 and the mailbox 38. Moving Stage 1 to 50 kHz freed 134 M10K, leaving 179 free. That covers the Nios V's 128 KB on-chip RAM with about 50 blocks to spare.

Timing closure took ten steps, from 16.9 MHz in the first build to about 104 MHz. They registered every M10K output (steps 1–3), moved wide state arrays into MLAB (steps 4–5) and split single long cycles in `det_feat`, `det_cand` and `filt_cond` (steps 6–10). Every step stayed bit-exact against the models. The DE10-Nano's slower I7 speed grade misses 100 MHz but meets 80 MHz, more than twice the 36 MHz the design needs.

### 7.5 Correlation Engine on Generator Jobs

The first engine version ran in PHAT mode with band masks of 0.98–25 kHz for the shockwave and 98 Hz–2 kHz for the blast. It was bit-exact on ten jobs (four synthetic, six from generator scenarios at 200–600 m). The worst fixed-point TDOA error was 0.195 µs, one step of the 1/256-sample measurement grid at 20 kHz. On the generator jobs the worst pair TDOA error was 4.7–7.2 µs for shockwave windows and 3.9–5.6 µs for blast windows, and the blast bearing error was at most 0.25°. A blast job processed over all frequency bins was up to 23.8 µs off, so band limitation matters on the blast path. Peak-to-sidelobe ratios were 1.7–2.1 for blast jobs and 2.7–5.4 for shockwave jobs, so one threshold cannot serve both event types.

In XCORR mode the engine was bit-exact on nine synthetic jobs: shockwave and blast, each band, taper on and off, ring wrap, quiet input, a dead channel, and PHAT. TDOAs from its lag windows matched `xcorr_tdoa` on the same windows within 0.36 µs for the shockwave, and within one 1/16-sample step (3.1 µs) at 20 kHz for the blast.

### 7.6 Range and Bullet Deceleration

**Supersonic limit.** Under the project's Mach-1.1 rule, a calibre gives no shockwave beyond the distance where the bullet slows to Mach 1.1. At 15 °C this distance is about 710 m for 5.56 mm, 460 m for 7.62×39, 780 m for 7.62×51 and 7.62×54R, and beyond the 1000 m limit for 8.6×70 and 12.7 mm. Within the project range, 5.56 and 7.62 mm shots beyond these distances are blast-only and are not reported.

**Deceleration dominates range error.** Table 16 applies the constant-speed formula of Section 2.4 with **perfect** inputs (true $\Delta t$, true $\hat{\mathbf{m}}$, true $\hat{\mathbf{s}}$) to generator shots with the exponential drag model.

**Table 16.** Range error of the constant-speed formula under bullet drag, perfect inputs (first hand-fitted drag values).

| Caliber              | 200 m | 400 m | 600 m | 800 m  | 1000 m |
| -------------------- | ----- | ----- | ----- | ------ | ------ |
| Constant speed (any) | 0.0 % | 0.0 % | 0.0 % | 0.0 %  | 0.0 %  |
| 5.56 with drag       | +8 %  | +21 % | +48 % | +118 % | no SW  |
| 7.62 with drag       | +8 %  | +19 % | +41 % | +91 %  | +270 % |
| 12.7 with drag       | +3 %  | +7 %  | +11 % | +16 %  | +24 %  |

Against a 10 % range target, the constant-speed formula fails for 5.56 and 7.62 mm somewhere between 200 and 400 m regardless of measurement accuracy. The real recordings show the same: 34 % RMS for the constant-speed formula against 3.6 % for the drag-aware fit (Section 7.1). The exact percentages depend on the drag model [26]; the conclusion that a drag-aware solver is needed does not. In the generator, the drag-aware fit located 7.62×39 at 350 m, 5.56 mm at 600 m and 12.7 mm at 800 m within 1 % in range and 0.3° in bearing.

### 7.7 Latency

**Table 17.** End-to-end timeline from shockwave arrival, at the delays of two Cipatat shots. FPGA entries follow from the design (the classifier evaluates a candidate once 48 ms of data after it are in the rings); processor entries are estimates.

| Event | 5.56 mm, 306 m ($\Delta t$ = 0.45 s) | 12.7 mm, 764 m ($\Delta t$ = 1.10 s) |
| --- | --- | --- |
| Shockwave arrives | 0 | 0 |
| Shockwave event record (FPGA) | ≈ 50 ms | ≈ 50 ms |
| Shockwave TDOAs (FPGA) | ≈ 51 ms | ≈ 51 ms |
| Early report: shot, shockwave direction, calibre hint | ≈ 60 ms | ≈ 60 ms |
| Blast arrives | 0.45 s | 1.10 s |
| Blast event record and TDOAs, two bands (FPGA) | ≈ 0.50 s | ≈ 1.15 s |
| Final report: bearing, range, calibre (Nios V, 0.17–0.45 s fit) | ≈ 0.67–0.95 s | ≈ 1.32–1.60 s |

A shockwave-only shot is reported at the 1.52 s deadline plus the fit time. Latency is set by acoustic propagation, the classifier's look-ahead and the range fit; the correlation engine adds 0.7 ms per job.

### 7.8 Findings on the Reference Detector

**Common-mode noise defeats PHAT.** On the Cipatat recordings the background noise is largely common to all channels, and PHAT's whitening locked onto it at zero lag. Band-limited cross-correlation gave delays that agree with per-channel onsets within 20–50 µs. This is why `xcorr` is the default and why the hardware has an XCORR mode.

**Zero-phase filters move onsets early.** A zero-phase band-pass rings before the event, which placed blast onsets about 20 ms early on clean signals. Causal envelopes are about 1 ms late instead, and the hardware is causal by construction.

**Ground reflection.** With the array 1.2–2 m above ground, the reflected shock arrives 0.8–1.7 ms after the direct one, inside a correlation window. Onset-guided timing (Section 3.3) keeps the TDOA on the direct wave. On Cipatat the reflected-to-direct shockwave ratio was about 0.27. Multipath of both events and its effect on positioning systems is analysed in [43].

**N-wave duration.** Whitham's duration law matched the Cipatat N-waves within about 7 % once $T_N$ was measured between the two steepest rises. The PILAR-V sensor adds about 35 µs, which is subtracted. The earlier half-period estimate was 20–40 % short. A rise-time measurement that took the largest excursion near the event also measured the N-wave's linear ramp when the rear shock was the larger one; it now uses the leading excursion.

**Amplitude calibration.** The absolute calibration of the PILAR-V recordings is unknown. The detector uses an estimated 1520 Pa at full scale, from fitting the recordings. Range and bearing do not depend on it, but the peak term of the calibre fit does.

> **TODO:** regenerate the worked example of Fig. 1 with the current pipeline; its decoded values (panel f) come from the earlier threshold detector and GCC-PHAT.

### 7.9 Public Datasets and Field Trial

Kabealo's recordings are single-channel and contain blasts only, so they test blast classification and, under the supersonic-only rule, should produce no shot. With shot assembly, 218 of the 229 labelled shots were found, plus 160 extra events, of which 106 were flagged as echo risks. 227 of the 229 blasts were classified as blasts rather than shockwaves.

**Table 18.** Detection on other public recordings.

| Dataset / weapon     | Recordings | SW detected | SW false (blast accepted as SW) | MB detected |
| -------------------- | ---------- | ----------- | ------------------------------- | ----------- |
| Cadre M16 [30]       | `[ ]`      | `[ ]`       | `[ ]`                           | `[ ]`       |
| C3GD                 | `[ ]`      | `[ ]`       | `[ ]`                           | `[ ]`       |

**Table 19.** Localization with the project array (Milestone D).

| Range   | Shots | Azimuth error 95 % | Elevation error 95 % | Range error | Notes |
| ------- | ----- | ------------------ | -------------------- | ----------- | ----- |
| `[ ]` m | `[ ]` | `[ ]`              | `[ ]`                | `[ ]`       | `[ ]` |

> **TODO:** describe the array survey, synchronization, environmental logging and ground-truth method for the field trial, as required by Paper 1's Section 4.1.

---

## 8. Discussion

### 8.1 What Depends on Timing and What Depends on Calibration

The results separate into two groups. Quantities derived from TDOAs alone, namely the blast bearing and the shockwave direction, do not depend on the absolute calibration of the microphone chain. In the generator tests they were also insensitive to the assumed sound speed (air at 40 °C with the detector assuming 343 m/s) and to waveform shapes that differ from the model. Their error tracked the per-pair timing error as Table 9 predicts. Quantities derived from amplitudes, namely the miss distance from $\Delta P$, Method B and the peak term of the calibre fit, depend on the detector's assumed calibration. On the PILAR-V recordings that calibration is itself an estimate.

The vector range equation removes calibration from range. It does not make the Mach number observable. With one array, $\hat{\mathbf{m}}$, $\hat{\mathbf{s}}$ and $\Delta t$ fix $d$, and $d\,\hat{\mathbf{m}} = x\hat{\mathbf{t}} + y\hat{\mathbf{s}}$ confines $\hat{\mathbf{t}}$ to the plane of $\hat{\mathbf{m}}$ and $\hat{\mathbf{s}}$. That leaves four unknowns (the in-plane angle of $\hat{\mathbf{t}}$, $x$, $y$ and $M$) and three equations, so a one-parameter family of trajectories fits the timing and directions exactly. This is the single-array ambiguity noted in [4]. A drag model removes it: muzzle velocity and decay length are known per calibre, so the Mach number at emission follows from the path length. The remaining unknown is the calibre, which the N-wave duration and peak select. $T_N$ is a time, not a level, so this part needs no absolute calibration. The fit of Section 3.4 uses both, weighting the peak loosely.

### 8.2 Ballistics Limit Range

Once the bullet decelerates, the constant-speed equation exceeds the range target by a wide margin, both in simulation (Table 16) and on real recordings (34 % RMS). Measured timing errors, by contrast, are a small fraction of $\Delta t$. Better timing therefore cannot improve range; a better ballistic model can. The array observes only the local Mach number at the emission point, the N-wave, the directions and the delay. Muzzle velocity and drag are never observed, so the range solver needs a ballistic table that belongs to the detector and comes from independent published data [26]. With such a table, the drag-aware fit reached 3.6 % RMS on the real recordings at 300–764 m. Its residual error follows the table: the library reproduces measured delays within ±1 % for 5.56 mm but 3.5–7 % short for 7.62×39. Manufacturer data for the ammunition actually used would tighten it.

### 8.3 What the Tests Establish

The simulations establish that the hardware logic is correct (bit-exact at every block, also on real recordings), that it meets its throughput and latency budgets with large margin, and that it closes timing at 100 MHz on the target device. The equivalence tests establish that the hardware's continuous, causal Stage 1 finds the same shots as the offline reference.

The real recordings establish that the reference detector works on a fielded sensor at 88–764 m, with bursts and strong terrain echoes. They do not establish field performance in general, for three reasons. The Stage-1 thresholds were tuned on the same development set, so its numbers are optimistic. The synthetic distances are derived from three of the same shots. And all real recordings come from one sensor type on one kind of site. An independent test set and a field trial with the project's own array remain necessary.

### 8.4 Relation to Existing Systems

PILAR reports ±2° azimuth and ±5° elevation with two arrays [4]. Boomerang uses a single mast-mounted array on a vehicle [8]. With a single PILAR-V sensor (0.36 m aperture), the reference detector reached 2.28° RMS in azimuth and 2.0° RMS in elevation against the survey on the development set. These figures include the real sensor, site, weather and survey errors, with one fitted heading offset. They are of the same order as the published two-array figures. A like-for-like comparison would need the same shots processed by both systems.

Other published figures span a wide range. For one compact wearable node, Sallai *et al.* report a bearing error below 1° and range within about 5 % [33]. Mäkinen and Pertilä report 2–10 % on calibre, speed and miss distance at 25–75 m [34]. Abiri and Pourmohammad locate an AK-47 within 30 m at 400 m from shockwaves alone [40]. Borzino *et al.* estimate directions for shots 929–1166 m away at −10 to −5 dB SNR [35]. Barboza *et al.* report 12.6° RMS on real multi-shooter recordings [42], and phase-based delay estimation gave 0.9° angle uncertainty on a two-microphone unit [39]. A city-wide network reached 15 m for 96 % of shots with six or more sensors [37]. Our 2.28° azimuth and 3.6 % range at 300–764 m on a fielded sensor sit inside this spread, but none of these figures come from the same shots, sensors or sites.

---

## 9. Limitations and Future Work

**Limitations.**

- The real-recording results come from a development set that was also used to tune Stage 1, and from one sensor type.
- No part of the hardware has run on a board. The processor software beyond reading the mailbox is not written, so directions, range and calibre are not yet produced on the hardware path.
- The Stage-1 times on the hardware have 20 µs resolution. They only place windows, but the onset-guided shockwave TDOA of the reference detector needs per-channel onsets, which the hardware does not yet deliver.
- The `local_prom` feature used by the latest Python shot-assembly rules is not yet in the hardware event record.
- The hardware has no clip flag, and the ADC interface is not built; replay from SDRAM is the only source.
- Absolute amplitude calibration of the real recordings is estimated, not measured.
- The Stage-1 rise limit of 0.10 ms has been tested only up to 60 m miss distance; farther bullet paths have slower shock fronts (Section 3.2).
- The generator used for the hardware and drag studies has a muzzle-blast level that is too strong at long range and no blast directivity (Paper 1 [17], Section 5.4); the Cipatat_synth files avoid this by using levels fitted to the recordings.

**Future work.**

1. **Milestone C:** processor software on the Nios V/g (or the HPS) with shot assembly, sub-sample refinement, closure-based retries, least-squares directions and the single-precision drag fit; then the complete chain on a board, replaying the Cipatat recordings from SDRAM.
2. Per-channel onsets and the `local_prom` feature in the hardware event record.
3. **Milestone D:** a simultaneous-sampling ADC interface, a front end with a ≤ 2 Hz coupling corner, a 4th-order 25 kHz anti-alias filter and a ≥ 10 MHz op-amp, per-channel delay calibration through `filt_cond`, and GNSS pulse-per-second timestamping.
4. An independent real test set, and a field trial with a surveyed array and shooter positions, logged weather, and the metrics of Section 6.3.
5. Manufacturer ballistic data for the ammunition in use, and wind compensation from an anemometer.
6. The multi-array configuration needed to resolve the trajectory without a ballistic model [4].
7. A shockwave rise limit that scales with the N-wave duration, or multiscale edge detection [36], for bullets passing far from the array.
8. Retry with secondary correlation peaks and microphone subsets when a closure loop fails [35], and phase-based delay estimation [39] as an alternative estimator.
9. Vehicle-noise suppression for the moving installation, for example spectral subtraction frozen during impulsive events [44].

---

## 10. Conclusion

This paper presented the detection side of an open, single-array gunshot locator. The reference detector classifies shockwave and blast events by their own features, assembles shots and bursts by pairing each shockwave with its blast, measures six TDOAs per event by band-limited cross-correlation, and fits range and calibre with a drag-aware model and its own sourced ballistic library. Its constant-speed range equation was shown to be identical to the PILAR vector form $d = c\,\Delta t/(1 - \hat{\mathbf{m}}\cdot\hat{\mathbf{s}})$. Bullet deceleration makes that equation overestimate range by tens of percent, in simulation and on real recordings. On nine test-range recordings from a PILAR-V sensor, the detector found every round, located the shooter within 2.28° RMS in azimuth, chose the calibre category right in 9 of 9 recordings, and estimated range within 3.6 % RMS at 300–764 m.

The real-time FPGA architecture runs the event classifier continuously at 50 kHz, computes band-weighted correlations for every event in 0.71 ms, and hands events and lag windows to a soft processor through a mailbox. It is bit-exact against its Python models, finds the same shots as the reference on 8 of 9 real and 36 of 38 synthetic-distance recordings, and closes timing at 100 MHz on a Cyclone V SX with 52 % of the logic and 68 % of the block memory. The processor software, the hardware front end and a field trial with the project's own array (`[ ]`) complete the system and will be reported separately.

**Code availability.** All code, configuration and verification scripts are available at https://github.com/rizki-ap/GSL (commit `403eeea`; to be tagged). The RTL is in `verilog/rtl`, the bit-true models in `verilog/model`, and every simulation is reproduced with `make` in `verilog/sim` (`make fft`, `xc`, `det_*`, `core`, `soc`). The Quartus builds use `verilog/syn/syn_check.tcl`, and the DE10-Standard project is in `verilog/boards/de10_standard`. See `verilog/docs/SIMULATION.md` and `verilog/docs/implementation_report.md`.

---

## References

[1] R. C. Maher, "Acoustical characterization of gunshots," in *Proc. IEEE Workshop on Signal Processing Applications for Public Security and Forensics (SAFE)*, Washington, DC, USA, 2007. *(verify location and pages)*

[2] J. R. Aguilar, "Gunshot location systems: The transfer of the sniper detection technology from military to civilian applications," in *Proc. IEEE Int. Carnahan Conf. Security Technology (ICCST)*, 2013. *(verify venue and pages)*

[3] A. L. L. Ramos, "On acoustic gunshot localization systems," in *Proc. Society for Design and Process Science (SDPS)*, Nov. 2015.

[4] F. Magand, A. Donzier, and F. Molliex, "PILAR acoustic gunshot detection & localization system: Principles of acoustic localization of small caliber gunshots," in *Proc. CFA/DAGA'04*, Mar. 2004, pp. 563–564.

[5] G. B. Whitham, "The flow pattern of a supersonic projectile," *Commun. Pure Appl. Math.*, vol. 5, no. 3, pp. 301–348, 1952.

[6] R. Stoughton, "Measurements of small-caliber ballistic shock waves in air," *J. Acoust. Soc. Am.*, vol. 102, no. 2, pp. 781–787, 1997.

[7] G. L. Duckworth, D. C. Gilbert, and J. E. Barger, "Acoustic counter-sniper system," in *Proc. SPIE*, vol. 2938, 1997.

[8] J. A. Mazurek, J. E. Barger, M. Brinn, R. J. Mullen, D. Price, S. E. Ritter, and D. Schmitt, "Boomerang mobile counter shooter detection system," in *Proc. SPIE*, 2005. *(verify volume and pages)*

[9] J. Sallai, P. Völgyesi, K. Pence, and Á. Lédeczi, "Fusing distributed muzzle blast and shockwave detections," in *Proc. 14th Int. Conf. Information Fusion*, Chicago, IL, USA, Jul. 2011.

[10] T. Damarla, G. T. Whipps, and L. M. Kaplan, "Sniper localization for asynchronous sensors," in *Proc. 26th Army Science Conf.*, Orlando, FL, USA, Dec. 2008.

[11] Ç. Akman, T. Sönmez, Ö. Özuğur, A. B. Başlı, and M. K. Leblebicioğlu, "Sensor fusion, sensitivity analysis and calibration in shooter localization systems," *Sens. Actuators A: Phys.*, vol. 271, pp. 66–75, 2018.

[12] Ç. Akman, "Multi shooter localization with acoustic sensors," M.S. thesis, Dept. Electr. Electron. Eng., Middle East Technical Univ., Ankara, Turkey, 2017.

[13] D. Nguyen, P. Aarabi, and A. Sheikholeslami, "Real-time sound localization using field-programmable gate arrays," in *Proc. IEEE ICASSP*, 2003. *(verify pages)*

[14] B. da Silva, L. Segers, A. Braeken, and A. Touhafi, "Runtime reconfigurable beamforming architecture for real-time sound-source localization," in *Proc. 26th Int. Conf. Field Programmable Logic and Applications (FPL)*, 2016.

[15] R. M. Untsa, F. S. Akbar, A. A. F. P., M. Muhsin, and N. Rachmaningrum, "Detection of gunshot direction on gunshot locator using TDOA (time difference of arrival)," *MITOR: Jurnal Teknik Elektro*. *(verify volume, year and author initials)*

[16] J. Svatos, J. Belak, and J. Holub, "System for acoustic detection," in *Proc. 24th IMEKO TC4 Int. Symp.*, Palermo, Italy, Sep. 2020.

[17] R. Ardianto, D. Darlis, and S. Prawirasastra, "Physics-based gunshot acoustic signal generation using analytical shockwave and muzzle-blast models," in preparation (Paper 1).

[18] Y. T. Chan and K. C. Ho, "A simple and efficient estimator for hyperbolic location," *IEEE Trans. Signal Process.*, vol. 42, no. 8, pp. 1905–1915, Aug. 1994.

[19] A. Farina, "Simultaneous measurement of impulse response and distortion with a swept-sine technique," in *Proc. 108th Audio Engineering Society Convention*, Feb. 2000. *(verify preprint number)*

[20] C. H. Knapp and G. C. Carter, "The generalized correlation method for estimation of time delay," *IEEE Trans. Acoust., Speech, Signal Process.*, vol. 24, no. 4, pp. 320–327, Aug. 1976.

[21] J. Chen, J. Benesty, and Y. A. Huang, "Time delay estimation in room acoustic environments: An overview," *EURASIP J. Adv. Signal Process.*, vol. 2006, Art. no. 026503, 2006.

[22] M. Brandstein and D. Ward, Eds., *Microphone Arrays: Signal Processing Techniques and Applications*. Berlin, Germany: Springer-Verlag, 2001.

[23] Terasic Technologies, "DE10-Standard user manual." *(verify revision)*

[24] A. V. Oppenheim and R. W. Schafer, *Discrete-Time Signal Processing*, 3rd ed. Upper Saddle River, NJ, USA: Pearson, 2010.

[25] Analog Devices, "AD7606B: 8-channel DAS with 16-bit, bipolar input, simultaneous sampling ADC," data sheet. *(verify title and revision)*

[26] R. L. McCoy, *Modern Exterior Ballistics: The Launch and Flight Dynamics of Symmetric Projectiles*. Atglen, PA, USA: Schiffer Military History, 1999.

[27] T. Nakatani, T. Yoshioka, K. Kinoshita, M. Miyoshi, and B.-H. Juang, "Speech dereverberation based on variance-normalized delayed linear prediction," *IEEE Trans. Audio, Speech, Lang. Process.*, vol. 18, no. 7, pp. 1717–1731, 2010. *(verify)*

[28] R. Kabealo and S. J. Wyatt, "Gunshot/Gunfire Audio Dataset," Zenodo, 2022. doi: 10.5281/zenodo.7004819. *(confirm version vs. concept DOI)*

[29] R. Kabealo *et al.*, "A multi-firearm, multi-orientation audio dataset of gunshots," *Data in Brief*, 2023. doi: 10.1016/j.dib.2023.109091. *(verify title and full author list)*

[30] Cadre Research Labs, "Gunshot audio recordings," [Online]. Available: https://cadreforensics.com/audio/ *(verify title and access date)*

[31] Altera Corporation, "Nios V processor reference manual." *(verify revision)*

[32] Terasic Technologies, "DE10-Nano user manual." *(verify revision)*

[33] J. Sallai, W. Hedgecock, P. Völgyesi, A. Nádas, G. Balogh, and Á. Lédeczi, "Weapon classification and shooter localization using distributed multichannel acoustic sensors," *J. Syst. Archit.*, vol. 57, pp. 869–885, 2011, doi: 10.1016/j.sysarc.2011.04.003.

[34] T. Mäkinen and P. Pertilä, "Shooter localization and bullet trajectory, caliber, and speed estimation based on detected firing sounds," *Appl. Acoust.*, vol. 71, no. 10, pp. 902–913, 2010, doi: 10.1016/j.apacoust.2010.05.021.

[35] Â. M. C. R. Borzino, J. A. Apolinário Jr., and M. L. R. de Campos, "Consistent DOA estimation of heavily noisy gunshot signals using a microphone array," *IET Radar, Sonar Navig.*, vol. 10, no. 9, pp. 1519–1527, 2016, doi: 10.1049/iet-rsn.2016.0015.

[36] B. M. Sadler, T. Pham, and L. C. Sadler, "Optimal and wavelet-based shock wave detection and estimation," *J. Acoust. Soc. Am.*, vol. 104, no. 2, pp. 955–963, 1998.

[37] R. B. Calhoun, C. Dunson, M. L. Johnson, S. R. Lamkin, W. R. Lewis, R. L. Showen, M. A. Sompel, and L. P. Wollman, "Precision and accuracy of acoustic gunshot location in an urban environment," ShotSpotter Tech. Note 098, Jan. 2020.

[38] B. Yang and J. Scheuing, "Cramér–Rao bound and optimum sensor array for source localization from time differences of arrival," in *Proc. IEEE ICASSP*, vol. IV, Philadelphia, PA, USA, 2005, pp. 961–964.

[39] J. Svatos, M. Maxa, and J. Holub, "Phase-based spectral method for accurate impulse acoustic event localization," *Measurement*, vol. 284, Art. no. 122256, 2026, doi: 10.1016/j.measurement.2026.122256.

[40] A. Abiri and A. Pourmohammad, "The bullet shockwave-based real-time sniper sound source localization," *IEEE Sensors J.*, vol. 20, no. 13, pp. 7253–7264, 2020, doi: 10.1109/JSEN.2020.2978814.

[41] U. Libal and K. Spyra, "Wavelet based shock wave and muzzle blast classification for different supersonic projectiles," *Expert Syst. Appl.*, vol. 41, pp. 5097–5104, 2014, doi: 10.1016/j.eswa.2014.02.037.

[42] W. G. Barboza, J. A. Apolinário Jr., F. A. C. Bastos, and A. L. L. Ramos, "Acoustic DoA estimation of gunshots via ILS-based data association in nearly simultaneous multi-shooter scenarios," 2026. *(verify venue)*

[43] A. L. L. Ramos, S. Holm, S. Gudvangen, and R. Otterlei, "The multipath propagation effect in gunshot acoustics and its impact on the design of sniper positioning systems," in *Proc. SPIE 8711*, 2013, p. 87110A, doi: 10.1117/12.2018739.

[44] A. L. L. Ramos, S. Holm, S. Gudvangen, and R. Otterlei, "A spectral subtraction based algorithm for real-time noise cancellation with application to gunshot acoustics," *Int. J. Electron. Telecommun.*, vol. 59, no. 1, pp. 93–98, 2013, doi: 10.2478/eletel-2013-0011.

[45] S. Jin, D. Kim, H. S. Kim, C. H. Lee, J. S. Choi, and J. W. Jeon, "Real-time sound source localization system based on FPGA," in *Proc. IEEE Int. Conf. Industrial Informatics (INDIN)*, Daejeon, Korea, Jul. 2008.

[47] J. Scheuing and B. Yang, "Disambiguation of TDOA estimation for multiple sources in reverberant environments," *IEEE Trans. Audio, Speech, Lang. Process.*, vol. 16, no. 8, pp. 1479–1489, 2008, doi: 10.1109/TASL.2008.2004533.

[48] A. Chacón-Rodríguez, P. Julián, L. Castro, P. Alvarado, and N. Hernández, "Evaluation of gunshot detection algorithms," *IEEE Trans. Circuits Syst. I*, vol. 58, no. 2, pp. 363–373, 2011, doi: 10.1109/TCSI.2010.2072052.

[49] H. E. Bass, B. A. Layton, L. N. Bolen, and R. Raspet, "Propagation of medium strength shock waves through the atmosphere," *J. Acoust. Soc. Am.*, vol. 82, no. 1, pp. 306–310, 1987.

[50] Á. Lédeczi, A. Nádas, P. Völgyesi, G. Balogh, B. Kusy, J. Sallai, G. Pap, S. Dóra, K. Molnár, M. Maróti, and G. Simon, "Countersniper system for urban warfare," *ACM Trans. Sensor Networks*, vol. 1, no. 2, pp. 153–177, 2005.

[51] P. Völgyesi, G. Balogh, A. Nádas, C. B. Nash, and Á. Lédeczi, "Shooter localization and weapon classification with soldier-wearable networked sensors," in *Proc. ACM MobiSys*, San Juan, Puerto Rico, Jun. 2007, pp. 113–126.

[52] Á. Lédeczi, P. Völgyesi, M. Maróti, G. Simon, G. Balogh, A. Nádas, B. Kusy, S. Dóra, and G. Pap, "Multiple simultaneous acoustic source localization in urban terrain," IEEE, 2005, pp. 491–496. *(verify venue)*

[53] L. Kraljević, M. Russo, M. Stella, and M. Sikora, "Free-field TDOA-AOA sound source localization using three soundfield microphones," *IEEE Access*, vol. 8, 2020, doi: 10.1109/ACCESS.2020.2993076.

[54] S. D. Beck, "Who fired when: Associating multiple audio events from uncalibrated receivers," in *Proc. AES Int. Conf. Audio Forensics*, Porto, Portugal, Jun. 2019.

[46] T. Damarla, L. M. Kaplan, and G. T. Whipps, "Sniper localization using acoustic asynchronous sensors," *IEEE Sensors J.*, vol. 10, no. 9, pp. 1469–1478, 2010, doi: 10.1109/JSEN.2010.2045496.

---

## Pre-submission checklist (delete this section)

1. **Permission for the Cipatat recordings (§6.1, §7.1–7.3):** they come from a military test range. Obtain written permission to publish results, sensor details and the site name, or anonymize them.
2. **Independent test set:** the Cipatat development set was used to tune Stage 1. Hold out recordings (or obtain new ones) and report them separately from the development results.
3. **Field trial (§7.9, abstract, §10):** fill Tables 18–19 and every `[ ]`. Describe the array survey, synchronization, weather and shooter ground truth.
4. **Regenerate all results** from a tagged commit and archive the logs; the values here were transcribed from `python/project.md`, `sound/*/metadata.md` and `verilog/*/readme.md`. In particular, rerun Table 12 in one pass so that azimuth, elevation and range come from the same pipeline version (the elevation figure is from an earlier check).
5. **Fig. 1:** regenerate the worked example with the current pipeline (xcorr TDOA, drag fit), and add `fig_decoding_overview.png` to `publication/` (it is referenced but not in the folder).
6. **Run on a board:** Milestone C software on the Nios V/g, then replay the Cipatat recordings from SDRAM and compare with Table 14.
7. **Hardware gaps:** per-channel onsets and `local_prom` in the event record (§9).
8. **Range bracket (§2.4):** start the constant-speed bracket at $r = b/\beta$ or remove the `constant` option.
9. **References added 4–5 Dec 2026 ([33]–[54]):** verify [42] and [45]; renumber in order of first appearance.
10. **Code availability (§10):** `verilog/rtl` and `verilog/model` are currently excluded by `verilog/.gitignore`; publish them with the tagged commit or change the statement.
9. **Conical-front error (§2.3):** quantify the plane-wave error for the shockwave at small miss distances.
10. **Platform naming:** `python/project.md` "On the Horizon" still names a DE10-Nano with its multiplexed ADC as the hardware target; make it consistent with §4.1 and §5.3.
11. **Targets (§5.1):** accuracy targets set by the user on 1 Dec 2026 (stationary 2° / 3° / 10 % RMS, moving 5° / 5° / 15 % RMS). Confirm the latency and burst-rate requirements; state clearly that the PILAR table is for two arrays.
12. **References:** verify every entry marked *(verify)*, in particular [10], [13], [15], [29], [31] and [32]. Renumber in order of first appearance ([31] and [32] are cited in Section 4 but numbered last).
13. **Figures:** Fig. 2 reuses `gsl_geometry.svg` from Paper 1; confirm that it renders next to this file, or redraw with $d$, $x$, $y$, $\hat{\mathbf{m}}$, $\hat{\mathbf{s}}$ labelled. Consider replacing the Mermaid Fig. 4 with the block diagram in `verilog/docs/img/impl_architecture.png`.
