# Physics-Based Gunshot Acoustic Signal Generation Using Analytical Shockwave and Muzzle-Blast Models

> **Draft status (4 Dec 2026).** Updated to the generator in the repository at commit `403eeea` (`python/gs_gen_*.py`, `gen_config.ini`): Whitham N-wave with bullet length, exponential drag from a sourced ballistic library, far-field muzzle-blast shape, ground reflection, outdoor noise layers and a microphone/ADC stage. Validation now uses test-range recordings from a PILAR-V sensor (Cipatat). The earlier plan used the per-channel Kabealo files, which were dropped because their inter-channel timing is not physical.
> **Results** in Section 5 are transcribed from the repository's analysis notes (`python/project.md`, `python/util_signal_similarity.md`, `sound/Cipatat_ori/metadata.md`, `sound/Cipatat_clean/metadata.md`) and from the muzzle-blast source check of 4 Dec 2026. Values still to be computed are written as `[ ]`. Items marked **TODO** need action. See the checklist at the end (delete before submission).

---

Author : Rizki Ardianto (edes) ;   Denny Darlis ;   Saladin Prawirasastra (bibin)

Telkom University, Bandung, Indonesia

---

## Abstract

The development of acoustic gunshot detection systems is constrained by the limited availability of well-characterized multichannel gunshot recordings acquired under controlled conditions. Live-fire data collection is costly, difficult to reproduce, and subject to safety and logistical constraints. This paper presents a physics-based acoustic signal generator that synthesizes multichannel gunshot recordings from a compact set of physical, geometric, environmental, and sensor parameters, together with exact ground-truth arrival times and time differences of arrival (TDOAs).

The generator models the two dominant acoustic components of a supersonic gunshot. The ballistic shockwave is an N-wave whose amplitude and duration follow Whitham's weak-shock theory with the bullet's diameter, length and local Mach number. Its arrival time is the closed-form Mach-cone solution for a constant-speed bullet, or the numerical solution with an exponential drag law whose parameters are computed from published muzzle velocities and G1/G7 ballistic coefficients. The muzzle blast is a Friedlander pulse scaled by Hopkinson–Cranz cube-root scaling, with a far-field shape (a rise time growing with range and a partial N-wave) calibrated on recordings. ISO 9613-1 absorption, first-order wind, an image-source ground reflection, outdoor noise layers and a microphone and ADC model complete a three-stage pipeline.

The generator is evaluated against nine test-range recordings made with a PILAR-V sensor (5.56 to 12.7 mm, 88–764 m). The synthesized shockwave matches the recordings with a correlation of 0.82–0.94 after level fitting, and its unfitted peak is within about ±20 % on six of nine recordings. Whitham's duration law is within about 7 %, and the ballistic library reproduces the measured shockwave-to-blast delays with 5.1 % RMS. The far-field blast shape raised the median blast correlation from 0.72 to 0.86. The blast level is the main open point: the Kinney–Graham fits, extrapolated far beyond their range, are 2–80 times too strong at 88–764 m. A check against published emission data shows that the equivalent charge is right for 7.62 mm at the side of the gun but too large for 5.56 mm, and that a two-parameter directivity reproduces the measured front-to-rear differences within 1.6 dB.

**Keywords:** gunshot acoustics, acoustic signal generation, ballistic shockwave, N-wave, Friedlander waveform, Hopkinson–Cranz scaling, Whitham theory, bullet drag, muzzle-blast directivity, synthetic acoustic data, microphone array

---

## 1. Introduction

Acoustic gunshot sensing has applications in public safety, military sensing, forensic analysis, and distributed acoustic monitoring [1]–[6]. Development and evaluation of these systems require representative recordings with sufficient variation in weapon type, projectile trajectory, source distance, sensor geometry, and environmental conditions.

A major limitation is the availability of controlled multichannel recordings. Live-fire measurements are logistically demanding and difficult to reproduce under identical geometric and environmental conditions. Synthetic signal generation provides a complementary approach in which the physical parameters of an acoustic event are explicitly controlled and the ground truth is known exactly.

A supersonic projectile produces more than a single acoustic pulse. At a remote sensor, two dominant components can occur: a ballistic shockwave generated continuously along the projectile trajectory, and a muzzle blast originating near the muzzle. The shockwave is associated with the Mach cone surrounding the projectile. Away from the trajectory it is approximated by an N-wave, a positive overpressure followed by a negative phase [7]–[9], and its arrival time depends jointly on projectile flight time and acoustic propagation from the relevant Mach-cone emission point. The muzzle blast is produced by the rapid expansion of propellant gases [27]. At sufficiently large standoff distances its waveform is approximated by a Friedlander-type pulse, with amplitude and duration related to scaled distance through Hopkinson–Cranz blast-wave scaling [10]–[12], [25].

**Related work.** Geometric descriptions of gunshot acoustics, including the shock ray launched from a point on the bullet path, were given by Maher [5], who also modelled directional radiation and reflections [22]. Synthetic gunshot generation using a geometric approach has been reported for training and evaluating gunshot classification methods [13], and a MATLAB synthesizer producing microphone-array gunshot signals from a gunshot signal and descriptive parameters was described in [14]. Aguilar and Desai [21] propagate a Friedlander blast with a finite rise time and atmospheric absorption and compare it with sniper-rifle blasts recorded at 100–600 m, which is the closest published model to the blast branch used here. Measured muzzle-blast variability and directivity are reported by Beck *et al.* [23], Routh and Maher [26] and Hirsch and Bertels [24]; shockwave levels and rise times by Stoughton [9] and Sadler *et al.* [28]. The present generator differs in being fully analytic (no recorded template), in providing exact ground-truth arrival times and TDOAs for arbitrary three-dimensional arrays with a decelerating bullet and a ground reflection, and in being validated against multichannel test-range recordings in the time, frequency, and timing domains.

> **TODO:** read [13] and [14] in full and confirm each stated difference before submission.

The contributions of this paper are:

1. a closed-form Mach-cone arrival-time expression for arbitrary three-dimensional geometry, adopted from the geometric treatment in [5], with a validity and ordering analysis and exact ground-truth TDOA labels, and its extension to a decelerating bullet;
2. analytic N-wave and Friedlander synthesis driven by bullet dimensions, a ballistic library computed from published ammunition data, and a far-field blast shape calibrated on recordings;
3. a three-stage pipeline (clean physics; environment; microphone and ADC) with ISO 9613-1 absorption, first-order wind, an image-source ground reflection and outdoor noise layers;
4. validation against multichannel test-range recordings (5.56–12.7 mm, 88–764 m) in the waveform, spectral, and timing domains; and
5. a check of the muzzle-blast source level and directivity against published emission data, with a directivity model expressed in the Hopkinson–Cranz frame.

The work focuses on signal generation and validation. Detection and source localization are covered in the companion paper [32]. Section 2 presents the acoustic model, Section 3 the generation method, Section 4 the validation setup, Section 5 the results, Section 6 the discussion, Section 7 limitations and future work, and Section 8 concludes.

---

## 2. Acoustic Model

### 2.1 Two-Event Gunshot Model

The generator represents a gunshot using two potentially distinct acoustic events: a ballistic shockwave produced by a supersonic projectile, and a muzzle blast produced at the muzzle. For a sufficiently supersonic projectile the shockwave arrives before the muzzle blast at sensors that lie within the region reached by the Mach cone (Section 3.2). For projectiles whose Mach number does not exceed the practical threshold $M_{th}$ (Section 3.7), the shockwave branch is disabled and only the muzzle blast is generated.

The synthesized pressure at sensor $i$ is

$$
x_i(t) = p_{\mathrm{sw},i}(t) + p_{\mathrm{mb},i}(t) + \eta_i(t),
$$

where $p_{\mathrm{sw},i}$ is the shockwave contribution, $p_{\mathrm{mb},i}$ the muzzle-blast contribution, and $\eta_i$ additive noise.

### 2.2 Ballistic Shockwave

A projectile with velocity $v_b$ in air with sound speed $c$ has Mach number $M = v_b/c$. For $M > 1$ it generates a Mach cone with half-angle $\mu$,

$$
\sin\mu = \frac{1}{M}.
$$

A sensor away from the trajectory receives an N-shaped transient. Whitham's weak-shock theory gives its peak overpressure and total duration at perpendicular distance $b_i$ from the trajectory (the miss distance, written $r_{\perp,i}$ in Section 3.2) [7], [8]:

$$
\Delta p_i = K_p\, p_0\, \frac{(M^2-1)^{1/8}\, d}{L^{1/4}\, b_i^{3/4}}, \qquad
T_{N,i} = K_T\, \frac{M\, d}{c\,(M^2-1)^{3/8}} \left(\frac{b_i}{L}\right)^{1/4},
$$

where $p_0$ is the ambient pressure, $d$ the bullet diameter and $L$ its length, with $K_p = 0.53$ and $K_T = 1.82$ [8], [9]. The N-wave therefore weakens as $b^{-3/4}$ and lengthens as $b^{1/4}$, and $\Delta p \cdot T_N \propto b^{-1/2}$. It does not depend on the distance to the shooter, only on the closest approach and on the Mach number where the shock is emitted. With drag (Section 2.6) $M$ is the local Mach number at the emission point. Two multipliers (`amp_scale`, `dur_scale`) are available for calibration against recordings; both are 1 by default.

Bullet dimensions come from the ballistic library (Table 1).

### 2.3 Muzzle Blast

The muzzle blast is modeled with the Friedlander waveform. For positive peak overpressure $\Delta p_{0,i}$ and positive-phase duration $T_{\mathrm{mb},i}$,

$$
p_F(t) = \Delta p_{0,i}\left(1 - \frac{t}{T_{\mathrm{mb},i}}\right) e^{-t/T_{\mathrm{mb},i}}, \qquad t \ge 0,
$$

which contains a positive phase ($t < T_{\mathrm{mb},i}$) and a subsequent shallow negative phase (minimum $-0.135\,\Delta p_{0,i}$).

Range dependence uses the Hopkinson–Cranz scaled distance

$$
Z_i = \frac{r_i}{W^{1/3}},
$$

where $r_i = \lVert \mathbf{x}_i - \mathbf{x}_s \rVert$ is the muzzle-to-sensor distance and $W$ (in kg in all formulas) is an empirically determined equivalent-TNT charge. Here $W$ is an empirical scaling surrogate, not a claim that the muzzle blast is physically equivalent to a spherical TNT explosion. Peak pressure and duration are obtained from the free-air fits of Kinney and Graham [11],

$$
\frac{\Delta p_{0,i}}{p_0} = \frac{808\left[1 + (Z/4.5)^2\right]}{\sqrt{\left[1 + (Z/0.048)^2\right]\left[1 + (Z/0.32)^2\right]\left[1 + (Z/1.35)^2\right]}}, \qquad
\frac{T_{\mathrm{mb},i}}{W^{1/3}} = \frac{0.98\left[1 + (Z/0.54)^{10}\right]}{\left[1 + (Z/0.02)^3\right]\left[1 + (Z/0.74)^6\right]\sqrt{1 + (Z/6.9)^2}}\ \mathrm{s},
$$

with $Z$ in $\mathrm{m\,kg^{-1/3}}$. The fits are published for $Z \le 40\ \mathrm{m\,kg^{-1/3}}$. For $W$ of order one gram and $r$ of tens to hundreds of metres, $Z$ is about 80–8000 $\mathrm{m\,kg^{-1/3}}$, far beyond that range. Beyond it the expressions are used as they are: the peak falls as $1/Z$ and the duration levels off at about 0.53 ms for $W = 2$ g. The generator warns once per run when it extrapolates. Section 5.4 shows that the extrapolated level is the main weakness of the model.

**Far-field shape.** Close to the gun a blast has an instant front and a shallow negative phase. Far away it is a weak acoustic pulse with a finite rise time and a deeper negative phase, evolving towards an N-wave. Two terms, calibrated on the test-range blasts of Section 4.1, reproduce this:

$$
p_{\mathrm{mb},i}(t) = \left[(1 - w_i)\, p_F(t) + w_i\, p_N(t)\right] * h_{\mathrm{rise},i}(t), \qquad w_i = \frac{r_i}{r_i + r_h},
$$

where $p_N$ falls linearly from $+\Delta p_{0,i}$ to $-\Delta p_{0,i}$ over $2T_{\mathrm{mb},i}$, so both parts cross zero at $T_{\mathrm{mb},i}$ and have zero net impulse, and $r_h = 400$ m. $h_{\mathrm{rise},i}$ is a causal raised-cosine smoothing of unit area whose 10–90 % rise time is $t_{r,i} = \kappa\, r_i$ with $\kappa = 1.4$ µs/m, applied on top of air absorption. The measured rise times were about 0.13 ms at 88 m and 0.35 ms at 300 m (model 0.125 and 0.37 ms), and the negative-to-positive peak ratios −0.33 and −0.61 (plain Friedlander: −0.135). Without the finite rise, a blast closer than about 160 m rose as fast as a shockwave.

**Weapon constants.** The default is $W = 2$ g for every calibre with no directivity. Section 5.4 compares this with measured source levels and gives per-calibre values and a directivity model.

### 2.4 Atmospheric Propagation

**Speed of sound.** The speed of sound is computed from ambient temperature $T$ (kelvin):

$$
c \approx 331.3\sqrt{\frac{T}{273.15}}\ \ \mathrm{m/s}.
$$

A 10 °C error in $T$ changes $c$ by about 6 m/s (1.7 %). All delays and TDOAs scale by the same fraction, giving up to about 15 µs on a 0.3 m baseline.

**Absorption.** The generator applies frequency-dependent absorption following ISO 9613-1 [15]. For a propagation distance $r$, the amplitude spectrum is multiplied by

$$
A(f,r) = 10^{-\alpha(f)\,r/20},
$$

with $\alpha(f)$ in dB/m,

$$
\alpha(f) = 8.686\, f^2 \left\{ 1.84\times10^{-11}\left(\frac{p_a}{p_r}\right)^{-1}\left(\frac{T}{T_0}\right)^{1/2} + \left(\frac{T}{T_0}\right)^{-5/2}\left[ \frac{0.01275\, e^{-2239.1/T}}{f_{rO} + f^2/f_{rO}} + \frac{0.1068\, e^{-3352/T}}{f_{rN} + f^2/f_{rN}} \right] \right\},
$$

where $T_0 = 293.15$ K, $p_r = 101.325$ kPa, and $p_a$ is the ambient pressure. The oxygen and nitrogen relaxation frequencies are

$$
f_{rO} = \frac{p_a}{p_r}\left[24 + 4.04\times10^{4}\, h\,\frac{0.02 + h}{0.391 + h}\right], \qquad
f_{rN} = \frac{p_a}{p_r}\left(\frac{T}{T_0}\right)^{-1/2}\left[9 + 280\, h\, e^{-4.170\left[(T/T_0)^{-1/3} - 1\right]}\right],
$$

with the water-vapor molar concentration $h = h_r\, 10^{C}\, (p_r/p_a)$ in percent, relative humidity $h_r$ in percent, $C = -6.8346\,(273.16/T)^{1.261} + 4.6151$.

Representative values at 20 °C and 50 % relative humidity (standard pressure) give the following attenuation:

| $f$ | $\alpha$ (dB/km) | 15 m (dB) | 50 m (dB) |
|---|---|---|---|
| 1 kHz | 4.7 | 0.07 | 0.23 |
| 2 kHz | 9.9 | 0.15 | 0.49 |
| 4 kHz | 29.7 | 0.44 | 1.48 |
| 8 kHz | 105.3 | 1.58 | 5.26 |

Absorption therefore matters mainly as a high-frequency roll-off of the N-wave at the upper end of the validation range.

### 2.5 First-Order Wind Correction

For a uniform horizontal wind $\mathbf{v}_w$, the effective propagation speed along the source-to-sensor direction $\hat{\mathbf{r}}_i$ is approximated by

$$
c_{\mathrm{eff},i} = c + \mathbf{v}_w \cdot \hat{\mathbf{r}}_i, \qquad
\hat{\mathbf{r}}_i = \frac{\mathbf{x}_i - \mathbf{x}_s}{\lVert \mathbf{x}_i - \mathbf{x}_s \rVert},
$$

and the propagation delay becomes $\tau_i = \lVert \mathbf{x}_i - \mathbf{x}_s\rVert / c_{\mathrm{eff},i}$.

For two sensors separated by $d$, the wind-induced TDOA error is bounded by

$$
\Delta\tau_{ij}^{\mathrm{wind}} \lesssim \frac{d\,\lvert\mathbf{v}_w\rvert}{c^2},
$$

attained when the source direction and wind are aligned with the baseline. A 1 m/s wind gives at most 2.5 µs for $d = 0.3$ m and 25 µs for $d = 3$ m. A 5 m/s wind with $d = 3$ m gives about 127 µs. Wind therefore must be recorded, or the trials restricted to calm conditions, whenever the array baseline is large compared with the timing accuracy being claimed.

This is a weak-wind, spatially uniform approximation. It does not modify the Mach-cone geometry for a spatially varying flow field. Temperature-gradient refraction and turbulence are not modeled; ray-based treatments are available [16]. Over ranges below about 50 m they are expected to be small compared with the wind term, but no bound is derived here; they are treated as limitations of the present implementation.

### 2.6 Projectile Deceleration

A bullet slows along its path. The generator optionally models this with a constant drag coefficient,

$$
v(s) = v_0\, e^{-s/\lambda}, \qquad t(s) = \frac{\lambda}{v_0}\left(e^{s/\lambda} - 1\right),
$$

where $s$ is the distance flown, $v_0$ the muzzle velocity and $\lambda$ a decay length. Both come from published ammunition data (muzzle velocity, G1 or G7 ballistic coefficient, mass, diameter and length) through a flat-fire point-mass solution with the standard drag tables in the ICAO atmosphere (15 °C, 101.325 kPa); $\lambda$ is fitted to the time of flight while the bullet stays above Mach 1.1 [20]. The exponential law then matches the G1/G7 time of flight within 1.2 %. $\lambda$ is scaled with air density, $\lambda(T) = \lambda_{15}\,(T + 273.15)/288.15$.

**Table 1.** Ballistic library (`python/ammo_data.csv`, computed by `util_ballistic_library.py`).

| Calibre | Bullet $d$ × $L$ (mm) | $v_0$ (m/s) | Drag | $\lambda$ at 15 °C (m) | Mach 1.1 reached at (m) |
|---|---|---:|---|---:|---:|
| 5.56×45 (M855/SS109) | 5.70 × 23.0 | 948 | G7 0.151 | 765 | 711 |
| 7.62×51 (M80) | 7.82 × 28.5 | 838 | G7 0.200 | 971 | 783 |
| 7.62×39 (57-N-231) | 7.92 × 26.8 | 718 | G7 0.152 | 701 | 457 |
| 7.62×54R (7N1) | 7.92 × 32.0 | 823 | G7 0.206 | 994 | 783 |
| 8.6×70 (.338 Lapua, 250 gr) | 8.58 × 39.4 | 905 | G7 0.322 | 1605 | 1417 |
| 12.7×99 (M33) | 12.95 × 58.0 | 887 | G1 0.70 | 1745 | 1506 |

The last column uses the exponential law at 15 °C. The project limits the generator to supersonic bullets, calibres up to 12.7 mm and shooters within 1000 m, so 5.56 and 7.62 mm shots beyond about 700–800 m (7.62×39 beyond about 460 m) produce no shockwave.

With drag, the shock reaching sensor $i$ is emitted at the point $s$ where the local Mach angle meets the sensor, that is, where the total time $t(s) + \sqrt{(a_i - s)^2 + b_i^2}/c$ is stationary. This is solved numerically. The shock is switched off where the bullet is below Mach 1.1 at the emission point or the sensor lies outside the cone. The local Mach number at the emission point sets $\Delta p_i$ and $T_{N,i}$.

### 2.7 Ground Reflection

An optional flat ground below the array adds one reflection per event by the image-source method. The reflected shockwave is the direct-shock solution evaluated at the mirror image of each sensor in the ground plane, so it has its own arrival time, miss distance, amplitude and duration; it reaches the top microphone of a vertical array later than the ring. The reflected blast follows the image path of the muzzle. Each event has one constant reflection coefficient. On the test-range recordings the reflected-to-direct shockwave ratio was 0.26–0.28 at 1.2–1.3 m array height, which gives a coefficient of 0.33 for the shockwave; 0.9 is used for the blast, a typical low-frequency value for grass, since the blast reflection merges with the direct blast at these ranges. The project's default geometry has the array 2.0 m and the gun 1.5 m above the ground. If the shooter stands lower than that relative to the array's ground plane, as on sloping terrain, the blast reflection is taken from the ground local to each end.

---

## 3. Signal Generation Method

### 3.1 System Architecture

The generator has three stages (Fig. 1), so that the environment and the hardware can be varied independently of the physics.

```mermaid
flowchart TD
  A["Scene: calibre, shooter position, bullet direction or range and miss distance, array preset, heights, T, humidity, wind"] --> B["Stage 1 (clean): geometry and arrival times (constant speed or drag), N-wave, far-field blast, ground reflection, absorption"]
  B --> C["*_clean.wav (float32, Pa) + *_clean.json (ground truth per sensor)"]
  C --> D["Stage 2 (environment): noise layers (coloured, wind, tones, chirps, diffuse, real, impulses, echoes), absolute level or target SNR"]
  D --> E["Stage 3 (hardware): microphone band-pass, sensitivity and gain chain, per-channel mismatch, ADC quantization and clipping, multiplexed-ADC skew"]
  E --> F["4-channel PCM .wav + .json"]
```

**Fig. 1.** Signal generation pipeline. In Stage 1 the shockwave branch is bypassed when $M \le M_{th}$ at the emission point or when a sensor lies outside the region reached by the Mach cone.

The generator accepts the following inputs (`gen_config.ini`):

| Parameter | Symbol | Description |
|---|---|---|
| Calibre | — | library entry: $d$, $L$, $v_0$, $\lambda$ (Table 1), or explicit values |
| Speed | $v_b$ or $M$ | muzzle velocity or Mach number; library value by default |
| Drag model | — | none (constant speed) or exponential |
| Shooter (muzzle) position | $\mathbf{x}_s$ | 3-D Cartesian, m; or range and miss distance |
| Bullet direction | $\hat{\mathbf{u}}$ | unit vector |
| Array geometry | $\{\mathbf{x}_i\}_{i=1}^{N}$ | preset by name (PILAR-V, regular tetrahedra, UMA-8) or explicit |
| Array and gun height | $h_a$, $h_g$ | m above ground; 2.0 and 1.5 by default |
| Ambient temperature, humidity, pressure | $T$, $h_r$, $p_a$ | for $c$ and absorption |
| Wind vector | $\mathbf{v}_w$ | m/s, optional |
| Ground reflection | — | on/off, coefficients for shockwave and blast |
| Muzzle blast | $W$, $\kappa$, $r_h$ | equivalent charge, rise per metre, N-wave half range |
| Sample rate | $f_s$ | Hz |
| Noise layers and level | — | Stage 2 |
| Microphone and ADC chain | — | Stage 3 |

### 3.2 Shockwave Arrival-Time Geometry

Fig. 2 shows the geometry. Define the relative sensor position

$$
\mathbf{q}_i = \mathbf{x}_i - \mathbf{x}_s,
$$

the along-track coordinate $a_i = \mathbf{q}_i \cdot \hat{\mathbf{u}}$, and the perpendicular distance to the infinite trajectory

$$
r_{\perp,i} = \lVert \mathbf{q}_i - a_i \hat{\mathbf{u}} \rVert.
$$

![Fig. 2: shockwave and muzzle-blast geometry](gsl_geometry.svg)

**Fig. 2.** Geometry in the plane of the trajectory and sensor $i$ (drawn for $M = 2$). The shock ray from the emission point $\mathbf{x}_{\mathrm{sw},i}$ is perpendicular to the Mach front; the muzzle-blast path is the vector $\mathbf{q}_i$. The bullet is shown at the instant the shock reaches the sensor.

For a constant projectile velocity, let $\beta = \sqrt{M^2 - 1}$. The shock that reaches sensor $i$ first minimizes the total travel time

$$
t(s) = \frac{s}{v_b} + \frac{\sqrt{(a_i - s)^2 + r_{\perp,i}^2}}{c}
$$

over the emission coordinate $s$ along the trajectory. The stationarity condition gives $(a_i - s)/R = 1/M$ with $R$ the ray length, hence the emission coordinate

$$
s_i = a_i - \frac{r_{\perp,i}}{\beta}, \qquad \mathbf{x}_{\mathrm{sw},i} = \mathbf{x}_s + s_i \hat{\mathbf{u}},
$$

and the acoustic path

$$
R_{\mathrm{sw},i} = \lVert \mathbf{x}_i - \mathbf{x}_{\mathrm{sw},i} \rVert = \frac{M\, r_{\perp,i}}{\sqrt{M^2 - 1}}.
$$

The shock ray makes angle $\theta = 90^\circ - \mu$ with the trajectory, $\cos\theta = 1/M$, and is perpendicular to the Mach front. The shockwave arrival delay, with the instant of discharge as $t_0 = 0$, is

$$
\tau_{\mathrm{sw},i} = \frac{s_i}{v_b} + \frac{R_{\mathrm{sw},i}}{c}
\quad\Longrightarrow\quad
\boxed{\ \tau_{\mathrm{sw},i} = \frac{a_i + r_{\perp,i}\sqrt{M^2 - 1}}{M\,c}\ }
$$

for a straight, constant-velocity trajectory in a stationary, homogeneous medium.

**Validity.** The emission point must lie on the forward trajectory, $s_i \ge 0$ (that is, $a_i \ge r_{\perp,i}/\beta$). When $s_i < 0$ the sensor lies outside the region reached by the Mach cone and receives no shockwave; the generator sets $p_{\mathrm{sw},i} = 0$ for that sensor rather than interpreting the negative coordinate as a physical emission point.

**Comparison with the closest-point-of-approach approximation.** A common simplification assumes the shock is emitted when the bullet passes the foot of the perpendicular, $\tau_{\mathrm{cpa},i} = a_i/v_b + r_{\perp,i}/c$. The difference is

$$
\tau_{\mathrm{cpa},i} - \tau_{\mathrm{sw},i} = \frac{r_{\perp,i}}{c}\left(1 - \sqrt{1 - 1/M^2}\right) \ge 0,
$$

for example about 6.6 % of $r_{\perp,i}/c$ at $M = 2.8$ (about 1.9 ms at $r_{\perp,i} = 10$ m). Section 5.3 tests this against measurements.

**Wind.** The closed form assumes still air. With wind, the muzzle-blast delay uses $c_{\mathrm{eff},i}$ exactly. For the shockwave, wind is applied to the acoustic leg only, $\tau_{\mathrm{sw},i} \approx s_i/v_b + R_{\mathrm{sw},i}/c_{\mathrm{eff},i}$, as a first-order approximation.

**Ordering.** For $s_i \ge 0$ and still air,

$$
c\,(\tau_{\mathrm{mb},i} - \tau_{\mathrm{sw},i}) = \sqrt{a_i^2 + r_{\perp,i}^2} - \frac{a_i + r_{\perp,i}\beta}{M} \ge 0.
$$

By the Cauchy–Schwarz inequality, $a_i + r_{\perp,i}\beta \le M\sqrt{a_i^2 + r_{\perp,i}^2}$ (because $1 + \beta^2 = M^2$), with equality only at $s_i = 0$. The shockwave therefore arrives first, and its acoustic path is shorter, $R_{\mathrm{sw},i} \le \lVert\mathbf{q}_i\rVert$. The shock arrives earlier because the path saving outweighs its later emission time. The two events do not overlap at sensor $i$ when $\tau_{\mathrm{mb},i} - \tau_{\mathrm{sw},i} > T_{N,i}$; the minimum separation in the validation set is about 120 ms (the shots at 88 m).

**Ground-truth labels.** The arrival times above define exact labels for every sensor pair:

$$
\Delta\tau_{ij}^{\mathrm{sw}} = \tau_{\mathrm{sw},i} - \tau_{\mathrm{sw},j}, \qquad
\Delta\tau_{ij}^{\mathrm{mb}} = \tau_{\mathrm{mb},i} - \tau_{\mathrm{mb},j}.
$$

For $N$ sensors each event has $N - 1$ independent TDOAs; the remaining pairs follow by subtraction.

**Decelerating bullet.** With the drag law of Section 2.6 the emission point no longer has a closed form. It is found numerically from the stationarity condition, and the arrival delay is $t(s_i) + \lVert\mathbf{x}_i - \mathbf{x}_{\mathrm{sw},i}\rVert/c$. The Mach angle grows along the path, so the Mach front is a curved cone; the shock emitted later, where the bullet is slower, leaves at a steeper angle. The same model is used by the companion detector's range fit [32], with its own independent copy of the ballistic library.

### 3.3 Muzzle-Blast Arrival Time

The muzzle blast originates at the fixed muzzle position $\mathbf{x}_s$. Without wind,

$$
\tau_{\mathrm{mb},i} = \frac{r_i}{c}, \qquad r_i = \lVert\mathbf{x}_i - \mathbf{x}_s\rVert,
$$

and with the first-order wind model $\tau_{\mathrm{mb},i} = r_i / c_{\mathrm{eff},i}$. Shockwave and muzzle-blast arrival times are computed independently for every sensor.

### 3.4 Shockwave Waveform Synthesis

The N-wave is a linearized positive-to-negative ramp in local time $t' = t - \tau_{\mathrm{sw},i}$:

$$
p_{\mathrm{sw},i}(t') = \Delta p_i\left(1 - \frac{2t'}{T_{N,i}}\right), \qquad 0 \le t' \le T_{N,i}.
$$

It equals $+\Delta p_i$ at the leading shock front ($t' = 0$), crosses zero at $t' = T_{N,i}/2$, and reaches $-\Delta p_i$ at $t' = T_{N,i}$. $T_{N,i}$ is therefore the total N-wave duration, not the positive-phase duration. The leading front is placed at the arrival sample. With the ground reflection on, a second N-wave with its own arrival time, amplitude and duration is added (Section 2.7). The fronts are rounded only by air absorption. The shock's own rise time, set by the balance of nonlinear steepening against absorption and molecular relaxation [34], is not modeled; it is 2–18 µs for 40 Pa–2.8 kPa shocks [34] and grows for weak shocks far from the trajectory [28].

### 3.5 Muzzle-Blast Waveform Synthesis

For each sensor the generator computes the muzzle range $r_i$, the scaled distance $Z_i$, the peak pressure $\Delta p_{0,i}$, the duration $T_{\mathrm{mb},i}$, the rise time $t_{r,i}$ and the N-wave fraction $w_i$ (Section 2.3), and places the pulse at $\tau_{\mathrm{mb},i}$; the arrival time is the start of the rise. The negative phase is retained because an acoustic transient is a pressure fluctuation about ambient pressure. The model does not reproduce late-time structure such as the oscillation that persists after real blasts [21], nor the cylinder-gap or gas-leak precursors seen on some firearms [23].

### 3.6 Per-Sensor Rendering

The clean output of Stage 1 is an $N \times L$ matrix in pascals. For each sensor the generator:

1. allocates a common frame from a pre-roll before the first event to a post-roll after the last (10 ms and 150 ms by default);
2. computes sensor-specific arrival times (Sections 3.2–3.3), for the direct and, if enabled, the reflected paths;
3. places each event at its arrival time, resolving fractional-sample delays by windowed-sinc interpolation, so the sampling frequency defines the discrete grid but does not limit timing accuracy;
4. applies atmospheric absorption to each event as a causal (minimum-phase) frequency-domain filter over its own path length ($R_{\mathrm{sw},i}$ for the shockwave, $r_i$ for the blast):
   $$\lvert X^{\mathrm{abs}}(f)\rvert = \lvert X(f)\rvert\cdot 10^{-\alpha(f)\,d/20};$$
5. superposes the events.

Range-dependent amplitude comes from the Stage-1 expressions; no additional gain is applied at rendering. For a specified scene and parameter set the clean output is deterministic.

**Stage 2 (environment).** Noise is added as independent layers: coloured noise with a piecewise power-law spectrum, part of it common to all microphones; gusty, incoherent wind noise; machinery tones and insect chirps from set directions; diffuse noise with the correct inter-microphone coherence; noise cut from real recordings; interfering impulses (clicks, blasts, N-waves) at times written to the JSON; and discrete outdoor echoes, each with its own direction. Levels are absolute or set by a target SNR. The project is outdoor-only, so room reverberation is refused.

**Stage 3 (hardware).** The microphone band-pass, the sensitivity and gain chain from pascals to ADC counts (or a peak match to a measured recording), per-channel gain and sensitivity mismatch, ADC quantization with clipping, and shared-ADC effects including the inter-channel skew of a multiplexed converter, applied as a fractional-sample delay. Real recorders add further effects, such as clipping and automatic gain changes on consumer voice recorders [36]; only clipping is modeled.

### 3.7 Shockwave Activation Threshold

The generator uses a threshold $M_{th} = 1.1$ and enables the shockwave branch only where the bullet is above it at the emission point. This follows the project rule that only supersonic bullets are detected; near Mach 1 weak shocks are difficult to distinguish from other components using the simplified model, and it is not a universal physical boundary. A 9 mm pistol bullet ($v_0 \approx 360$ m/s, $M \approx 1.06$) therefore produces a muzzle blast only, which serves as a negative case for the detector.

### 3.8 Implementation and Output

The generator is implemented in Python using NumPy and SciPy. Configuration is a single `.ini` file, allowing sweeps over position, trajectory, calibre, drag, SNR, humidity, wind and hardware. Stage 1 writes the clean signals as float32 in pascals together with a JSON file holding the ground truth for every sensor: arrival times of the direct and reflected events, miss distance, local Mach number, $\Delta p_i$, $T_{N,i}$, $\Delta p_{0,i}$, $T_{\mathrm{mb},i}$, TDOAs, shooter position and bullet direction. Stages 2 and 3 add their own JSON entries. A complete scene takes `[ ]` ms on `[hardware]`. Code: https://github.com/rizki-ap/GSL (`python/`).

> **TODO:** measure and report the runtime.

Fig. 3 shows one example of the output at a single sensor.

![Fig. 3: example generator output](fig_example_waveform.png)

**Fig. 3.** Example generator output at sensor 0: 5.56 NATO at Mach 2.5, shooter 100 m from the array with a 10 m miss distance, 20 °C, 50 % relative humidity, $f_s$ = 100 kHz, and white Gaussian noise of standard deviation 0.02 Pa. (a) Full frame, with the shock-to-blast delay $\Delta t$. (b) Shockwave: N-wave of duration $T_N$ = 0.18 ms, individual samples marked. (c) Muzzle blast: Friedlander pulse with positive phase $t_+$ = 0.53 ms. The peaks drawn (126 Pa and 79 Pa) are lower than the Stage II model values (168 Pa and 105 Pa) because the absorption of step 4 rounds the sharp fronts.

> **TODO:** regenerate Fig. 3 with the current generator (far-field blast shape, ground reflection, noise layers); the figure predates them.

---

## 4. Validation Setup

### 4.1 Dataset and Scene Reconstruction

The generator is evaluated on the development set of the Cipatat recordings, made on a military test range with a PILAR-V acoustic sensor [33]. The sensor has a ring of three microphones of radius 0.2055 m and a fourth 0.2412 m above the ring centre, and stood 1.2–1.3 m above the ground. The recordings have four channels at 51.2 kHz with 24-bit samples. They were compiled from several sensor units between 2014 and 2025, and each stores its air temperature. The reference values (shooter azimuth, elevation, distance and the miss distance, DCPA) come from the range's own survey.

**Table 2.** Development set.

| Shot | Weapon, calibre | Distance (m) | Miss distance (m) | Notes |
|---|---|---:|---:|---|
| 01 | M16, 5.56×45 | 306 | 20 | |
| 02 | AK-47, 7.62×39 | 306 | 20 | |
| 03 | Dragunov, 7.62×54R | 500 | 10 | reference geometry doubtful |
| 04 | MINIMI, 7.62×51 | 304 | 30 | 5-round burst, about 800 rpm |
| 05 | AX338, 8.6×70 | 517 | 35 | blast near the noise floor |
| 06 | Steyr, 12.7×99 | 764 | 30 | |
| 15 | AK-47, 7.62×39 | 300 | 20 | |
| 16 | M16, 5.56×45 | 304 | 24 | |
| 17 | AK-47, 7.62×39 | 88 | 4 | 5 single shots |

Recordings of larger calibres (14.5 mm to 120 mm, RPG-7) are outside the project limits and the generator has no model for them.

**Scene reconstruction.** Each shot is rebuilt with Stage 1: the calibre's library entry with exponential drag, the surveyed azimuth, elevation, distance and miss distance, the recording's air temperature (speed of sound and absorption at 50 % humidity) and the PILAR-V geometry. The survey gives the miss distance but not the side on which the bullet passed. Both sides are synthesized and the one whose shockwave TDOAs match the recording is kept: it fits within 26–151 µs RMS, the other side is off by 540–1320 µs.

**Amplitude scale.** The recordings are stored relative to full scale. The sensor header gives the microphone sensitivity (8.8 mV/Pa) but not the recorder's input range, so full scale was estimated by comparing the measured shockwave peaks with the Whitham N-wave of each bullet at its surveyed miss distance: 1 FS ≈ 1520 Pa, uncertain by about ±3 dB. Because this scale was itself derived from the shockwave model, shockwave peak agreement is a consistency check rather than an independent test; blast levels are independent of it within the ±3 dB.

> **TODO:** obtain the recorder's input range to replace the estimated full scale.

### 4.2 Generator Calibration and Hold-Out Protocol

No weapon constant of the shockwave branch is fitted: $K_p$, $K_T$, $d$, $L$, $v_0$ and $\lambda$ are fixed by theory and the published ammunition data, so shockwave level, duration and delay are reported unfitted. The far-field blast shape ($\kappa$, $r_h$) and the ground reflection coefficient were calibrated on the same development set (Sections 2.3, 2.7), so blast-shape correlations are development-set results. The blast level is not calibrated: Section 5.4 reports the model level against the recordings and against published source data.

For the waveform comparison of Section 5.1, each event's level and duration are additionally fitted (`amp_scale`, `dur_scale`) and each event is placed at the recording's per-channel arrival (an array shift plus at most ±0.2 ms per channel, by cross-correlation), so the correlation there measures shape only. These fitted "clean twins" are kept as a dataset (`sound/Cipatat_clean`).

> **TODO:** hold out recordings not used for any calibration (new shots or a second site) and report them separately.

### 4.3 Evaluation Metrics

Each event is isolated with a window of 1.5 ms starting 0.25 ms before the onset (N-wave) and 20 ms starting 2 ms before the onset (muzzle blast). Both signals are high-passed at the lower band edge before windowing, since wind, recoil and drift are not modelled; the bands are 200 Hz to min(20 kHz, 0.45 $f_s$) for the N-wave and 50 Hz–4 kHz for the blast. Waveform and spectral metrics use the best-fit lag between synthesized and measured events; timing is evaluated separately in Section 4.3.3, so lag removal does not hide timing error. The metrics are implemented in `python/util_signal_similarity.py`.

#### 4.3.1 Waveform morphology

With measured $x[n]$ and synthesized $\hat{x}[n]$:

$$
r = \frac{\sum_n (x[n]-\bar{x})(\hat{x}[n]-\bar{\hat{x}})}{\sqrt{\sum_n (x[n]-\bar{x})^2\,\sum_n (\hat{x}[n]-\bar{\hat{x}})^2}}, \qquad
\mathrm{SNR}_{\mathrm{synth}} = 10\log_{10}\frac{\sum_n x[n]^2}{\sum_n (x[n]-\hat{x}[n])^2}\ \mathrm{dB},
$$

$$
\epsilon_{\Delta p} = \frac{\lvert\Delta p_{\mathrm{synth}} - \Delta p_{\mathrm{meas}}\rvert}{\Delta p_{\mathrm{meas}}}\times 100\,\%, \qquad
\epsilon_{T} = \frac{\lvert T_{\mathrm{synth}} - T_{\mathrm{meas}}\rvert}{T_{\mathrm{meas}}}\times 100\,\%,
$$

where $T$ is $T_N$ for the N-wave and $T_{\mathrm{mb}}$ for the blast. Pearson correlation measures scale-invariant shape agreement; $\mathrm{SNR}_{\mathrm{synth}}$ measures amplitude fidelity.

#### 4.3.2 Frequency-domain similarity

*Coherence.* Ensemble magnitude-squared coherence over $K$ segments (windows pooled over sensors and recordings), so the estimate is not trivially 1:

$$
\bar{C}(\omega) = \frac{\left|\sum_{k=1}^{K} S_{xy}^{(k)}(\omega)\right|^2}{\left(\sum_{k=1}^{K} S_{xx}^{(k)}(\omega)\right)\left(\sum_{k=1}^{K} S_{yy}^{(k)}(\omega)\right)}.
$$

*Power spectra.* Per-event power spectral densities are estimated with a Tukey window to limit leakage from the neighboring event, zero-padded to 4096 points for interpolation only (a 0.5 ms window holds about 26 samples at 51.2 kHz, so raw resolution is about 2 kHz), and averaged over sensors and recordings. The comparison band is 50 Hz–8 kHz; below 50 Hz the measurements contain recoil and ground-coupling energy the generator does not model. The log-spectral distance is

$$
\mathrm{LSD} = \sqrt{\frac{1}{f_2 - f_1}\int_{f_1}^{f_2}\left(10\log_{10}\frac{\bar{S}_{\mathrm{synth}}(f)}{\bar{S}_{\mathrm{meas}}(f)}\right)^2 df}\ \ \mathrm{dB}.
$$

*Expected spectral shapes.* The Friedlander pulse has $\lvert P_{\mathrm{mb}}(f)\rvert = 2\pi f\,\Delta p_0\, T^2 / \left(1 + (2\pi f T)^2\right)$. It is band-pass with a peak at $f_{pk} = 1/(2\pi T_{\mathrm{mb}})$, a direct fingerprint of the blast duration. The linear N-wave has $\lvert P_{N}(f)\rvert = \tfrac{2\Delta p}{T_N}\left|\tfrac{T_N\cos x}{2\pi f} - \tfrac{2\sin x}{(2\pi f)^2}\right|$ with $x = \pi f T_N$; it vanishes at DC and has its first non-trivial null where $\tan x = x$, at $f_{null} \approx 1.43/T_N$. Peak and null errors are

$$
\epsilon_{f_{pk}} = \frac{\lvert f_{pk,\mathrm{synth}} - f_{pk,\mathrm{meas}}\rvert}{f_{pk,\mathrm{meas}}}\times 100\,\%, \qquad
\epsilon_{f_{null}} = \frac{\lvert f_{null,\mathrm{synth}} - f_{null,\mathrm{meas}}\rvert}{f_{null,\mathrm{meas}}}\times 100\,\%,
$$

taken from trial-averaged, smoothed spectra. These test $T_{\mathrm{mb}}$ and $T_N$ from the frequency domain, independently of the time-domain duration error.

*Coherence* is reported only when at least eight segments are pooled; with fewer it is biased towards 1.

#### 4.3.3 Timing and TDOA accuracy

TDOAs are estimated by plain cross-correlation of the band-passed events, interpolated by a factor of 16. GCC-PHAT [18], [19],

$$
\hat{G}_{ij}(\omega) = \frac{X_i(\omega)X_j^*(\omega)}{\lvert X_i(\omega)X_j^*(\omega)\rvert}, \qquad
\widehat{\Delta\tau}_{ij} = \arg\max_{\tau}\ \mathcal{F}^{-1}\{\hat{G}_{ij}\},
$$

is available but was not used: on these recordings the background noise is 0.8–0.9 correlated between channels, and PHAT's whitening locks onto it at zero lag. One sample at 51.2 kHz is 19.5 µs. The reference TDOAs are the model labels of Section 3.2 computed from the reconstructed scene. The error is $\epsilon_{ij} = \widehat{\Delta\tau}_{ij} - \Delta\tau_{ij}^{\mathrm{ref}}$ for pairs with $i < j$, and

$$
\mathrm{MAE} = \overline{\lvert\epsilon_{ij}\rvert}, \qquad
\mathrm{RMSE} = \sqrt{\overline{\epsilon_{ij}^2}}, \qquad
\mathrm{Bias} = \overline{\epsilon_{ij}}.
$$

The reference includes survey uncertainty (the shooter position and the miss distance), so the reported error is an upper bound on the pure model error. The $N - 1$ independent TDOAs per event are also reported separately, since all pairs are correlated.

#### 4.3.4 Shock-to-blast delay

The shock-to-blast delay is measured as $\Delta t^{\mathrm{meas}} = t_{\mathrm{mb}} - t_{\mathrm{sw}}$ from the recording and compared with the model's $\tau_{\mathrm{mb}} - \tau_{\mathrm{sw}}$ at the surveyed geometry. With drag this tests the ballistic library directly, since the delay at a few hundred metres is dominated by the bullet's time of flight. The closest-point-of-approach approximation predicts $\tau_{\mathrm{mb}} - \tau_{\mathrm{cpa}}$; its error is reported for comparison.

---

## 5. Results

### 5.1 Time-Domain Waveform Agreement

Table 3 gives, per shot, the unfitted model values against the recording and the correlation after the level and duration fit of Section 4.2. Peaks are channel averages. Correlation is over aligned windows (shockwave 1 ms after a 100 Hz high-pass, blast 12 ms after a 50 Hz high-pass), averaged over the four channels.

**Table 3.** Shockwave and blast against the Cipatat recordings (real / model before fit).

| Shot | SW peak (Pa) | $T_N$ (µs) | SW $r$ | MB peak (Pa) | MB positive phase (ms) | MB $r$ |
|---|---:|---:|---:|---:|---:|---:|
| 01 | 106 / 93 | 248 / 210 | 0.93 | 2.2 / 26 | 2.1 / 0.53 | 0.52 |
| 02 | 132 / 115 | 339 / 307 | 0.84 | 5.5 / 12 | 0.7 / 0.53 | 0.54 |
| 03 | 74 / 189 | 325 / 240 | 0.89 | 3.2 / 9.6 | 1.4 / 0.53 | 0.40 |
| 04 (5 rounds) | 175–191 / 91 | 255–273 / 318 | 0.82–0.84 | 3.0–3.5 / 29 | 3.3–3.5 / 0.53 | 0.85–0.88 |
| 05 | 54 / 83 | 391 / 325 | 0.84 | 0.22 / 18 | 6.0 / 0.53 | 0.29 |
| 06 | 124 / 124 | 458 / 424 | 0.87 | 0.67 / 9.0 | 3.4 / 0.53 | 0.90 |
| 15 | 103 / 115 | 334 / 297 | 0.87 | 2.7 / 28 | 2.5 / 0.53 | 0.93 |
| 16 | 88 / 81 | 249 / 220 | 0.94 | 1.8 / 29 | 3.1 / 0.53 | 0.76 |
| 17 (5 shots) | 325–396 / 417 | 221–229 / 193 | 0.89–0.91 | 16–46 / 99–107 | 1.1–1.8 / 0.53 | 0.71–0.89 |

**Shockwave.** The shape matches with $r$ = 0.82–0.94. The unfitted peak is within about ±20 % except on three shots whose survey is already doubtful: shot 03 (model 2.5× too strong; the miss distance is probably larger), shot 04 (2× too weak; probably smaller) and shot 05 (1.5× too strong). The durations in Table 3 are measured on the band-limited, upsampled signal, which adds 40–60 µs on both sides; measured between the two steepest rises and corrected for the sensor's response (about 35 µs), Whitham's duration law agreed within about 7 %. The real N-waves have a smaller, more rounded rear shock than the model, partly from the microphone response.

**Muzzle blast.** The blast shape, with the far-field terms of Section 2.3, matches with median $r$ = 0.86 (0.29–0.93); with a plain Friedlander pulse the median was 0.72. Two blasts got worse (shot 01, 0.72 → 0.52, and the last round of shot 17, 0.84 → 0.71): their real blasts have a long, ragged positive phase that neither shape follows. The lowest values (shots 03 and 05) are blasts that barely stand out of machinery noise or the noise floor. The unfitted blast is 2–80 times too strong and its positive phase is 1.3–11 times too short, because the Kinney–Graham fits are used far outside their range (Section 5.4).

Fig. 4 (`[to be generated]`) overlays synthesized and measured waveforms at a representative sensor for shots 01, 06 and 17.

### 5.2 Frequency-Domain Agreement

A first spectral evaluation was made on shot 01 (5.56 mm, 306 m, miss distance 20 m, 26 °C).

**Table 4.** Spectral agreement, shot 01.

| Event | Band (Hz) | $\bar{C} > 0.8$ bandwidth | LSD (dB) | Peak or null, measured / synthesized |
|---|---|---|---|---|
| N-wave | 200–20 000 | up to 4.5 kHz | `[ ]` | $f_{null}$ 5.9 / 7.0 kHz |
| Muzzle blast | 50–4000 | `[ ]` | `[ ]` | $f_{pk}$ 88 / 275 Hz |

The N-wave null follows from the measured and modelled durations (0.234 and 0.205 ms in that evaluation). The blast peak frequency is three times too high, consistent with its positive phase being too short. That evaluation used the unfitted blast level, which gave a Pearson correlation of −0.14 and a peak error of 920 % for the blast against 0.82 and 28 % for the N-wave.

> **TODO:** pool all nine shots for Table 4 (with $K \ge 8$ segments for coherence) and repeat the blast evaluation with the far-field shape and a corrected level.

### 5.3 Timing Agreement

**TDOAs.** On shot 01 the measured TDOAs differed from the model labels by 34 µs MAE for the shockwave and 7 µs for the blast. The shockwave value includes the uncertainty of the trajectory: with the bullet on the other side of the array the error was 810 µs, which is how the side was chosen (Section 4.1). On the five shots at 88 m, with the ground reflection on and the bullet passing 4.3 m to the side and about 1 m above the array, the direct shockwave TDOAs matched within 8 µs RMS, and the reflection delays of every channel within about 0.05 ms. The top microphone arrives 70–160 µs earlier than the scene predicts on shots 02, 04, 06 and 17, which suggests that those bullets passed somewhat above the array while the scene assumes a horizontal trajectory.

**Shock-to-blast delay.** Table 5 compares the measured delays with the model at the surveyed geometry.

**Table 5.** Shock-to-blast delay (ms), real / model with drag.

| 01 | 02 | 03 | 04 | 05 | 06 | 15 | 16 | 17 |
|---|---|---|---|---|---|---|---|---|
| 443 / 450 | 344 / 354 | 607 / 680 | 436–443 / 408 | 709 / 748 | 1094 / 1096 | 318 / 316 | 427 / 440 | 121–124 / 115 |

Over eight shots (03 left out) the RMS difference is 5.1 %: within ±1 % for 5.56 mm, −3.5 to −7 % for 7.62×39 and −5.0 % for 12.7 mm. Shots 03, 04 and 05 have doubtful reference geometry. A constant-speed bullet would give delays about 10–20 % longer at these ranges; the companion paper shows the resulting range error [32].

> **TODO:** report the closest-point-of-approach delay error per shot (Section 4.3.4) and the TDOA statistics over all nine shots.

### 5.4 Muzzle-Blast Source Level and Directivity

The blast level is compared with published data in terms of the source level $L_{Eb} = L_E(r) + 10\log_{10}(4\pi r^2)$ in dB re $(20\ \mu\mathrm{Pa})^2\mathrm{s}$, the sound exposure level referred to 1 m in a lossless medium, broadband over the 16 Hz–4 kHz octaves. This is the quantity of the Dutch shooting-noise method [30], whose emission data for defence weapons [29] give octave-band $L_{Eb}$ at 6–8 angles from the line of fire for weapons covering the generator's calibres. With $W = 2$ g the generator's $L_{Eb}$ is about 146.5 dB from 3 to 300 m (lower beyond, from the far-field shaping).

**Table 6.** Measured source level $L_{Eb}$ (dB) [29], fitted directivity, and the equivalent charge that matches the 90° level.

| Weapon | 90° | Front (~24°) | Rear (~160°) | $e_W$ | $W_{90}$ (g TNT) | Generator ($W$ = 2 g) − 90° |
|---|---:|---:|---:|---:|---:|---:|
| C7 rifle, 5.56 (two series) | 137.7 / 142.1 | 146.2 / 147.7 | 129.7 / 133.6 | 0.66 / 0.55 | 0.32 / 0.79 | +8.7 / +4.4 |
| M16A2 rifle, 5.56 | 142.3 | 149.2 | 134.9 | 0.54 | 0.82 | +4.2 |
| HK416 14.5 in, 5.56 | 139.5 | 145.4 | 133.6 | 0.46 | 0.46 | +6.9 |
| Minimi, 5.56 | 138.6 | 144.8 | 131.7 | 0.47 | 0.38 | +7.8 |
| FAL, 7.62×51 | 145.3 | 149.4 | 137.0 | 0.50 | 1.57 | +1.1 |
| MAG, 7.62×51 | 145.2 | 149.3 | 134.1 | 0.57 | 1.53 | +1.2 |
| AW .308, muzzle brake | 142.2 | 142.7 | 139.0 | 0.21 | 0.81 | +4.2 |
| .338 Lapua, muzzle brake | 145.4 | 147.7 | 141.1 | 0.28 | 1.61 | +1.0 |
| M82A1 12.7, muzzle brake | 153.0 | 151.6 | 153.9 | −0.11 | 8.3 | −6.5 |

**Level.** With $W = 2$ g the generator matches 7.62 mm and .338 at the side of the gun within about 1 dB, but is 4–9 dB too strong for 5.56 mm, and 10–17 dB too strong behind the shooter because it has no directivity. At 3 m it gives a 165 dB peak and a 0.51 ms positive phase, against a median of about 160 dB and 0.47 ms (b = 0.88) for rifles measured by Beck *et al.* [23] at 3–90° from the line of fire; its spectrum peak at 3–30 m (about 300 Hz) matches their 250–330 Hz. The octave spectra show the same picture: for 5.56 mm at 90° the measured spectrum peaks near 1 kHz, the generator's near 250–500 Hz (13 dB too much at 250 Hz). The side blast of a small rifle is "smaller" (shorter, higher in frequency) than a single charge predicts.

**Directivity.** Hirsch and Bertels [24] describe the muzzle blast as an explosion whose equivalent radius depends on the angle $\theta$ from the line of fire, $R_W(\theta) = R_{W0}(1 + e_W\cos\theta)$, so that the radiated energy varies as $R_W^3$, that is, $L(\theta) - L(90°) = 30\log_{10}(1 + e_W\cos\theta)$. Fitted to the data of [29], this model reproduces the measured angle dependence within 0.3–1.6 dB RMS. Maher and Shaw [35] measured on-axis-to-rear level differences of about 10–30 dB across rifles, handguns and a shotgun, in the same range. The fitted $e_W$ is 0.46–0.66 for service rifles and machine guns (Hirsch and Bertels report 0.40–0.45 for rifles and 0.30–0.35 for pistols), 0.2–0.3 for sniper rifles with a muzzle brake, and slightly negative for the 12.7 mm rifle, whose brake throws the blast backwards.

The same model fits naturally into the Hopkinson–Cranz frame, because the equivalent radius scales as $W^{1/3}$:

$$
W(\theta) = W_{90}\,(1 + e_W\cos\theta)^3,
$$

with $\theta$ the angle between the bullet direction and the muzzle-to-sensor direction. In the generator this reproduces the $30\log_{10}$ rule within about 1 dB over 0–180° ($e_W$ = 0.5: +5.7, +3.1, 0, −4.2 and −10.3 dB at 0°, 60°, 90°, 120° and 180°, against +5.3, +2.9, 0, −3.7 and −9.0 dB), and it also shortens the side and rear blast and raises its frequency, as measured. Per-calibre values from Table 6 are $W_{90} \approx$ 0.4–0.8 g for 5.56 mm, 1.5 g for 7.62×51, 1.6 g for .338 and 8 g for 12.7 mm with a brake; 7.62×39 and 7.62×54R are not in the data.

**Far field.** Even with these source levels, the generator's blast in free field remains stronger than the Cipatat blasts at several hundred metres. Since the source level is now within a few decibels of measured data, the remaining excess at long range must come from propagation that the generator does not model: ground impedance, refraction by wind and temperature gradients, turbulence and vegetation. Aguilar and Desai [21] likewise found that measured blast duration and rise time follow a smooth trend with distance only up to about 300 m.

> **TODO:** implement per-calibre $W_{90}$ and $e_W$ in `gen_config.ini`, repeat Table 3's blast columns, and quantify the far-field excess against the Cipatat blasts.

### 5.5 Consolidated Results

| Component | Evidence | Result |
|---|---|---|
| Shockwave shape | 9 shots, after level fit | $r$ = 0.82–0.94 |
| Shockwave level | 9 shots, unfitted | within ±20 % on 6 of 9; 3 shots with doubtful survey off by 1.5–2.5× |
| N-wave duration | 9 shots | Whitham within about 7 % |
| Shock-to-blast delay | 8 shots, drag | 5.1 % RMS |
| Shockwave TDOA | shot 01; shots at 88 m | 34 µs MAE; 8 µs RMS with ground reflection |
| Blast TDOA | shot 01 | 7 µs MAE |
| Blast shape | 9 shots, after level fit | median $r$ = 0.86 |
| Blast level | 9 shots; published data | 2–80× too strong at 88–764 m; source level within ~1 dB (7.62) to 9 dB (5.56) at 90° |
| Ground reflection | 88 m shots | delays within 0.05 ms; ratio 0.26–0.28 |

The evidence supports the shockwave model (shape, level, duration and timing) and the drag-aware timing. It supports the blast's timing and its far-field shape, but not its level, which needs the per-calibre charge, the directivity and a propagation model beyond free field.

---

## 6. Discussion

### 6.1 Physical Interpretation

The results support the use of separate models for the two dominant gunshot components. The ballistic shockwave requires a moving-source formulation because its emission point is not fixed at the muzzle; the Mach-cone solution accounts for projectile travel to that point before acoustic propagation to the sensor, and with drag the shock-to-blast delay agrees with measurements to 5.1 % RMS. The muzzle blast is represented by a fixed source with a range-dependent blast waveform. Separating them reproduces the double-event structure of a supersonic gunshot without numerical fluid dynamics.

The shockwave and the blast are on very different footing. The shockwave follows from theory and published bullet data with no fitted constant, and it matches. The blast relies on an explosive-charge analogy that is extrapolated by two orders of magnitude in scaled distance; its timing is exact by construction, its far-field shape is calibrated, and its level is not yet right.

### 6.2 Importance of Frequency-Domain Validation

Waveform correlation shows that the overall transient shape is reproduced, but a generator for acoustic sensing must also reproduce the frequency content. Coherence alone does not establish this: it shows that phase is preserved but not that energy is correctly distributed across frequency. The power-spectrum comparison, the log-spectral distance, and the peak and null frequencies check the amplitude spectrum directly and tie it to the model parameters $T_{\mathrm{mb}}$ and $T_N$. On shot 01 the N-wave null was 18 % high and the blast peak three times too high, the latter pointing at the blast duration rather than its shape.

### 6.3 Sources of Model Error

**Survey.** The reference geometry of three shots is doubtful, and the miss distance enters the shockwave level as $b^{-3/4}$; a 2.5× peak error corresponds to a miss distance about three times larger. The side of the trajectory and its vertical angle are not surveyed.

**Amplitude scale.** The recordings' full scale was estimated from the shockwave model itself (±3 dB), so shockwave peaks are a consistency check, and absolute blast levels carry the same ±3 dB.

**Shockwave level and rise time.** Sadler *et al.* [28] measured 150, 142 and 134 dB peak-to-peak for 5.56 mm shockwaves at 1, 7 and 22 m miss distance; Whitham's law with the library bullet gives 160, 147 and 140 dB. Part of the 5–10 dB difference may be the bandwidth of their recording (125 kHz), which lowers fast peaks. Bass *et al.* [34] measured rise times of 2–18 µs for 40 Pa–2.8 kPa shocks at 0.2–92 m from the trajectory, matched by weak-shock theory without turbulence; longer rise times, beyond 100 µs, are reported for weak shocks far from the trajectory [9], [28]. The generator rounds the front only by absorption.

**Muzzle-blast level and directivity.** Section 5.4.

**Propagation.** Only one flat-ground reflection with a constant coefficient is modeled. Refraction, turbulence, terrain echoes and vegetation are not. On the test range, low-frequency terrain echoes of a strong shockwave lasted more than a second [32]; the generator's echo layer adds discrete echoes, not a coda. Multipath of both events is analysed in [31].

**Microphone response.** The real N-waves have a rounder rear shock than the model; the PILAR-V sensor adds about 35 µs to the measured N-wave duration. Stage 3 models a band-pass, not the capsule's full response.

### 6.4 Atmospheric Model Limitations

The implementation includes ISO 9613-1 absorption and a first-order uniform-wind correction. Absorption reaches about 1.5 dB at 4 kHz and 5 dB at 8 kHz over 50 m (Section 2.4), and 15 dB at 4 kHz over 500 m, so it shapes the upper part of the N-wave spectrum and contributes to the blast's far-field rounding. The wind bound $d\lvert\mathbf{v}_w\rvert/c^2$ (Section 2.5) shows that for a baseline of a few metres even moderate wind exceeds the timing accuracy claimed here, so the wind condition of each recording must be reported. Temperature-gradient refraction and turbulence are excluded; no bound is derived for them, and they limit extrapolation to longer ranges or strongly stratified conditions.

### 6.5 Calibration Dependence

The shockwave branch needs no fitted constant: bullet dimensions, muzzle velocity and ballistic coefficient come from published data. The blast branch needs a source level and, for realism away from the side of the gun, a directivity. Table 6 shows that published emission data can supply both per weapon without live-fire recordings of one's own. The far-field shape constants were fitted on the same development set used here, so the blast-shape correlations are not independent.

---

## 7. Limitations and Future Work

**Limitations.** The validation uses one sensor type on one kind of site, nine development recordings, and a survey that is doubtful for three of them. The amplitude scale is estimated. The blast level is extrapolated and too strong, and the blast has no directivity. Shock rise-time growth, refraction, turbulence, terrain codas and vegetation are not modeled. The shock branch is disabled below Mach 1.1, so weak-shock regimes near Mach 1 are not modeled.

**Future work.**

1. Per-calibre equivalent charge and the directivity $W(\theta) = W_{90}(1 + e_W\cos\theta)^3$ (Section 5.4), with the near-field NIJ recordings of Routh and Maher [26] (12 microphones on a 3 m semicircle at 500 kHz) as a second check.
2. A far-field propagation term for the blast beyond free field, calibrated on the Cipatat blasts, and a derived bound for refraction and turbulence [16].
3. Shock rise time growing with miss distance, checked against Stoughton [9].
4. The closest-point-of-approach timing comparison and pooled spectral statistics over all shots.
5. Independent recordings (new shots, a second site, the project's own array) held out from all calibration.
6. A downstream experiment showing that detection algorithms rank the same way on synthetic and real data; the companion paper [32] uses the generator for its hardware and drag studies.

---

## 8. Conclusion

Acoustic gunshot sensing is limited by the scarcity of well-characterized, annotated multichannel recordings. This paper presented a physics-based generator that synthesizes multichannel recordings of arbitrary size, with exact ground-truth arrival times and TDOAs, without live-fire experiments. It combines a Whitham N-wave with bullet dimensions, a Mach-cone arrival model with optional exponential drag from a sourced ballistic library, and a Friedlander/Hopkinson–Cranz blast with a calibrated far-field shape, and renders them with absorption, wind, a ground reflection, outdoor noise layers and a microphone and ADC model.

On nine test-range recordings from a PILAR-V sensor at 88–764 m, the shockwave matched in shape ($r$ = 0.82–0.94), in unfitted level (within ±20 % on six of nine shots) and in duration (within about 7 %), and the drag-aware model reproduced the shock-to-blast delays with 5.1 % RMS. The blast's far-field shape raised its median correlation from 0.72 to 0.86, but its level, extrapolated from explosive-charge fits, was 2–80 times too strong. Published emission data show that a per-calibre charge and a two-parameter directivity correct the source within a few decibels, leaving far-field propagation as the remaining gap. The generator is used as the test "world" of the companion detector paper [32].

---

## References

[1] R. L. Showen, "Operational gunshot location detection in high-noise environments," in *Proc. SPIE—Surveillance and Assessment Technologies for Law Enforcement*, vol. 3577, 1998. *(verify title and pages)*

[2] R. C. Maher, "Acoustical characterization of gunshots," in *Proc. IEEE Workshop on Signal Processing Applications for Public Security and Forensics (SAFE)*, 2007.

[3] T. Damarla, *Battlefield Acoustic Sensing for ISR Applications*. Amsterdam, The Netherlands: IOS Press, 2014. *(verify title, publisher, year)*

[4] G. L. Duckworth, D. C. Gilbert, and J. E. Barger, "Acoustic counter-sniper system," in *Proc. SPIE Int. Symp. Enabling Technologies for Law Enforcement and Security*, vol. 2938, 1997.

[5] R. C. Maher, "Modeling and signal processing of acoustic gunshot recordings," in *Proc. IEEE 12th Digital Signal Processing Workshop & 4th IEEE Signal Processing Education Workshop*, 2006, pp. 257–261.

[6] R. C. Maher and T. K. Routh, "Advancing forensic analysis of gunshot acoustics," in *Proc. 139th Audio Engineering Society Convention*, 2015, Preprint 9471.

[7] G. B. Whitham, "The flow pattern of a supersonic projectile," *Commun. Pure Appl. Math.*, vol. 5, no. 3, pp. 301–348, 1952.

[8] G. B. Whitham, *Linear and Nonlinear Waves*. New York, NY, USA: Wiley, 1974.

[9] R. Stoughton, "Measurements of small-caliber ballistic shock waves in air," *J. Acoust. Soc. Am.*, vol. 102, no. 2, pp. 781–787, 1997.

[10] F. G. Friedlander, "The diffraction of sound pulses. I. Diffraction by a semi-infinite plane," *Proc. R. Soc. Lond. A*, vol. 186, no. 1006, pp. 322–344, 1946.

[11] G. F. Kinney and K. J. Graham, *Explosive Shocks in Air*, 2nd ed. Berlin, Germany: Springer-Verlag, 1985.

[12] C. N. Kingery and G. Bulmash, "Airblast parameters from TNT spherical air burst and hemispherical surface burst," Ballistic Research Laboratory, Aberdeen Proving Ground, MD, USA, Tech. Rep. ARBRL-TR-02555, 1984.

[13] Nesar, Whitaker, and R. C. Maher, "A geometric approach for generating synthetic gunshot acoustic signals," AES conference paper, 2024. *(verify full author initials, venue, and year)*

[14] P. C. L. de Almeida and J. A. Apolinário Jr., "Sintetizador de sinais de tiros," in *Proc. XXXIII Simpósio Brasileiro de Telecomunicações (SBrT)*, Juiz de Fora, MG, Brazil, Sep. 1–4, 2015.

[15] International Organization for Standardization, *Acoustics—Attenuation of Sound During Propagation Outdoors—Part 1: Calculation of the Absorption of Sound by the Atmosphere*, ISO 9613-1:1993, Geneva, Switzerland, 1993.

[16] E. M. Salomons, *Computational Atmospheric Acoustics*. Dordrecht, The Netherlands: Kluwer Academic Publishers, 2001.

[17] R. Kabealo and S. J. Wyatt, "Gunshot/Gunfire Audio Dataset," Zenodo, 2022. doi: 10.5281/zenodo.7004819. *(confirm this DOI resolves to the record used; version vs. concept DOI)*

[18] C. H. Knapp and G. C. Carter, "The generalized correlation method for estimation of time delay," *IEEE Trans. Acoust., Speech, Signal Process.*, vol. 24, no. 4, pp. 320–327, Aug. 1976.

[19] J. Chen, J. Benesty, and Y. A. Huang, "Time delay estimation in room acoustic environments: An overview," *EURASIP J. Adv. Signal Process.*, vol. 2006, Art. no. 026503, 2006.

[20] R. L. McCoy, *Modern Exterior Ballistics: The Launch and Flight Dynamics of Symmetric Projectiles*. Atglen, PA, USA: Schiffer Military History, 1999.

[21] J. R. Aguilar and S. V. Desai, "Model for small arms fire muzzle blast wave propagation in air," in *Proc. SPIE 8184*, Prague, Czech Republic, 2011, p. 81840B, doi: 10.1117/12.903043.

[22] R. C. Maher, "Acoustical modeling of gunshots including directional information and reflections," in *Proc. 131st Audio Engineering Society Convention*, New York, NY, USA, 2011. *(verify preprint number)*

[23] S. D. Beck, H. Nakasone, and K. W. Marr, "Variations in recorded acoustic gunshot waveforms generated by small firearms," *J. Acoust. Soc. Am.*, vol. 129, no. 4, pp. 1748–1759, 2011, doi: 10.1121/1.3557045.

[24] K.-W. Hirsch and W. Bertels, "Estimation of the directivity pattern of muzzle blasts," in *Proc. AIA-DAGA*, Merano, Italy, 2013, pp. 961–963.

[25] K. S. Fansler, "Description of muzzle blast by modified ideal scaling models," *Shock and Vibration*, vol. 5, pp. 1–12, 1998.

[26] T. K. Routh and R. C. Maher, "Recording anechoic gunshot waveforms of several firearms at 500 kilohertz sampling rate," *Proc. Meetings on Acoustics*, vol. 26, Art. no. 030001, 2016, doi: 10.1121/2.0000262.

[27] G. Klingenberg, "Gun muzzle blast and flash," *Propellants, Explosives, Pyrotechnics*, vol. 14, no. 2, pp. 57–68, 1989, doi: 10.1002/prep.19890140204.

[28] B. M. Sadler, T. Pham, and L. C. Sadler, "Optimal and wavelet-based shock wave detection and estimation," *J. Acoust. Soc. Am.*, vol. 104, no. 2, pp. 955–963, 1998.

[29] Ministerie van Defensie, "Emissiegegevens wapens Defensie voor rekenmethode schietgeluid," 10 Oct. 2024. *(confirm the public source of the data file)*

[30] Omgevingsregeling (BWBR0045528), Bijlage XVIIIc, "Rekenmethode geluid civiele buitenschietbanen, militaire buitenschietbanen en militaire springterreinen," version 2024-01-01; with F. J. M. van der Eerden, F. H. A. van den Berg, and D. Kaptein, "Toelichting op toepassen van methoden voor meten en rekenen aan schietgeluid," TNO report 2014 R10135 v1.1, 2015.

[31] A. L. L. Ramos, S. Holm, S. Gudvangen, and R. Otterlei, "The multipath propagation effect in gunshot acoustics and its impact on the design of sniper positioning systems," in *Proc. SPIE 8711*, 2013, p. 87110A, doi: 10.1117/12.2018739.

[32] R. Ardianto, D. Darlis, and S. Prawirasastra, "Two-event acoustic gunshot detection and shooter localization with a single tetrahedral array: Algorithms and real-time FPGA architecture," in preparation (Paper 2).

[33] F. Magand, A. Donzier, and F. Molliex, "PILAR acoustic gunshot detection & localization system: Principles of acoustic localization of small caliber gunshots," in *Proc. CFA/DAGA'04*, Mar. 2004, pp. 563–564.

[34] H. E. Bass, B. A. Layton, L. N. Bolen, and R. Raspet, "Propagation of medium strength shock waves through the atmosphere," *J. Acoust. Soc. Am.*, vol. 82, no. 1, pp. 306–310, 1987.

[35] R. C. Maher and S. R. Shaw, "Directional aspects of forensic gunshot recordings," in *Proc. AES 39th Int. Conf. Audio Forensics*, 2010.

[36] R. C. Maher and S. R. Shaw, "Gunshot recordings from digital voice recorders," in *Proc. AES 54th Int. Conf. Audio Forensics*, London, UK, Jun. 2014.

---

## Pre-submission checklist (delete this section)

1. **Permission for the Cipatat recordings (§4.1, §5):** they come from a military test range. Obtain written permission to publish results, sensor details and the site name, or anonymize them.
2. **Independent test set:** the far-field blast shape and the ground coefficient were calibrated on the development set. Hold out recordings and report them separately.
3. **Replace every `[ ]`** (§3.8, §5.2) and regenerate Figs. 3–4 with the current generator.
4. **Blast source (§5.4):** implement per-calibre $W_{90}$ and $e_W$, rerun Table 3's blast columns and quantify the far-field excess.
5. **Amplitude scale (§4.1):** obtain the recorder's input range.
6. **Timing (§5.3):** add the closest-point-of-approach comparison and the TDOA statistics over all nine shots; this is the main evidence for the geometry.
7. **Related work (§1):** read [13] and [14]; confirm the differences. Complete [13]'s author and venue details.
8. **References:** verify [1], [3], [13], [17], [22], [29]. Renumber in order of first appearance ([21]–[33] were appended on 4 Dec 2026; [12] is no longer the source of the fits, which are [11]).
9. **Regenerate all results** from a tagged commit and archive the logs; the values here were transcribed from `python/project.md`, `python/util_signal_similarity.md`, `sound/Cipatat_ori/metadata.md`, `sound/Cipatat_clean/metadata.md` and the source check of 4 Dec 2026.
10. **Runtime (§3.8):** measure it.
