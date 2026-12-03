# Dutch shooting-noise calculation method (Omgevingsregeling, Bijlage XVIIIc): what is useful for GSL

Source: Omgevingsregeling (BWBR0045528), version 2024-01-01, **Bijlage XVIIIc**, "rekenmethode geluid civiele buitenschietbanen, militaire buitenschietbanen en militaire springterreinen".
https://wetten.overheid.nl/BWBR0045528/2024-01-01#BijlageXVIIIc

Extracted Dec 2026 for GSL. The formulas were read from the images on the official page and retyped here. Check them against the source before using them in code.

## What the method is (and is not)

- A **legal noise-exposure model** for shooting ranges: linear propagation, octave bands from 16 Hz to 4 kHz, 50 m to 15 km, averaged over 27 weather classes. Its output is the annoyance-weighted noise load B_s in dB(A), not waveforms.
- Every level is a **sound exposure level** L_E (energy, dB re (20 µPa)²·s). There are no peak pressures, rise times or pulse shapes. GSL works with waveforms, so these numbers serve as energy and spectral cross-checks, not as signal templates.
- The muzzle-blast source data, the ground-damping data and the weather-weight data (five files), and the programs ShowdB and ShowKog, are **not public**. The law refers to the TNO report *Toelichting op toepassing van methoden voor meten en rekenen aan schietgeluid* (TNO 2014 R10135) for:
  - the measurement method;
  - the weapon categories with their default source levels;
  - how to model ranges.
  See the separate notes on TNO 2014 R10135 v1.1 (rifle category tables 5.56 / 7.62 / 8.58 / 12.7 mm).

Relevance to GSL, from most to least useful:

1. **Bullet-noise (shockwave) model**, §4.6.1, §4.6.2, §4.6.6 (sections 3–5 below). A closed-form source level, characteristic frequency and propagation loss for the N-wave as a function of bullet d, l and Mach number. It can serve as an independent check of the generator's Whitham model (`gs_gen_physic.py`) and of the detector's dP / T_N fit (Stage 3 and 4).
2. **Muzzle-blast directivity handling**, §4.4.1 and §4.6.1 (section 6): angle definition, cubic-spline interpolation over angle, and the omnidirectional average.
3. **Weather and ground**, §2.3, §2.5, §4.4.2, §4.5.2, §4.6.4 (sections 7–8): effective sound speed, the 27 sound-speed profiles, ground classes with flow resistivity, and the upper limit on ground damping set by turbulence. Useful for building `gen_config.ini` test scenarios and for detection range versus weather.
4. **Air absorption table**, §4.6.3 (section 9): one-third-octave ISO 9613-1 values at 10 °C / 80 % RH.
5. Validity limits (section 2) and physical background (section 10).

---

## 1. Basic definitions (§2.2)

| Quantity | Definition |
|---|---|
| Sound exposure E [Pa²s] | E = ∫ p²(t) dt over the pulse (A- or C-weighted) |
| Sound exposure level L_E | L_E = 10 lg(E/E0), E0 = (20 µPa)²·s, written L_AE or L_CE |
| Source level L_Eb (point source) | **L_Eb = L_E + 10 lg(4π r²)**, with L_E at distance r in a homogeneous lossless medium, per octave band. Applies to muzzle blast and detonation. Bullet noise has its own definition (section 3) |

Main equation (4.1, 4.2), per source b, octave band f_k and weather class m:

```
L_E(b,m,f_k) = L_Eb(b,f_k) − [ D_geo + D_lucht(f_k) + D_bodem(f_k,m) + D_scherm(f_k,m) + D_nlin ]
```

D_geo is geometric spreading, D_lucht air absorption, D_bodem ground (including the weather effect), D_scherm screening, and D_nlin the non-linear extra loss (bullet noise only).

Reflections:
- Specular reflections from near-vertical surfaces (within 10° of vertical) are modelled with image sources, L*_Eb = L_Eb − D_refl.
- A forest edge (three or more rows of trees) gives diffuse reflections, modelled with several incoherent virtual sources.
- Only single reflections are counted.

## 2. Validity limits (§4.2, §2.9)

- Distance from **50 m to 15 km**.
- The lower limit is also set by **non-linear propagation close to the gun**: the linear model only holds once peak levels have fallen enough. That happens further out for heavy weapons than for light ones.
- The TNO measurement method uses a C-weighted peak below 154 dB as the linearity criterion. For small arms this is typically met beyond 5–10 m.
- Frequency range from the 16 Hz to the 4 kHz octave. Above 4 kHz is outside the method, which matters for GSL because the shockwave band is 1–8 kHz.
- The atmosphere is assumed horizontally uniform. The method does not hold at land–water transitions or in sea-breeze situations.
- GSL implication: NIJ blast data at 3 m (about 172 dB peak) lie in the non-linear zone. Far-field blast directivity should come from measurements at 10 m or more (TNO tables), or be checked against them.

## 3. Bullet noise: geometry and source point (§2.6, §2.9, §4.6.1)

Bullet parameters (§2.6, figure 2.1):
- **d_kogel**: maximum bullet diameter [m].
- **l_kogel**: *effective length*, the axial distance from the bullet tip to the point of maximum diameter (the ogive length, **not** the overall length). Note: `ammo_data.csv` `L_mm` is the overall length.

Bullet speed is **linear** in distance (2.6): `v_k = v0 + v1·x`, with v1 < 0 [1/s]. GSL uses `v = v0·e^(−s/λ)`. At the muzzle, v1 ≈ −v0/λ.

Mach number and Mach angle (2.7, 2.8), with **c10 = 337.6 m/s** fixed (10 °C, 1 atm):

```
M = v_k / c10          sin μ = c10 / v_k          ξ = 90° − μ
```

Three zones around the trajectory (figure 2.2):
- **I**, behind the gun: bullet noise neglected.
- **II**, the Mach zone: highest level.
- **III**, beyond the target: lower but not negligible.

The boundary angles are (4.25):

```
ξ_b = acos(c10 / v0)      ξ_e = acos(c10 / v_e)      (v_e = speed at the target; ξ_e = 0 if the bullet goes subsonic first, then there is no zone III)
```

Light weapons: the trajectory is taken as parallel to the ground (elevation 0°). Indirect-fire weapons (howitzers, mortars) need another method.

**Source point on the trajectory** (4.19). The gun is at the origin, x along the line of fire, the receiver at (x_r, y_r), and the source point at (x_s, 0). Solve the quartic:

```
(x_r − x_s)² · (v0 + v1·x_s + c10) · (v0 + v1·x_s − c10) = c10² · y_r²
with 0 ≤ x_s < x_r and x_s < |(c10 − v0)/v1|
```

- If the solution lies beyond the target, use the target position.
- If the local speed there is below 1.02·c0, use the point where v = 1.02·c0.

This is the same "local Mach-angle shock emission" point that GSL's drag-aware range fit (Stage 3) solves.

## 4. Bullet noise: source level and spectrum (§4.6.1)

Broadband source level (4.20), with d and l in m and M the Mach number at the source point:

```
L_Eb = 161.9 + 10 lg( d_kogel³ / l_kogel^(3/4) ) + 10 lg( M^(9/4) / (M² − 1)^(3/4) )      for M > 1.02
```

Characteristic frequency, which shifts downward with distance R from the source point because of non-linear lengthening of the N-wave (4.21):

```
f_kogel = 175.2 · (M² − 1)^(1/4) / M^(3/4) · l_kog^(1/4) / d_kog · 1 / R^(1/4)
```

This is the frequency counterpart of Whitham's T_N ∝ d·(M²−1)^(1/8)·b^(1/4)/l^(1/4): the same R^(1/4) and l^(−1/4) scaling, so f_kogel ~ 1/T_N. It gives an independent check on the `[range]` T_N term and on the generator's N-wave duration.

One-third-octave spectrum (4.22), for octaves k = 1..9 (16 Hz to 4 kHz) and thirds j = 1..3:

```
L_Eb,j(f_k) = L_Eb + C_k,j − 10 lg Σ_k Σ_j 10^(C_k,j/10)

C_k,j =  2.5 + 28 lg(f_k,j / f_kogel)    for f_k,j <  0.65·f_kogel
C_k,j = −5.0 + 12 lg(f_k,j / f_kogel)    for f_k,j ≥ 0.65·f_kogel
```

So the spectrum rises at +28 dB/decade below the peak, peaks near 0.65·f_kogel, and falls at −12 dB/decade above it. Octave level (4.23): `L_Eb(f_k) = 10 lg Σ_j 10^(L_Eb,j(f_k)/10)`.

### Worked numbers for the GSL library (illustration only)

Calculated with `ammo_data.csv` d and v0, at the muzzle speed, with **l_kogel assumed to be 0.5 × overall length**. Replace that with real ogive lengths.

| Calibre | M (v0) | L_Eb [dB] | f_kogel at 10 m | at 100 m | at 500 m | ξ_b |
|---|---|---|---|---|---|---|
| 5.56 NATO | 2.81 | 112.9 | 4.2 kHz | 2.4 kHz | 1.6 kHz | 69.1° |
| 7.62 NATO | 2.48 | 116.1 | 3.3 kHz | 1.9 kHz | 1.2 kHz | 66.2° |
| 7.62×39 | 2.13 | 116.2 | 3.3 kHz | 1.9 kHz | 1.2 kHz | 62.0° |
| 7.62×54R | 2.44 | 115.8 | 3.4 kHz | 1.9 kHz | 1.3 kHz | 65.8° |
| 8.6×70 (.338) | 2.68 | 116.4 | 3.2 kHz | 1.8 kHz | 1.2 kHz | 68.1° |
| 12.7 NATO | 2.63 | 120.5 | 2.4 kHz | 1.3 kHz | 0.9 kHz | 67.6° |

(9 mm at M ≈ 1.07 is close to the M > 1.02 limit, where the formula diverges. Not meaningful.)

Implications for GSL:
- The shockwave's energy peak drops from about 4 kHz at 10 m miss distance to about 1–1.5 kHz at hundreds of metres. The `[tdoa]` SW band of 1–8 kHz and the SW/MB classifier's frequency rules should hold across that whole range.
- L_Eb scales with d³: 12.7 mm is about 7–8 dB above 5.56. That's an independent prior for the calibre category beside the Whitham dP fit.

## 5. Bullet noise: propagation (§4.6.2, §4.6.6)

Point sources (muzzle blast and detonation), spherical spreading (4.24): `D_geo = 10 lg( 4π (R/r0)² )`, r0 = 1 m.

Bullet noise in **zone II**: spreading goes from cylindrical (10 lg R, near the trajectory at constant speed) towards 25 lg R (deceleration and turbulence) and finally 20 lg R beyond 10 km. With k = −v1/c10, r0 = 1 m, R_max = 10 km and x_t = the supersonic length of the trajectory:

```
R_trans = max[ 1, min( (M²−1)(x_t/2)² / (M² c10 / f_kogel),  (1/√π)·( (3/2)·L·x_t²·(M²−1) / (M² μ0²) )^(1/3) ) ]
          L = 1.1 m (turbulence correlation length), μ0² = 1e-5                                        (4.26)

R ≤ R_trans:            D_geo,II = 10 lg( (R²k + R(M²−1)) / (r0²k + r0(M²−1)) )                         (4.27a)
R_trans < R ≤ R_max:    D_geo,II = 10 lg( (R_trans²k + R_trans(M²−1)) / (r0²k + r0(M²−1)) ) + 25 lg(R/R_trans)             (4.27b)
R > R_max:              D_geo,II = [same first term] + 25 lg(R_max/R_trans) + 20 lg(R/R_max)                   (4.27c)
```

**Zone III** (beyond the target, outside the Mach zone), with R1 = target → nearest point P on the Mach-zone boundary and R2 = P → receiver (4.28):

```
D_geo,III = D_geo,II(R1) + 20 lg( max(R2, R0) / R0 ),     R0 = 2 + R1/100
```

**Non-linear extra loss**, zone II only (for zone III, only over R1) (4.54):

```
D_nlin = 5 lg( 1 + ½·√(1 + (M²−1)/(r0 k)) · ln[ ( R + (M²−1)/(2k) + √(R² + R(M²−1)/k) ) / ( r0 + (M²−1)/(2k) + √(r0² + r0(M²−1)/k) ) ] )
```

Use in GSL: an energy-domain check of how the generator's SW amplitude falls with miss distance. It also gives a model for how SW detectability falls off for lateral shooters, which matters for the `SW only` and `MB only` event handling.

## 6. Muzzle blast: directivity handling (§2.9, §4.4.1, §4.5.1, §4.6.1)

- Point source with direction-dependent emission. For light small arms, **front-to-back difference of about 15 dB**; heavier weapons are less directional.
- Source point: the muzzle for light weapons, slightly in front of it for heavier ones (modelled by an extended barrel length L_loop). Recoilless weapons: a single source at the **breech** (the breech blast dominates).
- Data: octave spectra L_Eb(φ_j, f_k) for N angles. φ is measured clockwise from the line of fire in plan view, 0° = line of fire. With no data beyond 180°, emission is symmetric. With only 0° given, the source is omnidirectional.
- **Emission angle with gun elevation α_e**: `φ = acos( cos α_e · cos φ_p )`, with φ_p the plan-view angle. Height differences between source and receiver are ignored (far-field approximation).
- **Interpolation over angle** (4.7): cubic spline per octave band, `L_Eb(φ) = A·L_Eb(φ_j) + B·L_Eb(φ_j+1) + C·L''_Eb(φ_j) + D·L''_Eb(φ_j+1)`, B = 1 − A, with second derivatives stored in the data file. Outside the first and last angles the end values are held constant.
- **Omnidirectional equivalent** (4.6): energy average over angles with weights g_j. The law uses it for training areas where the firing direction is unknown.
- Shotguns: any pellet bullet noise is included in the muzzle-blast source level (no separate shockwave).

Use in GSL: the 30° grid from 0° to 180° and the spline rule are a sensible format for a per-calibre blast-directivity table in `gen_config.ini [muzzle_blast]`. Fill it from the TNO category tables (10 m, linear range) and NIJ (3 m, near field).

## 7. Weather: effective sound speed and 27 profiles (§2.3, §4.4.2)

Effective sound speed (2.4), with T in K, u = horizontal wind [m/s], φ = wind direction (where it comes from, from north, clockwise) and θ = propagation direction:

```
c = 20.064·√T + u·cos(φ − θ − 180°)
```

(GSL already uses this form in the TNO measurement method, relation 2.5, for range measurements.)

27 sound-speed profiles c_n(h), h above local ground, h0 = 0.1 m, c10 = 337.6 m/s (4.9):

| Group | Profile | b_n [m/s] |
|---|---|---|
| 1 (n = 1–7) | c10 + b_n[(h/h0 + 1)^(−0.3) − 1] | 10, 3, 1, −1, −3, −6, −10 |
| 2 (n = 8–18) | c10 + b_n·ln(h/h0 + 1) | −1, −0.4, −0.2, **0 (neutral, n = 11)**, 0.2, 0.4, 0.7, 1.1, 1.5, 2, 2.5 |
| 3 (n = 19–27) | c10 + b_n[(h/h0 + 1)^(+0.3) − 1] | −1, −0.5, −0.2, 0.2, 0.4, 0.65, 1, 1.4, 2 |

Upwind (refracting upward): n = 1–3, 8–10, 19–21. Neutral: n = 11. Downwind: n = 4–7, 12–18, 22–27.

Ground damping per class comes from parabolic-equation results stored as 20th-order polynomials in R. These cover:
- receiver heights 0.1–15 m;
- source heights 0.1–50 m;
- 3 ground hardnesses;
- 9 octave bands.

They are valid from 15 m out. Reciprocity holds: D(hs,hr) = D(hr,hs). For other heights: `D(hs,hr) = D(15,hs) + D(15,hr) − D(15,15)`. The coefficients are not public.

Use in GSL:
- The profile set is a ready list of weather cases for `gen_config.ini` stress tests (detection range and TDOA bias under upwind and downwind refraction, 50–1000 m).
- Temperature and wind change c and so the SW → MB Δt range solve; the detector currently uses `[physics] temperature_c` only.

## 8. Ground classes and turbulence limit (§2.5, §4.5.2, §4.6.4)

| Ground type | Example | Flow resistivity σ [N·s·m⁻⁴] | Roughness z0 [m] |
|---|---|---|---|
| 1 smooth, reflecting | water, concrete | ∞ | 0.0002 |
| 2 rough, absorbing | grassland | 3·10⁵ | 0.03 |
| 3 rough, very absorbing | sand | 1·10⁵ | 0.03 |
| 4 very rough, very absorbing | heath, farmland, **forest, built-up areas** | 1·10⁵ | 0.25 |

- σ above 2·10⁵ counts as "absorbing", below as "very absorbing".
- Mixed ground along the path: downwind and neutral cases weight by path fractions f_z, f_a, f_h. For upwind, only the zones near the source and receiver count: distances d_s and d_r, with q = 21 / 10 / 16.5 and α = 0.9 / 0.85 / 0.78 for profile groups 1 / 2 / 3.
- **Turbulence caps ground damping** (table 4.6, per class, ground and octave): roughly 6–29 dB. The cap is lowest (6–9 dB) at 125 Hz over hard ground. Apply the cap to D_bodem + D_scherm.

Use in GSL:
- σ values for a Delany–Bazley ground impedance if `[ground]` moves beyond a constant reflection coefficient (currently `reflection_coeff_mb = 0.9` for grass).
- The turbulence cap is a realistic upper limit on how much ground effect can hide a blast.

## 9. Air absorption (§4.6.3, table 4.5)

ISO 9613-1 at 10 °C and 80 % RH, dB/km, per one-third octave (j = 1, 2, 3 within each octave):

| Octave [Hz] | 16 | 31.5 | 63 | 125 | 250 | 500 | 1000 | 2000 | 4000 |
|---|---|---|---|---|---|---|---|---|---|
| j=1 | 0.00452 | 0.0179 | 0.0669 | 0.254 | 0.764 | 1.63 | 2.86 | 6.23 | 19.0 |
| j=2 | 0.00715 | 0.0282 | 0.108 | 0.378 | 1.02 | 1.97 | 3.57 | 8.76 | 28.7 |
| j=3 | 0.0113 | 0.0444 | 0.167 | 0.547 | 1.31 | 2.36 | 4.62 | 12.7 | 43.9 |

- For muzzle blast, the octave source spectrum is first split into thirds by linear interpolation between neighbouring octaves (4.29), with extrapolated end values L(f0) = 2L(f1) − L(f2) and L(f10) = 2L(f9) − L(f8). D_lucht per octave is then the energy-weighted mean of the third-octave values (4.30).
- Bullet noise is already computed in thirds.
- Use in GSL: a reference value for the generator's ISO 9613-1 implementation at one fixed condition. At 1 km the 4 kHz octave loses about 20–44 dB, which explains why far blasts lose their high-frequency content.

## 10. Physical background worth quoting (§2.9, §3.5, §4.3)

- Three components: **muzzle blast**, **detonation** and **bullet noise**. The shockwave (Mach wave) is a cone spreading from the trajectory at the speed of sound and is *always heard before the muzzle blast*.
- As the bullet slows, the Mach angle grows and the Mach front becomes a **curved** cone (figure 2.2). That is the same physics as GSL's drag-aware shock-emission model.
- Bullet-noise source levels are **calculated** (section 4); muzzle-blast source levels are **measured**.
- Bursts (§3.5): most machine guns still give separately audible reports. Above 25 rounds/s the reports merge, and the count of rounds is still used. GSL's 600 rpm rule is 10 rounds/s, well below that.
- Enclosed ranges (shooting ranges with baffles and roofs) are modelled as replacement point sources with measured levels. Free-field data don't apply there. For GSL this means strong local reflections (walls, vehicles) need their own treatment, as with the `echoes` layer.

## Not useful for GSL

- Chapter 3 (rating B_s, day/evening/night periods, low-frequency penalty, correction for occasional use) and chapters 5–6 (reporting requirements, B_s < 50 dB(A)): regulatory only.
- Source areas and training-area modelling (formulas 4.16–4.18): annoyance averaging over unknown positions.
