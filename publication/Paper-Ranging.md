# Bullet Deceleration Limits Single-Array Acoustic Shooter Ranging: An Exact Range Equation with Drag and a Drag-Aware Range and Calibre Fit

> **Draft status (4 Dec 2026).** Paper 1 of the publication plan (ranging). It uses the reference detector and generator of the GSL repository (commit `403eeea`) and the Cipatat test-range recordings. Results are transcribed from `sound/Cipatat_ori/metadata.md`, `sound/Cipatat_ori/sw_mb_range_results.md`, `python/project.md` and `claude/gunshot-project-rules.md`. The drag-corrected range identity (Section 3.2) and Table 3 were computed on 4 Dec 2026 with `gs_gen_physic.shock_geometry_drag`. Values still to be computed are `[ ]`; items marked **TODO** need action. See the checklist at the end (delete before submission).
> **Overlap.** This paper reuses the range analysis of the detector companion paper [18] (its Sections 2.4, 3.4, 7.1 and 7.6). That paper must cite this one and shorten those sections, so that the results are not published twice.

---

Author : Rizki Ardianto (edes) ;   Denny Darlis ;   Saladin Prawirasastra (bibin)

Telkom University, Bandung, Indonesia

---

## Abstract

A single compact microphone array can estimate the range to a shooter from the delay between the ballistic shockwave and the muzzle blast and from the propagation directions of the two events. The equations in use assume a bullet travelling at constant speed. We show that the scalar range equation in Mach number and miss distance is algebraically identical to the vector form $d = c\,\Delta t/(1 - \hat{\mathbf{m}}\cdot\hat{\mathbf{s}})$ of the PILAR system, and derive its exact generalization to a decelerating bullet:

$$
d = \frac{c\,\Delta t - x\left(1/M_e - 1/\bar{M}\right)}{1 - \hat{\mathbf{m}}\cdot\hat{\mathbf{s}}},
$$

where $x$ is the path length to the shock emission point, $M_e$ the local Mach number there and $\bar{M}$ the mean Mach number over the path. The correction term is always positive with drag, so the constant-speed equation overestimates range, by 4–22 % at 200 m and by 10 % to more than 100 % at 400–600 m for common rifle calibres, even with perfect measurements. Timing accuracy cannot fix this; a ballistic model can. We therefore fit range, trajectory and calibre jointly with an exponential drag law whose parameters are computed from published muzzle velocities and G1/G7 ballistic coefficients, using the shockwave direction, the delay, and the N-wave duration and peak. On nine test-range recordings from a PILAR-V sensor (5.56 to 12.7 mm, 88–764 m), the constant-speed equation overestimated range by 30 % on average (34 % RMS), while the drag-aware fit gave 3.6 % RMS over the eight recordings at 300–764 m and chose the calibre category correctly on all nine. On 38 recordings derived from three of them at new shooter and miss distances (60–1000 m), the range error was within −7.6 to +1.9 %. Within a 1000 m design range the method is bounded by the distance at which the bullet falls below Mach 1.1, about 460 m for 7.62×39 and 710–780 m for 5.56 and 7.62×51.

**Keywords:** shooter localization, acoustic ranging, ballistic shockwave, muzzle blast, bullet drag, exterior ballistics, microphone array, time difference of arrival, calibre estimation

---

## 1. Introduction

Acoustic gunshot localization systems detect two events from a supersonic shot [1]–[3]. The ballistic shockwave is radiated continuously by the bullet's Mach cone and arrives first, in a direction fixed by the trajectory and the Mach number [6], [7]. The muzzle blast is radiated from the weapon and arrives later, from the shooter's direction. A compact array that measures the direction of each event and the delay between them can estimate both bearing and range from a single shot, which is the principle of the PILAR and Ferret systems [3], [24] and of the BBN counter-sniper and Boomerang systems [4], [5].

The range equations of these systems assume that the bullet keeps its muzzle speed. Real rifle bullets lose 20–45 % of their speed within 400 m. Bédard and Paré [24] limited the constant-speed expression to ranges below about 400 m and used the shockwave's peak and period beyond it; the effect on range has also been noted in [3], [8], and distributed systems avoid it by multilaterating the blast across many sensors [11] or by fusing detections from several nodes [9], [10], [15]. Single-node methods handle it in different ways. Mäkinen and Pertilä [12] fit a shockwave model with a speed term, and Abiri and Pourmohammad [13] use the bullet's deceleration to range from the shockwave alone (see also [14]). The closest work is Lo and Ferguson [8]. They replace the constant-speed equation with a power-law drag model ($dv/dt = -C_b^{-1} v^{3/2}$), solve for the detach point numerically or as the root of a sixth-order polynomial, and show on field data (5.56 and 7.62 mm at 75–475 m, a 15 m near-linear array in a plane) that the constant-speed equation is biased at long range while their method reaches radial errors of 0.8–21 m at the 90th percentile in low wind. Their method assumes the calibre known, with $V_0$ and $C_b$ measured from the bullets' velocity profiles, and places the analysis windows at arrival times predicted from the survey. Three questions remain open: how large the constant-speed error is with perfect inputs and where it comes from in closed form; whether a drag model built from published ammunition data, rather than measured velocity profiles, is accurate enough; and whether range and calibre can be found together, blind, from a compact three-dimensional array on a fielded sensor.

This paper makes four contributions:

1. a proof that the scalar constant-speed range equation and the PILAR vector form are identical, with its validity bracket and conditioning (Section 2);
2. an exact range equation for a decelerating bullet, written in the two measured directions, which isolates the ballistic term and gives the error of the constant-speed equation in closed form (Section 3); it is equivalent to the numerical formulation of [8] but needs no root-finding to evaluate the bias;
3. a drag-aware fit of range, trajectory and calibre jointly, against a ballistic library computed from published ammunition data, with the bound it places on detection range and reporting time (Section 4); and
4. an evaluation on test-range recordings from a PILAR-V sensor and on synthetic recordings derived from them (Sections 5–6).

The detector and the signal generator used here are described in companion papers [17], [18]. This paper concerns only range and calibre.

---

## 2. Constant-Speed Range Equations

### 2.1 Geometry and Notation

Let $\hat{\mathbf{t}}$ be the unit bullet direction, $c$ the speed of sound, $v$ the bullet speed and $M = v/c$ its Mach number. At the array, $\hat{\mathbf{s}}$ is the unit propagation direction of the shockwave and $\hat{\mathbf{m}}$ that of the blast, pointing from the shooter to the array; the shooter's direction is $\hat{\mathbf{n}} = -\hat{\mathbf{m}}$. Both directions are measured from the time differences of arrival (TDOAs) across the array, estimated by band-limited cross-correlation [19], with a plane-wave fit [18]. The shock ray leaves the trajectory at the Mach angle, so

$$
\hat{\mathbf{t}}\cdot\hat{\mathbf{s}} = \frac{1}{M}.
$$

The shock that reaches the array is emitted at the detach point, a distance $x$ along the trajectory from the muzzle, and travels a distance $y$ along $\hat{\mathbf{s}}$ (Fig. 1). With $d$ the muzzle-to-array distance,

$$
d\,\hat{\mathbf{m}} = x\,\hat{\mathbf{t}} + y\,\hat{\mathbf{s}}, \qquad
\Delta t = t_{\mathrm{mb}} - t_{\mathrm{sw}} = \frac{d}{c} - \left(t_b(x) + \frac{y}{c}\right),
$$

where $t_b(x)$ is the bullet's time of flight to the detach point. In the plane of the trajectory and the array, let $r$ be the along-track coordinate of the array and $b$ the miss distance (the distance of closest approach).

![Fig. 1: shot geometry](gsl_geometry.svg)

**Fig. 1.** Geometry in the plane of the trajectory and the array (drawn for $M = 2$). The shock reaching the array leaves the detach point at the Mach angle; the blast path is $d\,\hat{\mathbf{m}}$.

### 2.2 Vector Form

For a constant speed, $t_b(x) = x/v$. Taking the dot product of the geometric relation with $\hat{\mathbf{s}}$ and using $\hat{\mathbf{t}}\cdot\hat{\mathbf{s}} = 1/M$ gives $d\,\hat{\mathbf{m}}\cdot\hat{\mathbf{s}} = x/M + y = c\,(x/v + y/c)$. Substituting into the timing relation [3], [8], [24],

$$
d = \frac{c\,\Delta t}{1 - \hat{\mathbf{m}}\cdot\hat{\mathbf{s}}} = \frac{c\,\Delta t}{1 - \cos\alpha},
\tag{1}
$$

with $\alpha$ the angle between the two directions. The equation needs only the two measured directions and the delay; neither the bullet speed nor the miss distance appears.

### 2.3 Scalar Form and Equivalence

An alternative, used for instance in the constant-speed option of our reference detector, solves for $r$ given $M$ and $b$:

$$
\Delta t = \frac{\sqrt{r^2 + b^2}}{c} - \frac{r + b\beta}{M c}, \qquad \beta = \sqrt{M^2 - 1},
\tag{2}
$$

and reports $d = \sqrt{r^2 + b^2}$. Equation (2) is the difference of the blast and shock arrival times of a constant-speed bullet [17]. In the plane of Fig. 1, $\hat{\mathbf{m}} = (r, b)/d$ and $\hat{\mathbf{s}} = (1/M,\ \beta/M)$, so $\hat{\mathbf{m}}\cdot\hat{\mathbf{s}} = (r + b\beta)/(Md)$ and (2) becomes $c\,\Delta t = d\,(1 - \hat{\mathbf{m}}\cdot\hat{\mathbf{s}})$, which is (1). The two forms are **identical**. Over 5000 random geometries ($1.2 \le M \le 3$, $1 \le b \le 50$ m, ranges up to 1500 m) the largest relative difference was $6\times10^{-13}$.

They differ in their inputs. The scalar form needs $M$ and $b$, which a single array does not measure directly: $M$ from the angle between $\hat{\mathbf{s}}$ and $\hat{\mathbf{m}}$ is biased because $\hat{\mathbf{t}} \ne \hat{\mathbf{m}}$, and $b$ from the shockwave peak needs an absolute calibration of the microphone chain. The vector form avoids both.

**Validity bracket.** As a function of $r$, the right-hand side of (2) has its minimum at $r = b/\beta$, the edge of the Mach cone. The physical root lies at $r \ge b/\beta$. A root search that starts near $r = 0$ brackets a second, non-physical root whenever $c\,\Delta t < b\,(1 - \beta/M)$, that is, at short range relative to the miss distance. In the random test above this happened in 87 of 5000 geometries.

### 2.4 Conditioning

From (1),

$$
\frac{\delta d}{d} \approx \frac{\delta c}{c} \oplus \frac{\delta\Delta t}{\Delta t} \oplus \cot\!\left(\frac{\alpha}{2}\right)\delta\alpha ,
\tag{3}
$$

where $\oplus$ denotes root-sum-square combination. Table 1 evaluates the angle term for $\delta\alpha = 1.3°$, the combined direction error when both directions have 10 µs of TDOA error per microphone pair on a 0.3 m tetrahedron [18], a geometry that is optimum for TDOA localization in the Cramér–Rao sense [20].

**Table 1.** Range sensitivity to direction error ($\delta\alpha = 1.3°$) and the corresponding delay.

| $\alpha$ | Angle term | $\Delta t$ at 50 m | $\Delta t$ at 200 m |
| -------- | ---------- | ------------------ | ------------------- |
| 90°      | 2.3 %      | 146 ms             | 583 ms              |
| 60°      | 3.9 %      | 73 ms              | 292 ms              |
| 45°      | 5.5 %      | 43 ms              | 171 ms              |
| 30°      | 8.5 %      | 20 ms              | 78 ms               |
| 25°      | 10.2 %     | 14 ms              | 55 ms               |

Below $\alpha \approx 25°$ the angle term alone exceeds 10 %: the shooter fires almost along the line to the array. For the bullets of Table 2, $\alpha = \arccos(1/M_e)$ is 25–70° and was measured at 28–64° on the recordings of Section 5. The delay term is small at all ranges of interest (0.5 ms against $\Delta t \ge 14$ ms), and a ±2 °C error in air temperature contributes about 0.35 % through $c$.

---

## 3. Range with a Decelerating Bullet

### 3.1 Drag Model and Ballistic Library

We model the bullet with a constant drag coefficient,

$$
v(s) = v_0\, e^{-s/\lambda}, \qquad t_b(s) = \frac{\lambda}{v_0}\left(e^{s/\lambda} - 1\right),
\tag{4}
$$

with muzzle velocity $v_0$ and decay length $\lambda$. Both come from published ammunition data (muzzle velocity, G1 or G7 ballistic coefficient, mass, diameter and length): a flat-fire point-mass solution with the standard drag tables in the ICAO atmosphere (15 °C, 101.325 kPa) gives the time of flight, and $\lambda$ is fitted to it while the bullet stays above Mach 1.1 [16], [27]. The exponential law then matches the G1/G7 time of flight within 1.2 %. $\lambda$ is scaled with air density, $\lambda(T) = \lambda_{15}\,(T + 273.15)/288.15$.

**Table 2.** Ballistic library.

| Calibre (load) | Bullet $d_b$ × $L_b$ (mm) | $v_0$ (m/s) | Drag coefficient | $\lambda$ at 15 °C (m) | Mach 1.1 reached at (m) |
|---|---|---:|---|---:|---:|
| 5.56×45 (M855/SS109) | 5.70 × 23.0 | 948 | G7 0.151 | 765 | 711 |
| 7.62×51 (M80) | 7.82 × 28.5 | 838 | G7 0.200 | 971 | 783 |
| 7.62×39 (57-N-231) | 7.92 × 26.8 | 718 | G7 0.152 | 701 | 457 |
| 7.62×54R (7N1) | 7.92 × 32.0 | 823 | G7 0.206 | 994 | 783 |
| 8.6×70 (.338 Lapua, 250 gr) | 8.58 × 39.4 | 905 | G7 0.322 | 1605 | 1417 |
| 12.7×99 (M33) | 12.95 × 58.0 | 887 | G1 0.70 | 1745 | 1506 |

> **TODO:** replace the published loads with manufacturer data for the ammunition actually fired, where available.

With drag the shock reaching the array is emitted at the point $x$ where the arrival time $t_b(x) + \lVert\mathbf{p}_{\mathrm{array}} - \mathbf{p}(x)\rVert/c$ is stationary. Its derivative increases monotonically with $x$, so the root is unique and is found by bisection. The stationarity condition is the local Mach-angle condition $\hat{\mathbf{t}}\cdot\hat{\mathbf{s}} = 1/M_e$, with $M_e = v(x)/c$ the local Mach number at the emission point.

### 3.2 An Exact Range Equation with Drag

Define the mean Mach number over the path to the emission point,

$$
\bar{M} = \frac{x}{c\,t_b(x)}.
$$

With drag, $c\,t_b(x) = x/\bar{M}$ and the dot product of the geometric relation with $\hat{\mathbf{s}}$ is $d\,\hat{\mathbf{m}}\cdot\hat{\mathbf{s}} = x/M_e + y$. The timing relation gives $c\,\Delta t = d - x/\bar{M} - y$. Subtracting,

$$
\boxed{\ d = \frac{c\,\Delta t - x\left(\dfrac{1}{M_e} - \dfrac{1}{\bar{M}}\right)}{1 - \hat{\mathbf{m}}\cdot\hat{\mathbf{s}}}\ }
\tag{5}
$$

This holds for any monotonic speed law, not only (4), and is an algebraic rearrangement of the exact geometry; Lo and Ferguson's equations (20)–(22) [8] describe the same geometry in terms of the detach-point distance and solve it numerically. For a constant speed $M_e = \bar{M}$ and (5) reduces to (1). We verified (5) against the numerical shock geometry on 3847 random supersonic geometries (four calibres of Table 2, 50–1000 m, miss distance 1–50 m); the largest relative difference was $1\times10^{-13}$.

**Why the constant-speed equation overestimates.** A decelerating bullet is slower at the emission point than on average, $M_e < \bar{M}$, so the correction term in (5) is positive and (1) always overestimates range. The relative error of (1) is

$$
\varepsilon = \frac{x}{d}\cdot\frac{1/M_e - 1/\bar{M}}{1 - \cos\alpha}.
\tag{6}
$$

Two effects combine. The timing reflects the mean speed, while the measured shockwave direction reflects the local speed: the slower the bullet at emission, the closer $\hat{\mathbf{s}}$ lies to $\hat{\mathbf{t}}$ and so to $\hat{\mathbf{m}}$, and the smaller $1 - \cos\alpha$. Near the distance where the bullet falls to Mach 1.1, $1/M_e$ approaches $1/1.1$ while $\bar{M}$ stays well above it, and $\hat{\mathbf{s}}$ swings towards $\hat{\mathbf{t}}$, so the numerator of (6) grows while its denominator shrinks, and $\varepsilon$ grows rapidly. Since $x \approx d$ for small miss distances, the error depends mainly on how much the bullet has slowed, not on the measurement.

### 3.3 Size of the Error with Perfect Inputs

Table 3 evaluates (1) with the exact $\hat{\mathbf{s}}$, $\hat{\mathbf{m}}$ and $\Delta t$ of the drag model, for a 10 m miss distance at 15 °C.

**Table 3.** Error of the constant-speed equation (1) with perfect inputs under drag (miss distance 10 m, 15 °C, library of Table 2). $M_e$ / $\bar{M}$ in brackets.

| Calibre | 200 m | 400 m | 600 m | 800 m | 1000 m |
|---|---|---|---|---|---|
| 5.56×45 | +10.7 % (2.16 / 2.45) | +33.6 % (1.67 / 2.13) | +106 % (1.29 / 1.85) | no shockwave | no shockwave |
| 7.62×51 | +9.8 % (2.02 / 2.22) | +28.4 % (1.64 / 2.00) | +74.8 % (1.34 / 1.79) | +308 % (1.10 / 1.61) | no shockwave |
| 7.62×39 | +22.1 % (1.60 / 1.83) | +111 % (1.22 / 1.58) | no shockwave | no shockwave | no shockwave |
| 12.7×99 | +4.3 % (2.33 / 2.46) | +10.0 % (2.08 / 2.32) | +18.2 % (1.86 / 2.19) | +30.4 % (1.66 / 2.06) | +50.3 % (1.48 / 1.94) |

Against a 10 % range target, the constant-speed equation fails for 5.56 and 7.62 mm at about 200 m and for 12.7 mm near 400 m, whatever the measurement accuracy. Range by acoustic measurement alone therefore needs a ballistic model.

> **TODO:** add a figure of (6) against range for the four calibres and miss distances 5, 10, 30 m.

### 3.4 What a Single Array Can Observe

With a constant speed, $\hat{\mathbf{m}}$, $\hat{\mathbf{s}}$ and $\Delta t$ fix $d$, and $d\,\hat{\mathbf{m}} = x\hat{\mathbf{t}} + y\hat{\mathbf{s}}$ confines $\hat{\mathbf{t}}$ to the plane of $\hat{\mathbf{m}}$ and $\hat{\mathbf{s}}$. That leaves four unknowns (the in-plane angle of $\hat{\mathbf{t}}$, $x$, $y$ and $M$) for three equations, so a one-parameter family of trajectories fits the measurements exactly [3]. A drag law changes this. For a known calibre, $v_0$ and $\lambda$ are known, so $M_e$ and $\bar{M}$ are functions of $x$ alone, and $\hat{\mathbf{t}}\cdot\hat{\mathbf{s}} = 1/M_e(x)$ ties the trajectory angle to $x$. The three equations then determine $x$, $y$ and $d$, up to the side of the trajectory. The remaining unknown is the calibre, which the N-wave selects (Section 4).

### 3.5 Detection Range and Reporting Time

Under a supersonic-only rule (Mach ≥ 1.1 at emission), a shot is detectable only within the distance where its bullet falls to Mach 1.1 (Table 2). Within a 1000 m design range, 8.6×70 and 12.7×99 are always detectable, 5.56 and 7.62×51 up to 710–780 m, and 7.62×39 up to about 460 m. Farther shots give a blast only: a bearing, but no range from the delay.

The same model bounds the reporting time. A shock heard at the array was emitted at a point $s_e$ with the bullet at Mach ≥ 1.1. The shooter is at most $s_e + R$ away, with $R$ the emission-to-array distance, so for any miss distance

$$
\Delta t \le \frac{s_e}{c} - t_b(s_e),
$$

which is largest where the bullet slows to Mach 1.1. With the library at 5 °C and $s_e \le 1000$ m, the bound is 1.45 s (12.7 mm), 1.44 s (8.6×70), about 0.87 s (5.56, 7.62×51) and 0.46 s (7.62×39). A detector can therefore wait at most 1.52 s (with a 5 % margin) for the blast after a shockwave, and issue a shockwave-only report if none arrives.

---

## 4. Drag-Aware Range and Calibre Fit

### 4.1 Measurements

The fit uses the outputs of the reference detector [18]: the shockwave direction $\hat{\mathbf{s}}$ and the blast direction $\hat{\mathbf{m}}$ from band-limited cross-correlation TDOAs, the delay $\Delta t$ between the event onsets, and, per channel, the N-wave duration $T_N$ (between the two steepest rises, after a 100 Hz high-pass and ×8 upsampling, minus the sensor's response offset) and the shockwave peak $\Delta P$. The detector reads only the recording and its own configuration, including its own copy of the ballistic library; it never sees the generator's parameters or the ground truth.

### 4.2 Model and Cost

For each calibre of the library the fit searches the shooter distance $D$ and the trajectory angle, with the speed law (4) and the local Mach-angle emission of Section 3.1. It minimizes the sum of squared normalized residuals of four quantities:

- the angle between $\hat{\mathbf{s}}$ and $\hat{\mathbf{m}}$, with an uncertainty $\sigma_\alpha$ computed per shot (below);
- the delay $\Delta t$ ($\sigma$ = 0.2 ms);
- $\ln T_N$, from Whitham's law ($\sigma$ = 0.3),
  $$T_N = K_T\,\frac{M_e\, d_b\,(b/L_b)^{1/4}}{c\,(M_e^2-1)^{3/8}}, \quad K_T = 1.82;$$
- $\ln \Delta P$, from Whitham's law with the detector's assumed full-scale calibration ($\sigma$ = 0.35),
  $$\Delta P = K_P\,p_0\,\frac{(M_e^2-1)^{1/8}\,d_b}{L_b^{1/4}\,b^{3/4}}, \quad K_P = 0.53.$$

The angle and the delay alone fix $D$ and the trajectory angle for any calibre fast enough to reach the array supersonically (Section 3.4). $T_N$ and $\Delta P$ mainly fix the miss distance, and they are what separates calibres: eliminating $b$ leaves $T_N \propto M_e(M_e^2-1)^{-1/3} d_b^{4/3} L_b^{-1/3} \Delta P^{-1/3}/c$, whose Mach factor varies by only about ±5 % for $M_e$ = 1.4–2.6. $T_N$ is a time, so it needs no absolute calibration; the peak term does, which is why it is weighted loosely. A coarse grid over $D$ (5–1200 m) and the trajectory angle finds the basins, and Nelder–Mead refines the best few. The speed of sound comes from the air temperature, which also scales $\lambda$.

**Direction uncertainty.** $\sigma_\alpha$ is computed per shot from the array geometry by propagating per-microphone timing errors through the plane-wave least-squares solution (3 µs for the shockwave and 5 µs for the blast, raised to what the shot's TDOA closure residuals show [21]), with a 1.0° floor. For a 0.36 m PILAR-V sensor it is about 1.1°. For a small array at long range it is larger, and the fit then leans on $\Delta t$ and $T_N$: at 900–1000 m the range hardly needs the angle ($\partial\ln D/\partial\ln b \approx 0.1$ at fixed $\Delta t$).

**Fused bearing.** The best fit allows a cone of shooter directions around $\hat{\mathbf{s}}$. The reported bearing is the measured blast direction rotated onto that cone (fit cost ≤ 4); the raw blast bearing is kept.

### 4.3 Calibre Output

Calibres are reported at three levels: the **category** (small < 7.62 mm, medium 7.62 to < 12.7 mm, big 12.7–40 mm), always reported; the **class** (the nominal bore, such as 5.56, 7.62, 8.6, 12.7), optional; and the **variant** (one library entry), which is used for the range but not reported, because bullets of similar $d_b^{4/3}/L_b^{1/3}$ (7.62×39, 7.62×51, 7.62×54R and 8.6×70) cannot be separated by the N-wave alone [12], [22].

---

## 5. Experimental Setup

### 5.1 Test-Range Recordings

The Cipatat recordings were made on a military test range with a PILAR-V acoustic sensor: a ring of three microphones of radius 0.2055 m and a fourth 0.2412 m above the ring centre, 1.2–1.3 m above the ground [3]. They have four channels at 51.2 kHz with 24-bit samples, were compiled from several sensor units between 2014 and 2025, and each stores its air temperature. The reference shooter azimuth, elevation, distance and miss distance come from the range's own survey.

**Table 4.** Development set.

| Shot | Weapon, calibre | Distance (m) | Miss distance (m) | Air temperature (°C) | Notes |
|---|---|---:|---:|---:|---|
| 01 | M16, 5.56×45 | 306 | 20 | 26 | |
| 02 | AK-47, 7.62×39 | 306 | 20 | 9 | |
| 03 | Dragunov, 7.62×54R | 500 | 10 | 20 | acceptance window 388–474 m points to 431 m |
| 04 | MINIMI, 7.62×51 | 304 | 30 | 14 | 5-round burst, about 800 rpm |
| 05 | AX338, 8.6×70 | 517 | 35 | 27 | |
| 06 | Steyr, 12.7×99 | 764 | 30 | 35 | |
| 15 | AK-47, 7.62×39 | 300 | 20 | 33 | |
| 16 | M16, 5.56×45 | 304 | 24 | 24 | |
| 17 | AK-47, 7.62×39 | 88 | 4 | — | 5 single shots |

The detector's event thresholds were tuned on this set, so it is a development set, not an independent test. The range model and the ballistic library were not tuned on it: $v_0$ and $\lambda$ come from published data.

### 5.2 Synthetic Distances

Three development shots (01, 02, 06) were moved to new shooter distances $D$ and miss distances $b$ (60–1000 m, 5–40 m) [17]. In the `real` method, the recording's own shockwave and blast are rescaled, stretched and re-timed with the generator's ratios; in the `model` method they are regenerated with levels fitted to the recording. Both are placed on a four-channel noise bed cut from the same recording, and each of the 38 files has its own ground truth.

### 5.3 Generator Scenarios

Generator shots [17] with exponential drag were used for the perfect-input analysis of Section 3.3 and for sweeps over calibre, range and array: 5.56, 7.62×51, 7.62×39, 8.6×70 and 12.7 mm at 150–950 m, with a 0.3 m tetrahedron, the PILAR-V geometry, a 0.2 m tetrahedron of MEMS microphones (48 kHz) and a UMA-8 array with clipped shockwaves.

### 5.4 Metrics

Range error is the reported range against the surveyed (or generated) distance, in percent. The calibre is scored by category and class against the weapon fired. Bearing is scored against the survey, with one heading offset (1.1°) fitted for the PILAR-V sensor and used for all shots.

---

## 6. Results

### 6.1 The Library Against Measured Delays

Before running the full fit, we checked the ballistic library alone: range was solved from the measured $\Delta t$ with the drag model and the **surveyed** miss distance, with each recording's own temperature (Table 5).

**Table 5.** Range from the measured delay with the surveyed miss distance (drag model).

| Shot | Calibre | Range error | $v_0$ that would match the survey (library $v_0$) |
|---|---|---:|---:|
| 01 | 5.56×45 | −0.9 % | 930 (940) |
| 02 | 7.62×39 | −2.7 % | 743 (718) |
| 03 | 7.62×54R | −12.6 % (+1.4 % against 431 m) | 772 (830) |
| 04 | 7.62×51 | +7.6 % | — |
| 05 | 8.6×70 | −5.4 % | 841 (900) |
| 06 | 12.7×99 | +0.5 % | 865 (890) |
| 15 | 7.62×39 | +2.4 % | 713 (718) |
| 16 | 5.56×45 | −2.5 % | 919 (940) |
| **RMS** | | **5.8 %**, or **3.7 %** with shot 03 against 431 m | |

The *v₀ to match* column was computed at a single sound speed (347 m/s) in an earlier run, with the earlier library values in brackets. Across the shots a 1 % error in $v_0$ moved range by 0.85–1.7 %, so the library's accuracy translates almost directly into range accuracy. Shot 03's survey is doubtful: its stored acceptance window (±10 % in range) is centred on 431 m, not 500 m.

### 6.2 Constant-Speed Against Drag-Aware Range on Real Recordings

With the measured directions and delay, the constant-speed equation (1) overestimated range on all eight single-shot recordings at 300–764 m: by 30 % on average, 34 % RMS, worst 50 % (12.7 mm at 764 m). This is the sign and size that (6) and Table 3 predict. Under the same conditions the drag-aware model gave 6.4 % RMS with one sound speed for all shots, 5.8 % with each recording's temperature, and 3.7 % with shot 03 against 431 m (Table 5).

**Table 6.** Range method on the real recordings (8 shots, 300–764 m).

| Method | Inputs | RMS | Mean | Worst |
|---|---|---:|---:|---:|
| Constant speed, eq. (1) | measured $\hat{\mathbf{s}}$, $\hat{\mathbf{m}}$, $\Delta t$ | 34 % | +30 % | 50 % |
| Drag, surveyed miss distance | measured $\Delta t$, survey $b$, library | 5.8 % | `[ ]` | 12.6 % |
| Drag-aware fit (blind, Section 4) | measured $\hat{\mathbf{s}}$, $\hat{\mathbf{m}}$, $\Delta t$, $T_N$, $\Delta P$ | 3.6 % | `[ ]` | `[ ]` |

> **TODO:** rerun the three methods in one pass from the tagged commit and fill the mean and worst columns; add a per-shot table.

### 6.3 Blind Fit on Real Recordings

**Table 7.** Drag-aware fit on the development set (reference detector, PILAR-V geometry, per-recording temperature).

| Quantity | Result |
|---|---|
| Range, 8 recordings at 300–764 m | 3.6 % RMS |
| Range, 88 m sequence (5 shots) | +11 to +17 % |
| Calibre category | 9 of 9 |
| Calibre class | 9 of 9 |
| Calibre variant | 7.62×51 and 7.62×54R swap on shots 03 and 04 |
| Azimuth (fused bearing) | 2.28° RMS |
| MINIMI burst | all 5 rounds located, azimuth −0.5 to −2.3° |

The 88 m sequence is the hardest case. Its shockwave direction is biased: the top microphone leads by 70–160 µs, giving an elevation of 2–4° instead of 0°. At 88 m with a 4 m miss distance, each degree of shockwave angle moves the fitted range by about 3 m, and the fitted miss distance came out at 15–35 m. The measured delay is also 7 ms longer than the surveyed geometry gives, so the survey may itself be off. A trajectory passing slightly above the array, which the survey does not record, would explain both.

With the shockwave alone (before the blast arrives), the category was right on only 7 of 10 recordings: without the delay, the Mach number at emission is unknown between 1.1 and the muzzle value, and small and medium calibres overlap. The early category is therefore only a hint.

### 6.4 Synthetic Distances

**Table 8.** Drag-aware fit on the 38 synthetic-distance recordings (all located).

|  | Shot 01 `real` | Shot 02 `real` | Shot 06 `real` | `model`, all three shots |
| --- | --- | --- | --- | --- |
| Located | 6 / 6 | 6 / 6 | 7 / 7 | 19 / 19 |
| Range error | −0.7 to −3.8 % | −1.6 to +1.9 % | −1.9 to −4.5 %; −7.6 % at 300 m / 40 m | within ±1.2 % |
| Azimuth error | +0.4 to +1.6° | −0.5 to −3.2° | −1.1 to +0.8°; −8.9° at 1000 m | within ±0.5° |
| Calibre category | small 6/6 | medium 6/6 | big 5/7 | 19/19 |

The weak cases are in the 12.7 mm `real` files, whose recording has a very long terrain echo (still 20 dB above the noise 1.3 s after the shockwave). At 1000 m the 0.5 Pa blast sits in that echo and its direction is bent by 8.9°; the range stays within 5 %.

### 6.5 Generator Sweeps

- **Near the Mach 1.1 limit.** 7.62×39 at 350 m, 5.56 at 600 m and 12.7 mm at 800 m were located within 1 % in range and 0.3° in bearing. 7.62×39 at 400 m has no shockwave left and is correctly not reported. 7.62×51 at 600–700 m was located but called class 5.56, and at 700 m was 7 % short: the bullet is close to Mach 1.1–1.3, where the N-wave duration separates calibres poorly.
- **Small arrays.** With a 0.2 m MEMS tetrahedron at 48 kHz (18 cases, 5.56–12.7 mm at 200–950 m), 16 cases were located with 1.9 % range RMS, 0.44° azimuth RMS and the category right in 15 of 16. The PILAR-V geometry gave 1.7 % on the same cases.
- **Clipped shockwaves.** With a UMA-8 array whose capsules clip at 36 Pa (30 cases), estimating the true peak from the flat-top length kept the category right in 24 of 25 located cases and the range at 4.3 % RMS; taking the clipped peak at face value gave 10 of 25 and 5.7 %.
- **Sound speed.** Directions do not depend on the assumed $c$; range does, through (3). A generator test with air at 40 °C and a detector assuming 343 m/s moved bearing by less than the timing noise.

> **TODO:** tabulate the generator sweeps (calibre × range × miss distance) with the constant-speed and drag-aware results side by side.

---

## 7. Discussion

### 7.1 Ballistics, Not Timing, Limits Range

Equation (5) separates the two sources of range error cleanly. The measurement terms ($\Delta t$, $\hat{\mathbf{m}}$, $\hat{\mathbf{s}}$) enter through (3) and amount to a few percent for a 0.3 m array with 10 µs TDOA errors. The ballistic term $x(1/M_e - 1/\bar{M})$ is not measured at all; it comes from the bullet's speed history, and ignoring it costs 10–100 % at 200–600 m (Table 3, Table 6). Better timing therefore cannot improve range. A better ballistic table can: the residual error of the drag-aware fit follows the library (Table 5), within ±1 % for 5.56 mm but 3.5–7 % for 7.62×39, whose published load may differ from the ammunition fired.

### 7.2 Observability

The array never observes the muzzle velocity or the drag; it observes the local Mach angle at emission, the delay and the N-wave. The ballistic table supplies the rest. This makes range observable from one array and one shot (Section 3.4), but only per calibre, and only as well as the table matches the ammunition. The N-wave duration is what selects the calibre, and it is a time measurement that does not need absolute calibration; the shockwave peak helps but needs a calibrated chain, which the PILAR-V recordings do not have (their full scale was estimated at 1520 Pa, ±3 dB).

### 7.3 Relation to Other Work

The vector form (1) is that of [3]; the scalar form (2) is the constant-speed arrival-time difference used in generators and detectors, including ours [17], [18]. Lo and Ferguson [8] solved the same single-node problem with a power-law drag model and measured bullet parameters, for a known calibre, on a 15 m planar array, with radial errors at the 90th percentile of 0.8, 4.1, 9.2, 14.7 and 21.4 m at 75, 175, 275, 375 and 475 m in low wind (about 4.5 % of range at 475 m), and found the constant-speed equation strongly biased beyond about 275 m, more for 5.56 than for 7.62 mm. Our results agree in sign and trend; they differ in that the calibre is unknown and is selected by the N-wave, the ballistic parameters come from published data, the array is a compact three-dimensional sensor, and detection is blind. Ferguson *et al.* [23] showed earlier that imperfect knowledge of the effective sound speed biases bearings by an amount that depends on the orientation of the sensor pair. Mäkinen and Pertilä [12] fit trajectory, calibre and speed to the shockwave with 2–10 % errors at 25–75 m. Abiri and Pourmohammad [13] range from the shockwave alone through deceleration, within 30 m at 400 m. Damarla *et al.* [9] use the delay at unsynchronized single-microphone nodes and note the sensitivity to the assumed bullet speed. Distributed systems avoid ballistics altogether: a city-wide network located 96 % of shots within 15 m with six or more sensors [11], and a wearable network reported range within about 5 % per node [10]. Our contribution is the exact form (5) and its error (6), which show when and by how much the constant-speed equation fails, and a test of the drag-aware alternative on a fielded sensor at 300–764 m.

> **TODO:** if possible, run Lo and Ferguson's power-law model with our library on the same shots as a direct baseline.

### 7.4 What the Tests Establish

The perfect-input analysis (Table 3) and the identity (5) do not depend on any recording. The real recordings establish that the drag-aware fit works on a fielded sensor with bursts and strong terrain echoes, and that the constant-speed equation fails as predicted. They do not establish field performance in general: the detector's thresholds were tuned on the same recordings, the synthetic distances derive from three of them, and all come from one sensor type on one kind of site.

---

## 8. Limitations and Future Work

**Limitations.**

- Real-recording results come from a development set and from one sensor type; the survey is doubtful for three shots.
- Propagation is not modelled in the fit. Atmospheric turbulence causes shot-to-shot variability of the shockwave and scatter in range estimates, and refraction changes detection range about threefold from day to day [25]; Mach-wave reflections near a forest cause large direction errors [25].
- Whitham's laws, used for $T_N$ and $\Delta P$, hold only over a limited range of miss distances [26]; very close and very distant bullet paths may bias the calibre choice.
- The exponential law is a fit; it matches the G1/G7 time of flight within 1.2 % while the bullet is above Mach 1.1, but drag rises near Mach 1, where the error is largest.
- The library holds one load per calibre. A different load, barrel length or ammunition lot changes $v_0$ directly, and a 1 % error in $v_0$ costs about 1–1.7 % in range.
- Wind is not compensated; a crosswind bends both directions.
- The straight-path model ignores gravity drop, which matters little at these ranges for direct fire.
- Detection range is capped by the Mach 1.1 distance (Table 2).

**Future work.**

1. An independent test set (new shots or a second site) and a field trial with the project's own array.
2. Manufacturer data for the ammunition in use, and a library entry per load.
3. A G1/G7 table in place of the exponential law near Mach 1.1.
4. Wind compensation from an anemometer.
5. The constant-speed and drag-aware results side by side for the generator sweeps, with figures of (6).

---

## 9. Conclusion

The constant-speed range equations of single-array gunshot locators, in scalar and vector form, are the same equation. For a decelerating bullet its exact generalization, $d = [c\,\Delta t - x(1/M_e - 1/\bar{M})]/(1 - \hat{\mathbf{m}}\cdot\hat{\mathbf{s}})$, shows that the constant-speed form always overestimates range, by 4–22 % at 200 m and by tens of percent beyond 400 m for common rifle calibres, even with perfect measurements. On nine test-range recordings from a PILAR-V sensor it overestimated range by 34 % RMS. A drag-aware fit against a ballistic library computed from published ammunition data, using the shockwave direction, the delay and the N-wave, gave 3.6 % RMS at 300–764 m and the right calibre category on all nine recordings. Range from a single array is therefore limited by ballistic knowledge, not by timing, and is available only while the bullet is still supersonic at the array.

**Code availability.** The detector, the generator and the analysis scripts are at https://github.com/rizki-ap/GSL (`python/`; commit `403eeea`, to be tagged). The ballistic library is computed by `python/util_ballistic_library.py` from `python/ammo_data.csv`.

---

## References

[1] R. C. Maher, "Acoustical characterization of gunshots," in *Proc. IEEE Workshop on Signal Processing Applications for Public Security and Forensics (SAFE)*, 2007.

[2] J. R. Aguilar, "Gunshot location systems: The transfer of the sniper detection technology from military to civilian applications," in *Proc. IEEE Int. Carnahan Conf. Security Technology (ICCST)*, 2013. *(verify)*

[3] F. Magand, A. Donzier, and F. Molliex, "PILAR acoustic gunshot detection & localization system: Principles of acoustic localization of small caliber gunshots," in *Proc. CFA/DAGA'04*, Mar. 2004, pp. 563–564.

[4] G. L. Duckworth, D. C. Gilbert, and J. E. Barger, "Acoustic counter-sniper system," in *Proc. SPIE*, vol. 2938, 1997.

[5] J. A. Mazurek, J. E. Barger, M. Brinn, R. J. Mullen, D. Price, S. E. Ritter, and D. Schmitt, "Boomerang mobile counter shooter detection system," in *Proc. SPIE 5778*, 2005, pp. 264–282, doi: 10.1117/12.607616.

[6] G. B. Whitham, "The flow pattern of a supersonic projectile," *Commun. Pure Appl. Math.*, vol. 5, no. 3, pp. 301–348, 1952.

[7] R. Stoughton, "Measurements of small-caliber ballistic shock waves in air," *J. Acoust. Soc. Am.*, vol. 102, no. 2, pp. 781–787, 1997.

[8] K. W. Lo and B. G. Ferguson, "Localization of small arms fire using acoustic measurements of muzzle blast and/or ballistic shock wave arrivals," *J. Acoust. Soc. Am.*, vol. 132, no. 5, pp. 2997–3017, 2012, doi: 10.1121/1.4757737.

[9] T. Damarla, L. M. Kaplan, and G. T. Whipps, "Sniper localization using acoustic asynchronous sensors," *IEEE Sensors J.*, vol. 10, no. 9, pp. 1469–1478, 2010, doi: 10.1109/JSEN.2010.2045496.

[10] J. Sallai, W. Hedgecock, P. Völgyesi, A. Nádas, G. Balogh, and Á. Lédeczi, "Weapon classification and shooter localization using distributed multichannel acoustic sensors," *J. Syst. Archit.*, vol. 57, pp. 869–885, 2011, doi: 10.1016/j.sysarc.2011.04.003.

[11] R. B. Calhoun, C. Dunson, M. L. Johnson, S. R. Lamkin, W. R. Lewis, R. L. Showen, M. A. Sompel, and L. P. Wollman, "Precision and accuracy of acoustic gunshot location in an urban environment," ShotSpotter Tech. Note 098, Jan. 2020.

[12] T. Mäkinen and P. Pertilä, "Shooter localization and bullet trajectory, caliber, and speed estimation based on detected firing sounds," *Appl. Acoust.*, vol. 71, no. 10, pp. 902–913, 2010, doi: 10.1016/j.apacoust.2010.05.021.

[13] A. Abiri and A. Pourmohammad, "The bullet shockwave-based real-time sniper sound source localization," *IEEE Sensors J.*, vol. 20, no. 13, pp. 7253–7264, 2020, doi: 10.1109/JSEN.2020.2978814.

[14] E. Danicki, "The shock wave-based acoustic sniper localization," *Nonlinear Analysis: Theory, Methods & Applications*, vol. 65, no. 5, pp. 956–962, 2006, doi: 10.1016/j.na.2005.07.043.

[15] D. Lindgren, O. Wilsson, F. Gustafsson, and H. Habberstad, "Shooter localization in wireless microphone networks," *EURASIP J. Adv. Signal Process.*, vol. 2010, Art. no. 690732, 2010, doi: 10.1155/2010/690732.

[16] R. L. McCoy, *Modern Exterior Ballistics: The Launch and Flight Dynamics of Symmetric Projectiles*. Atglen, PA, USA: Schiffer Military History, 1999.

[17] R. Ardianto, D. Darlis, and S. Prawirasastra, "Physics-based gunshot acoustic signal generation using analytical shockwave and muzzle-blast models," in preparation.

[18] R. Ardianto, D. Darlis, and S. Prawirasastra, "Two-event acoustic gunshot detection and shooter localization with a single tetrahedral array: Algorithms and real-time FPGA architecture," in preparation.

[19] C. H. Knapp and G. C. Carter, "The generalized correlation method for estimation of time delay," *IEEE Trans. Acoust., Speech, Signal Process.*, vol. 24, no. 4, pp. 320–327, Aug. 1976.

[20] B. Yang and J. Scheuing, "Cramér–Rao bound and optimum sensor array for source localization from time differences of arrival," in *Proc. IEEE ICASSP*, vol. IV, 2005, pp. 961–964.

[21] Â. M. C. R. Borzino, J. A. Apolinário Jr., and M. L. R. de Campos, "Consistent DOA estimation of heavily noisy gunshot signals using a microphone array," *IET Radar, Sonar Navig.*, vol. 10, no. 9, pp. 1519–1527, 2016, doi: 10.1049/iet-rsn.2016.0015.

[24] J. Bédard and S. Paré, "Ferret, a small arms' fire detection system: Localization concepts," in *Proc. SPIE 5071*, 2003, pp. 497–509.

[25] S. Cheinet and T. Broglin, "Sensitivity of shot detection and localization to environmental propagation," *Appl. Acoust.*, vol. 93, pp. 97–105, 2015, doi: 10.1016/j.apacoust.2015.01.021.

[26] B. G. Ferguson, K. W. Lo, and R. J. Wyber, "Acoustic sensing of direct and indirect weapon fire," in *Proc. ISSNIP*, 2007, pp. 167–172.

[27] D. E. Carlucci and S. S. Jacobson, *Ballistics: Theory and Design of Guns and Ammunition*. Boca Raton, FL, USA: CRC Press, 2008.

[23] B. G. Ferguson, L. G. Criswick, and K. W. Lo, "Locating far-field impulsive sound sources in air by triangulation," *J. Acoust. Soc. Am.*, vol. 111, no. 1, 2002. *(verify pages)*

[22] U. Libal and K. Spyra, "Wavelet based shock wave and muzzle blast classification for different supersonic projectiles," *Expert Syst. Appl.*, vol. 41, pp. 5097–5104, 2014, doi: 10.1016/j.eswa.2014.02.037.

---

## Pre-submission checklist (delete this section)

1. **Permission for the Cipatat recordings:** obtain written permission to publish results, sensor details and the site name, or anonymize them.
2. **Independent test set:** the detector's thresholds were tuned on the development set. Add held-out shots and report them separately.
3. **One-pass rerun:** regenerate Tables 5–8 from a tagged commit, with a per-shot table and the missing mean and worst values of Table 6. Table 5's last column was computed at one sound speed in an earlier run.
4. **Figures:** add a figure of the error (6) against range and miss distance, and a per-shot bar chart of Table 6.
5. **Lo and Ferguson [8]:** read 4 Dec 2026; differences stated in §1 and §7.3. A same-data baseline with their power-law model would strengthen the comparison.
6. **Baseline on the same data:** consider adding the scalar form (2) with Method-A Mach and amplitude-based miss distance as a third method in Table 6.
7. **Overlap with [18]:** shorten the detector paper's range sections and cite this paper instead.
8. **References:** verify [2] and [23]; renumber in order of first appearance ([23]–[26] added 4–5 Dec 2026).
9. **Target journal:** check scope and quartile (Applied Acoustics, JASA, IEEE Sensors Journal, Measurement).
