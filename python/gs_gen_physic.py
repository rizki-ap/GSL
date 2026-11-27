"""
gs_gen_physic.py -- physics, geometry and configuration library of the gunshot signal generator
================================================================================================

Used by
  gs_gen_clean_signal.py  Stage 1  noiseless multichannel pressure signal  -> <name>_clean.wav / .json
  gs_gen_add_noise.py     Stage 2  reverberation and noise                  -> <name>_noisy.wav / .json
  gs_gen_apply_adc.py     Stage 3  microphone, analog chain, ADC            -> <name>.wav / .json
Not meant to be run directly.

What is modelled
  Ballistic shockwave   Mach-cone emission point and arrival time (closed form), N-wave
                        amplitude and duration from Whitham's weak-shock scaling.
  Muzzle blast          Friedlander pulse; amplitude and duration from Hopkinson-Cranz
                        scaled distance with the Kinney-Graham free-air fits. Far-field shape
                        (Nov 2026, calibrated on Cipatat): a finite rise time that grows with
                        range, and a part of the pulse evolved towards an N-wave (deeper
                        negative phase), see friedlander_waveform().
  Propagation           speed of sound from temperature, first-order uniform wind,
                        ISO 9613-1 absorption applied as a causal frequency-domain filter.
  Ground reflection     optional ([ground] enabled): flat ground below the array, image-source
                        method. The reflected shockwave is the direct-shock solution at the
                        image of each sensor (its own arrival time, miss distance, N-wave
                        amplitude and duration); the reflected blast comes from the image path.
                        Constant reflection coefficient per event.
  Geometry              any number of sensors, explicit shooter position and bullet direction.

Assumptions and validity (see the physics audit for the numbers)
  * straight bullet path (no gravity drop). Speed is constant by default
    ([bullet] drag_model = none); drag_model = exponential models the speed loss as
    v(s) = v0 exp(-s / decay_length) (constant drag coefficient), which shifts arrival times
    and TDOAs and switches the shockwave off where the bullet is no longer supersonic
  * free field, or one flat reflecting ground ([ground]); no muzzle directivity, no refraction
    or turbulence, no terrain or vegetation scattering
  * wind: uniform; applied to the acoustic path only
  * the N-wave result is a far-field result (the wave must be fully formed)
  * the Kinney-Graham fits are published for scaled distance Z <= 40 m/kg^(1/3); beyond that
    the blast is extrapolated (a warning is issued once). W is an empirical surrogate for a
    gun, not a real charge

To calibrate against recordings: [shockwave] amp_scale, dur_scale; [muzzle_blast] w_g_tnt,
amp_scale, dur_scale.
To verify against the sources: WHITHAM_K_P (amplitude coefficient) and the Kinney-Graham
duration expression.
"""

import configparser
import sys
import warnings

import numpy as np
from scipy.fft import next_fast_len
from scipy.signal import butter, sosfiltfilt

# ===========================================================================
# Constants
# ===========================================================================
P_ATM = 101325.0        # reference atmospheric pressure (Pa)

# Whitham weak-shock coefficients for the N-wave of a projectile
#   dP  = WHITHAM_K_P * p_atm * (M^2-1)^(1/8) * d / (L^(1/4) * b^(3/4))
#   T_N = WHITHAM_K_T * M * d * (b/L)^(1/4) / (c * (M^2-1)^(3/8))
WHITHAM_K_P = 0.53
WHITHAM_K_T = 1.82
B_MIN = 0.05            # m, lower bound on b in the N-wave laws (avoids the b -> 0 singularity)
KG_Z_MAX = 40.0         # m/kg^(1/3), upper end of the published Kinney-Graham range

# Projectiles: d = diameter (m), L = length (m), v0 = muzzle velocity (m/s),
# lam = drag decay length (m) for drag_model = exponential: v(s) = v0 exp(-s / lam).
# v0 and lam are COMPUTED from ammunition data (ammo_data.csv: muzzle velocity, G1/G7 ballistic
# coefficient) by util_ballistic_library.py: standard drag tables, ICAO atmosphere (15 C,
# 101.325 kPa), lam fitted to the time of flight while the bullet is above Mach 1.1 (max 2000 m).
# resolve_bullet scales lam with the air density of [atmosphere]. Check ammo_data.csv against
# your own ammunition tables (several inputs are approximate) and rerun the utility.
# Override per run with [bullet] diameter_mm, length_mm, muzzle_velocity_mps, decay_length_m.
BULLET_LIBRARY = {
    "5.56_NATO":      dict(d=5.70e-3,  L=0.023,  v0=948.0, lam=765.0),    # 5.56x45 M855/SS109 (M16, MINIMI 5.56)
    "7.62_NATO":      dict(d=7.82e-3,  L=0.0285, v0=838.0, lam=971.0),    # 7.62x51 M80 ball (MINIMI 7.62, SM2)
    "7.62x39":        dict(d=7.92e-3,  L=0.0268, v0=718.0, lam=701.0),    # 57-N-231 / M43 ball (AK47)
    "7.62x54R":       dict(d=7.92e-3,  L=0.032,  v0=823.0, lam=994.0),    # 7N1 (Dragunov)
    "8.6x70":         dict(d=8.58e-3,  L=0.0394, v0=905.0, lam=1605.0),   # .338 Lapua Magnum 250 gr (AX338)
    "12.7_NATO":      dict(d=12.95e-3, L=0.058,  v0=887.0, lam=1745.0),   # 12.7x99 M33 ball (STEYR HS50)
    "9mm_Parabellum": dict(d=9.02e-3,  L=0.0155, v0=360.0, lam=430.0),    # 9x19 124 gr, barely supersonic
}
LAM_REF_T_C, LAM_REF_P_KPA = 15.0, 101.325   # atmosphere of the library's lam
# Other names accepted for bullet.caliber
# Project limits (project.md, "Project rules"). The 12.7x99 bullet itself measures 12.95 mm.
PROJECT_MAX_RANGE_M = 1000.0          # project rule of 14 Nov 2026 (was 2000 m)
PROJECT_MIN_RANGE_M = 50.0          # closer = friendly zone (allowed here, flagged by the detector)
PROJECT_MAX_BULLET_DIAMETER_MM = 13.0
PROJECT_MAX_RPM = 600.0             # bursts: rounds at least 100 ms apart

BULLET_ALIASES = {"5.56x45": "5.56_NATO", "7.62x51": "7.62_NATO", "12.7x99": "12.7_NATO",
                  "9x19": "9mm_Parabellum", ".338_Lapua": "8.6x70", "338_Lapua": "8.6x70"}
DRAG_MODELS = ("none", "exponential")

# Microphone-array presets, selectable with -mic_config=<NAME> on the command line or
# [geometry] mic_config = <NAME> in the .ini. Each preset is a [mic_config.<NAME>] section; any
# geometry key it does not set (array_type, l_array, mic_positions, mic_positions_file) falls
# back to [geometry]. These built-in copies make the presets work with an .ini that predates
# them; a [mic_config.<NAME>] section in the .ini overrides them key by key.
DEFAULT_MIC_CONFIG = "Tetrahedral-0,3"
MIC_CONFIG_PRESETS = {
    # Regular 4-mic tetrahedron, 0.30 m edge (formerly "PilarV"; default)
    "Tetrahedral-0,3": {"array_type": "tetrahedron", "l_array": "0.30"},
    # Real PILAR-V sensor ("Trackball"; Cipatat recordings): ring of 3 mics, radius
    # 0.2055 m at 0/120/240 deg + 1 mic 0.2412 m above. Frame x = north, y = west, z = up.
    "PILAR-V": {"array_type": "custom",
                "mic_positions": "0.2055,0,0; -0.1028,0.178,0; -0.1028,-0.178,0; 0,0,0.2412"},
    # miniDSP UMA-8 v2, 4 of its 7 mics: the centre mic (#0, origin) + ring mics #1, #3, #5
    # (42.5 mm radius, 120 deg apart), all at z = 0 (devices/UMA-8-usb_mic_array.md; numbering and
    # rotation from ODAS minidsp.cfg, verify on the board)
    "UMA8": {"array_type": "custom",
             "mic_positions": "0,0,0; 0,0.0425,0; 0.036806,-0.02125,0; -0.036806,-0.02125,0"},
}
MIC_CONFIG_KEYS = ("array_type", "l_array", "mic_positions", "mic_positions_file")


# Which acoustic events stage 1 synthesises: [signal] components in the .ini, or
# -components=<NAME> on the command line. The ground truth always describes both events;
# its 'generated' flags say which ones are in the signal.
COMPONENTS = ("both", "shockwave", "muzzle_blast")
COMPONENT_ALIASES = {"both": "both", "all": "both",
                     "shockwave": "shockwave", "shock": "shockwave", "sw": "shockwave",
                     "muzzle_blast": "muzzle_blast", "muzzle": "muzzle_blast",
                     "blast": "muzzle_blast", "mb": "muzzle_blast"}


def normalize_components(name):
    """'both' / 'shockwave' / 'muzzle_blast' (aliases: all; shock, sw; muzzle, blast, mb)."""
    key = str(name).strip().lower().replace("-", "_")
    if key not in COMPONENT_ALIASES:
        raise ValueError(f"unknown components '{name}' -- valid: {', '.join(COMPONENTS)} "
                         f"(aliases: sw, mb, blast)")
    return COMPONENT_ALIASES[key]


def add_components_argument(parser):
    """Add the -components option (also --components) to stage 1's argparse parser."""
    parser.add_argument("-components", "--components", dest="components", default=None,
                        metavar="WHICH",
                        help="acoustic events to synthesise: both (shockwave + muzzle blast), "
                             "shockwave, or muzzle_blast (aliases: sw, mb, blast). "
                             "Default: [signal] components in the .ini (both).")


# ===========================================================================
# Configuration
# ===========================================================================
DEFAULTS = {
    "signal":      {"components": "both"},
    "geometry":    {"mic_config": DEFAULT_MIC_CONFIG,
                    "l_array": "0.30", "array_type": "tetrahedron",
                    "mic_positions": "", "mic_positions_file": ""},
    "adc":         {"fs": "100000", "bit_depth": "16",
                    "mic_lo": "40.0", "mic_hi": "20000.0"},
    "calibration": {"real_noise_rms": "0.000595", "real_rt60": "1.32",
                    "real_peak_norm": "0.098", "real_noise_slope": "-2.46"},
    "analog_chain": {"enabled": "false", "mic_sensitivity_mv_per_pa": "22.4",
                     "preamp_gain_db": "40.0", "adc_vref_peak_v": "2.5"},
    "adc_multi_channel": {"type": "simultaneous", "conversion_time_us": "2.0",
                          "gain_mismatch_pct": "0.0", "offset_mismatch_mv": "0.0",
                          "mismatch_seed": "42"},
    "bullet":      {"caliber": "5.56_NATO", "mach": "2.5", "muzzle_velocity_mps": "0",
                    "diameter_mm": "0", "length_mm": "0", "drag_model": "none",
                    "decay_length_m": "0"},
    "trajectory":  {"mode": "range_miss", "range": "200.0", "y_miss": "10.0", "shooter_height_m": "1.5",
                    "shooter_pos": "", "direction": "", "azimuth_deg": "0", "elevation_deg": "0"},
    "atmosphere":  {"enabled": "true", "temp_c": "20.0", "humidity_pct": "50.0",
                    "pressure_kpa": "101.325"},
    "propagation": {"wind_mps": "0,0,0"},
    "shockwave":   {"mach_threshold": "1.1", "amp_scale": "1.0", "dur_scale": "1.0"},
    "muzzle_blast": {"w_g_tnt": "2.0", "amp_scale": "1.0", "dur_scale": "1.0",
                     "rise_time_s": "0.0", "rise_time_per_m_s": "1.4e-6", "nwave_half_range_m": "400.0"},
    "timing":      {"pre_roll": "0.010", "post_roll": "0.150"},
    "ground":      {"enabled": "false", "array_height_m": "2.0",
                    "reflection_coeff_sw": "0.7", "reflection_coeff_mb": "0.9"},
    "noise":       {"model": "layers", "noise_floor_pa": "0.005",
                    "rt60": "1.25", "noise_rms_pa": "0.075", "noise_slope": "-2.4",
                    "layers": "colored", "level_mode": "absolute", "snr_db": "30.0",
                    "snr_ref": "shockwave"},
    "output":      {"basename": "gunshot_sim", "seed": "0"},
}


def _vec(s, n=3):
    """'x, y, z' (or 'x; y; z') -> list of n floats."""
    parts = [p for p in str(s).replace(";", ",").split(",") if p.strip() != ""]
    v = [float(p) for p in parts]
    if len(v) != n:
        raise ValueError(f"expected {n} comma-separated numbers, got '{s}'")
    return v


def _validate_config(cfg):
    """Fail early, with a clear message, on values that would otherwise give NaN or inf."""
    def need(cond, msg):
        if not cond:
            raise ValueError(f"config: {msg}")
    g, a, at = cfg["geometry"], cfg["adc"], cfg["atmosphere"]
    mc = f"mic_config {g['mic_config']}"
    need(g["l_array"] > 0, f"{mc}: l_array must be > 0")
    need(g["array_type"] in ("tetrahedron", "custom"), f"{mc}: array_type must be 'tetrahedron' or 'custom'")
    if g["array_type"] == "custom":
        need(g["mic_positions"] is not None and len(g["mic_positions"]) >= 2,
             f"{mc}: array_type = custom needs mic_positions or mic_positions_file with >= 2 sensors")
    need(a["fs"] > 0 and a["bit_depth"] >= 2, "adc.fs must be > 0 and adc.bit_depth >= 2")
    need(0 < a["mic_lo"] < a["mic_hi"], "adc.mic_lo must be > 0 and < adc.mic_hi")
    need(0.0 <= at["humidity_pct"] <= 100.0, "atmosphere.humidity_pct must be in [0, 100]")
    need(at["pressure_kpa"] > 0 and at["temp_c"] > -273.15, "atmosphere pressure/temperature invalid")
    b = cfg["bullet"]
    need(b["mach"] >= 0 and b["muzzle_velocity_mps"] >= 0, "bullet.mach and muzzle_velocity_mps must be >= 0")
    need(b["diameter_mm"] >= 0 and b["length_mm"] >= 0, "bullet.diameter_mm and length_mm must be >= 0")
    need(b["drag_model"] in DRAG_MODELS, f"bullet.drag_model must be one of {DRAG_MODELS}")
    need(b["decay_length_m"] >= 0, "bullet.decay_length_m must be >= 0")
    t = cfg["trajectory"]
    need(t["mode"] in ("range_miss", "explicit"), "trajectory.mode must be 'range_miss' or 'explicit'")
    if t["mode"] == "explicit":
        need(t["shooter_pos"] is not None, "trajectory.mode = explicit needs shooter_pos")
    # Project limits (project.md, "Project rules"): outdoor only, 50-1000 m, calibre <= 12.7 mm
    need(t["shooter_height_m"] >= 0, "trajectory.shooter_height_m must be >= 0")
    dist = (float(np.hypot(t["range"], t["y_miss"])) if t["mode"] == "range_miss"
            else float(np.linalg.norm(np.asarray(t["shooter_pos"], dtype=float)[:2])))
    need(dist <= PROJECT_MAX_RANGE_M, f"shooter distance {dist:.0f} m is beyond the project's "
                                      f"{PROJECT_MAX_RANGE_M:.0f} m")
    if dist < PROJECT_MIN_RANGE_M:
        print(f"[config] NOTE: shooter distance {dist:.0f} m < {PROJECT_MIN_RANGE_M:.0f} m: inside the "
              f"friendly zone (the detector flags such shots 'friendly')")
    b_d = cfg["bullet"]["diameter_mm"]
    need(b_d <= PROJECT_MAX_BULLET_DIAMETER_MM,
         f"bullet.diameter_mm {b_d} is above the project's 12.7 mm calibre "
         f"(bullet diameter <= {PROJECT_MAX_BULLET_DIAMETER_MM} mm)")
    need(cfg["timing"]["pre_roll"] >= 0 and cfg["timing"]["post_roll"] >= 0, "timing roll values must be >= 0")
    need(cfg["noise"]["rt60"] > 0, "noise.rt60 must be > 0")
    need(cfg["noise"]["model"] in ("simple", "realistic", "layers"),
         "noise.model must be 'simple', 'realistic' or 'layers'")
    need(cfg["noise"]["model"] != "realistic" and "room" not in cfg["noise"]["layers"],
         "the project is outdoor only: noise.model = realistic and the 'room' layer simulate an "
         "enclosed space (use model = layers with echoes, colored, wind, ...)")
    need(cfg["noise"]["level_mode"] in ("absolute", "snr"), "noise.level_mode must be 'absolute' or 'snr'")
    need(cfg["noise"]["snr_ref"] in ("shockwave", "muzzle_blast", "peak"),
         "noise.snr_ref must be 'shockwave', 'muzzle_blast' or 'peak'")
    need(cfg["adc_multi_channel"]["type"] in ("simultaneous", "multiplexed"),
         "adc_multi_channel.type must be 'simultaneous' or 'multiplexed'")
    sw, mb = cfg["shockwave"], cfg["muzzle_blast"]
    need(sw["mach_threshold"] >= 1.0, "shockwave.mach_threshold must be >= 1")
    need(sw["amp_scale"] > 0 and sw["dur_scale"] > 0, "shockwave amp_scale and dur_scale must be > 0")
    need(mb["w_g_tnt"] > 0 and mb["amp_scale"] > 0 and mb["dur_scale"] > 0,
         "muzzle_blast w_g_tnt, amp_scale and dur_scale must be > 0")
    need(mb["rise_time_s"] >= 0 and mb["rise_time_per_m_s"] >= 0 and mb["nwave_half_range_m"] >= 0,
         "muzzle_blast rise_time_s, rise_time_per_m_s and nwave_half_range_m must be >= 0")
    gr = cfg["ground"]
    need(gr["array_height_m"] > 0, "ground.array_height_m must be > 0")
    need(-1.0 <= gr["reflection_coeff_sw"] <= 1.0 and -1.0 <= gr["reflection_coeff_mb"] <= 1.0,
         "ground reflection coefficients must be in [-1, 1]")


def add_mic_config_argument(parser):
    """Add the -mic_config option (also --mic_config / --mic-config) to a stage's argparse parser."""
    parser.add_argument("-mic_config", "--mic_config", "--mic-config", dest="mic_config", default=None,
                        metavar="NAME",
                        help="microphone array preset: Tetrahedral-0,3 (regular tetrahedron, 0.30 m edge), "
                             "PILAR-V (the real sensor) or UMA8 (miniDSP "
                             "UMA-8 v2: centre mic + ring mics #1, #3, #5) -- any [mic_config.NAME] section of the .ini. "
                             "Default: [geometry] mic_config in the .ini (Tetrahedral-0,3), or, for the noise "
                             "and ADC stages, the preset recorded in the upstream .json.")


def upstream_mic_config(meta):
    """mic_config recorded in an upstream stage's .json (None if absent)."""
    try:
        return meta["config_used"]["geometry"].get("mic_config")
    except (KeyError, TypeError, AttributeError):
        return None


LEGACY_MIC_CONFIG_NAMES = {"pilarv": "Tetrahedral-0,3"}   # renamed Nov 2026


def _mic_config_section(cp, name):
    """Name of the [mic_config.<name>] section (case-insensitive match)."""
    sections = {s.split(".", 1)[1].lower(): s for s in cp.sections() if s.startswith("mic_config.")}
    key = str(name).strip().lower()
    if key in LEGACY_MIC_CONFIG_NAMES and key not in sections:
        key = LEGACY_MIC_CONFIG_NAMES[key].lower()
    if key not in sections:
        valid = ", ".join(s.split(".", 1)[1] for s in sections.values())
        raise ValueError(f"unknown mic_config '{name}' -- valid: {valid} "
                         f"(add a [mic_config.{name}] section to the .ini to define it)")
    return sections[key]


def load_config(path, mic_config=None, components=None):
    """Load an .ini file, falling back to DEFAULTS for anything missing (including a missing
    file). Returns a nested dict of resolved values (native types, lists instead of arrays),
    used for the computation AND echoed into every output .json for reproducibility.

    mic_config: microphone-array preset name ([mic_config.<NAME>] section, see
    MIC_CONFIG_PRESETS); None uses [geometry] mic_config.

    components: acoustic events to synthesise ('both', 'shockwave', 'muzzle_blast' or an
    alias, see normalize_components); None uses [signal] components.

    Per-channel hardware: optional [analog_chain_ch0], [analog_chain_ch1], ... sections override
    mic_sensitivity_mv_per_pa / preamp_gain_db for that channel (anything not overridden uses
    [analog_chain]); result in cfg["analog_chain_per_channel"], one dict per sensor of the
    selected array (at least 4)."""
    cp = configparser.ConfigParser()
    cp.read_dict(DEFAULTS)
    cp.read_dict({f"mic_config.{k}": v for k, v in MIC_CONFIG_PRESETS.items()})
    if path is not None:
        if not cp.read(path):
            print(f"WARNING: config file '{path}' not found -- using built-in defaults.", file=sys.stderr)

    def opt_vec(section, key):
        s = cp.get(section, key).strip()
        return _vec(s) if s else None

    # ---- microphone array: the selected [mic_config.<NAME>] preset, falling back to [geometry]
    mic_section = _mic_config_section(cp, mic_config or cp.get("geometry", "mic_config"))
    geo = {k: (cp.get(mic_section, k) if cp.has_option(mic_section, k) else cp.get("geometry", k))
           for k in MIC_CONFIG_KEYS}
    array_type = geo["array_type"].strip().lower()
    mic_positions = None
    if array_type == "custom":
        inline = geo["mic_positions"].strip()
        fpath = geo["mic_positions_file"].strip()
        if inline:
            mic_positions = [_vec(row) for row in inline.split(";") if row.strip()]
        elif fpath:
            mic_positions = np.loadtxt(fpath, delimiter=",", comments="#", ndmin=2).tolist()
    n_sensors = len(mic_positions) if mic_positions else 4

    nominal = dict(mic_sensitivity_mv_per_pa=cp.getfloat("analog_chain", "mic_sensitivity_mv_per_pa"),
                   preamp_gain_db=cp.getfloat("analog_chain", "preamp_gain_db"))
    per_channel = []
    for i in range(max(4, n_sensors)):
        section, ch = f"analog_chain_ch{i}", dict(nominal)
        if cp.has_section(section):
            for key in ("mic_sensitivity_mv_per_pa", "preamp_gain_db"):
                if cp.has_option(section, key):
                    ch[key] = cp.getfloat(section, key)
        per_channel.append(ch)

    cfg = {
        "signal": dict(components=normalize_components(components or cp.get("signal", "components"))),
        "geometry": dict(mic_config=mic_section.split(".", 1)[1],
                         l_array=float(geo["l_array"]), array_type=array_type,
                         mic_positions=mic_positions),
        "adc": dict(fs=cp.getint("adc", "fs"), bit_depth=cp.getint("adc", "bit_depth"),
                    mic_lo=cp.getfloat("adc", "mic_lo"), mic_hi=cp.getfloat("adc", "mic_hi")),
        "calibration": dict(real_noise_rms=cp.getfloat("calibration", "real_noise_rms"),
                            real_rt60=cp.getfloat("calibration", "real_rt60"),
                            real_peak_norm=cp.getfloat("calibration", "real_peak_norm"),
                            real_noise_slope=cp.getfloat("calibration", "real_noise_slope")),
        "analog_chain": dict(enabled=cp.getboolean("analog_chain", "enabled"),
                             mic_sensitivity_mv_per_pa=nominal["mic_sensitivity_mv_per_pa"],
                             preamp_gain_db=nominal["preamp_gain_db"],
                             adc_vref_peak_v=cp.getfloat("analog_chain", "adc_vref_peak_v")),
        "analog_chain_per_channel": per_channel,
        "adc_multi_channel": dict(type=cp.get("adc_multi_channel", "type"),
                                  conversion_time_us=cp.getfloat("adc_multi_channel", "conversion_time_us"),
                                  gain_mismatch_pct=cp.getfloat("adc_multi_channel", "gain_mismatch_pct"),
                                  offset_mismatch_mv=cp.getfloat("adc_multi_channel", "offset_mismatch_mv"),
                                  mismatch_seed=cp.getint("adc_multi_channel", "mismatch_seed")),
        "bullet": dict(caliber=cp.get("bullet", "caliber"), mach=cp.getfloat("bullet", "mach"),
                       muzzle_velocity_mps=cp.getfloat("bullet", "muzzle_velocity_mps"),
                       diameter_mm=cp.getfloat("bullet", "diameter_mm"),
                       length_mm=cp.getfloat("bullet", "length_mm"),
                       drag_model=cp.get("bullet", "drag_model").strip().lower(),
                       decay_length_m=cp.getfloat("bullet", "decay_length_m")),
        "trajectory": dict(mode=cp.get("trajectory", "mode").strip().lower(),
                           range=cp.getfloat("trajectory", "range"), y_miss=cp.getfloat("trajectory", "y_miss"),
                           shooter_height_m=cp.getfloat("trajectory", "shooter_height_m"),
                           shooter_pos=opt_vec("trajectory", "shooter_pos"),
                           direction=opt_vec("trajectory", "direction"),
                           azimuth_deg=cp.getfloat("trajectory", "azimuth_deg"),
                           elevation_deg=cp.getfloat("trajectory", "elevation_deg")),
        "atmosphere": dict(enabled=cp.getboolean("atmosphere", "enabled"),
                           temp_c=cp.getfloat("atmosphere", "temp_c"),
                           humidity_pct=cp.getfloat("atmosphere", "humidity_pct"),
                           pressure_kpa=cp.getfloat("atmosphere", "pressure_kpa")),
        "propagation": dict(wind_mps=_vec(cp.get("propagation", "wind_mps"))),
        "shockwave": dict(mach_threshold=cp.getfloat("shockwave", "mach_threshold"),
                          amp_scale=cp.getfloat("shockwave", "amp_scale"),
                          dur_scale=cp.getfloat("shockwave", "dur_scale")),
        "muzzle_blast": dict(w_g_tnt=cp.getfloat("muzzle_blast", "w_g_tnt"),
                             amp_scale=cp.getfloat("muzzle_blast", "amp_scale"),
                             dur_scale=cp.getfloat("muzzle_blast", "dur_scale"),
                             rise_time_s=cp.getfloat("muzzle_blast", "rise_time_s"),
                             rise_time_per_m_s=cp.getfloat("muzzle_blast", "rise_time_per_m_s"),
                             nwave_half_range_m=cp.getfloat("muzzle_blast", "nwave_half_range_m")),
        "timing": dict(pre_roll=cp.getfloat("timing", "pre_roll"), post_roll=cp.getfloat("timing", "post_roll")),
        "ground": dict(enabled=cp.getboolean("ground", "enabled"),
                       array_height_m=cp.getfloat("ground", "array_height_m"),
                       reflection_coeff_sw=cp.getfloat("ground", "reflection_coeff_sw"),
                       reflection_coeff_mb=cp.getfloat("ground", "reflection_coeff_mb")),
        "noise": dict(model=cp.get("noise", "model").strip().lower(),
                      noise_floor_pa=cp.getfloat("noise", "noise_floor_pa"),
                      rt60=cp.getfloat("noise", "rt60"), noise_rms_pa=cp.getfloat("noise", "noise_rms_pa"),
                      noise_slope=cp.getfloat("noise", "noise_slope"),
                      layers=[x.strip().lower() for x in cp.get("noise", "layers").split(",") if x.strip()],
                      level_mode=cp.get("noise", "level_mode").strip().lower(),
                      snr_db=cp.getfloat("noise", "snr_db"),
                      snr_ref=cp.get("noise", "snr_ref").strip().lower(),
                      layer_params={sec.split(".", 1)[1].lower(): dict(cp.items(sec, raw=True))
                                    for sec in cp.sections() if sec.lower().startswith("noise.")}),
        "output": dict(basename=cp.get("output", "basename"), seed=cp.getint("output", "seed")),
    }
    _validate_config(cfg)
    return cfg


# ===========================================================================
# Scene construction
# ===========================================================================
def make_tetrahedron(edge_length):
    """Four microphone positions (m) of a tetrahedral array with edge ~ edge_length.

    The coordinates are the rounded ones also used by the detector (gs_det_signal_prepare), so
    generator and detector see the same array; the six edges differ by up to ~0.15 mm at 0.30 m."""
    raw = np.array([[0.000, 0.000, 1.000], [0.000, 0.943, -0.333],
                    [-0.816, -0.471, -0.333], [0.816, -0.471, -0.333]], dtype=float)
    return raw * (edge_length / np.linalg.norm(raw[0] - raw[1]))


def build_mic_positions(cfg):
    """(N, 3) sensor positions of the selected mic_config preset."""
    g = cfg["geometry"]
    if g["array_type"] == "custom":
        pos = np.asarray(g["mic_positions"], dtype=float)
        if pos.ndim != 2 or pos.shape[1] != 3 or len(pos) < 2:
            raise ValueError("mic positions must be an (N, 3) array with N >= 2")
        return pos
    return make_tetrahedron(g["l_array"])


def build_trajectory(cfg):
    """(shooter position = bullet origin, unit direction of the bullet).

    range_miss: shooter at (-range, y_miss, shooter_height_m - array_height_m), bullet along +x
                (horizontal), array centroid at the origin.
    explicit:   shooter_pos plus direction (vector) or azimuth/elevation (ENU, azimuth 0 = +x)."""
    t = cfg["trajectory"]
    if t["mode"] == "range_miss":
        # the array centroid is at the origin, ground.array_height_m above the ground; the gun is
        # trajectory.shooter_height_m above the ground (project defaults 2.0 m and 1.5 m)
        z = t.get("shooter_height_m", 0.0) - cfg["ground"]["array_height_m"] if "ground" in cfg else 0.0
        return np.array([-t["range"], t["y_miss"], z]), np.array([1.0, 0.0, 0.0])
    origin = np.asarray(t["shooter_pos"], dtype=float)
    if t["direction"] is not None:
        v = np.asarray(t["direction"], dtype=float)
    else:
        az, el = np.radians(t["azimuth_deg"]), np.radians(t["elevation_deg"])
        v = np.array([np.cos(el) * np.cos(az), np.cos(el) * np.sin(az), np.sin(el)])
    n = np.linalg.norm(v)
    if n == 0:
        raise ValueError("trajectory direction has zero length")
    return origin, v / n


def resolve_bullet(cfg, c):
    """(bullet parameters dict, Mach number). Speed priority: muzzle_velocity_mps, then mach,
    then the library's nominal v0. diameter_mm and length_mm override the library.
    The dict also carries 'drag' (drag model) and 'lam' (decay length, m; decay_length_m
    overrides the library; the library value is scaled to the air density of [atmosphere]).
    With drag, the returned Mach is the MUZZLE Mach."""
    name = cfg["bullet"]["caliber"].strip()
    name = BULLET_ALIASES.get(name, name)
    if name not in BULLET_LIBRARY:
        raise ValueError(f"Unknown bullet.caliber '{name}' -- valid: {list(BULLET_LIBRARY)} "
                         f"(aliases: {list(BULLET_ALIASES)})")
    bl = dict(BULLET_LIBRARY[name])
    b = cfg["bullet"]
    if b["diameter_mm"] > 0:
        bl["d"] = b["diameter_mm"] * 1e-3
    if b["length_mm"] > 0:
        bl["L"] = b["length_mm"] * 1e-3
    bl["drag"] = b.get("drag_model", "none")
    if b.get("decay_length_m", 0) > 0:
        bl["lam"] = b["decay_length_m"]          # given by the user: used as is
    elif "atmosphere" in cfg:
        # library lam is for 15 C / 101.325 kPa; drag scales with air density
        at = cfg["atmosphere"]
        bl["lam"] *= ((at["temp_c"] + 273.15) / (LAM_REF_T_C + 273.15)) * (LAM_REF_P_KPA / at["pressure_kpa"])
    if b["muzzle_velocity_mps"] > 0:
        M = b["muzzle_velocity_mps"] / c
    elif b["mach"] > 0:
        M = b["mach"]
    else:
        M = bl["v0"] / c
    return bl, float(M)


# ===========================================================================
# Propagation and arrival times
# ===========================================================================
def speed_of_sound(temp_c):
    """c = 331.3 sqrt(T / 273.15), T in kelvin (m/s). Dry air; humid air is ~0.2 % faster."""
    return 331.3 * np.sqrt((temp_c + 273.15) / 273.15)


def shock_geometry(sensor_pos, bullet_origin, v_hat, M, c, wind=None):
    """Mach-cone arrival for a straight, constant-speed bullet (v_b = M c).

      q = x_i - x_s,  a = q.u,  b = |q - a u|,  beta = sqrt(M^2 - 1)
      emission coordinate  s = a - b/beta          (valid if s >= 0)
      acoustic path        R = M b / beta
      arrival delay        tau = (a + b beta) / (M c)         (still air)

    wind (3-vector, m/s) acts on the acoustic leg only (first order):
      tau ~= s/(M c) + R / (c + wind . r_hat).

    Returns a dict (a, b, s, beta, in_cone, R, x_emit, t_emit, t_arrive, c_eff). If the sensor is
    outside the region reached by the Mach cone (s < 0), in_cone is False and the time fields are
    None. Raises ValueError for M <= 1 or a non-positive effective sound speed."""
    if not np.isfinite(M) or M <= 1.0:
        raise ValueError(f"shock_geometry needs Mach > 1 (got {M})")
    sensor_pos = np.asarray(sensor_pos, dtype=float)
    bullet_origin = np.asarray(bullet_origin, dtype=float)
    v_hat = np.asarray(v_hat, dtype=float)
    beta = float(np.sqrt(M ** 2 - 1.0))
    q = sensor_pos - bullet_origin
    a = float(np.dot(q, v_hat))
    b = float(np.linalg.norm(q - a * v_hat))
    s = a - b / beta
    rec = dict(a=a, b=b, s=s, beta=beta, in_cone=bool(s >= 0.0),
               R=None, x_emit=None, t_emit=None, t_arrive=None, c_eff=None)
    if s < 0.0:
        return rec
    R = M * b / beta
    x_emit = bullet_origin + s * v_hat
    t_emit = s / (M * c)
    c_eff = float(c)
    if wind is not None and R > 0:
        c_eff += float(np.dot(wind, (sensor_pos - x_emit) / R))
        if c_eff <= 0.0:
            raise ValueError(f"effective sound speed must be positive (got {c_eff:.4g} m/s)")
    rec.update(R=R, x_emit=x_emit, t_emit=t_emit, c_eff=c_eff, t_arrive=t_emit + R / c_eff)
    return rec


def bullet_speed(s, v0, lam):
    """Bullet speed (m/s) after s metres of flight, exponential drag: v0 exp(-s / lam)."""
    return v0 * np.exp(-np.asarray(s, dtype=float) / lam)


def bullet_time(s, v0, lam):
    """Time of flight (s) to s metres, exponential drag: lam (exp(s / lam) - 1) / v0."""
    return lam * np.expm1(np.asarray(s, dtype=float) / lam) / v0


def subsonic_distance(v0, lam, v_min):
    """Distance (m) along the path where the speed falls to v_min (0 if never above it)."""
    return float(lam * np.log(v0 / v_min)) if v0 > v_min else 0.0


def shock_geometry_drag(sensor_pos, bullet_origin, v_hat, v0, lam, c, wind=None, mach_min=1.0):
    """Shock arrival for a straight bullet slowing as v(s) = v0 exp(-s / lam).

    The first shock to reach a sensor is emitted at the path point s* that minimises the
    arrival time  f(s) = t(s) + |x - p(s)| / c  (Fermat). Its stationarity condition is the
    LOCAL Mach-angle condition  cos(phi) = c / v(s*), phi = angle between the path and the
    line from p(s*) to the sensor -- the constant-speed formula of shock_geometry is the
    lam -> infinity limit. f'(s) = 1/v(s) - (a - s)/(c r(s)) increases with s, so the root on
    [0, a] is unique and found by bisection.

    Same return dict as shock_geometry, plus M_emit (local Mach at s*), v_emit (m/s) and
    subsonic (True if the bullet is no faster than mach_min * c at s*: no shock).
    in_cone is False if the sensor is outside the cone or the emission is subsonic."""
    sensor_pos = np.asarray(sensor_pos, dtype=float)
    bullet_origin = np.asarray(bullet_origin, dtype=float)
    v_hat = np.asarray(v_hat, dtype=float)
    q = sensor_pos - bullet_origin
    a = float(np.dot(q, v_hat))
    b = float(np.linalg.norm(q - a * v_hat))
    rec = dict(a=a, b=b, s=None, beta=None, in_cone=False, R=None, x_emit=None, t_emit=None,
               t_arrive=None, c_eff=None, M_emit=None, v_emit=None, subsonic=False)

    def fprime(sv):
        r = np.hypot(a - sv, b)
        return np.exp(sv / lam) / v0 - (a - sv) / (c * r)

    if a <= 0.0 or fprime(0.0) >= 0.0:          # behind the muzzle or outside the cone
        return rec
    lo, hi = 0.0, a                               # fprime(lo) < 0 < fprime(a) = 1/v(a)
    for _ in range(100):
        mid = 0.5 * (lo + hi)
        if fprime(mid) < 0.0:
            lo = mid
        else:
            hi = mid
    s_e = 0.5 * (lo + hi)
    v_e = float(bullet_speed(s_e, v0, lam))
    M_e = v_e / c
    rec.update(s=s_e, M_emit=M_e, v_emit=v_e)
    if M_e <= max(mach_min, 1.0):
        rec["subsonic"] = True
        return rec
    R = float(np.hypot(a - s_e, b))
    x_emit = bullet_origin + s_e * v_hat
    t_emit = float(bullet_time(s_e, v0, lam))
    c_eff = float(c)
    if wind is not None and R > 0:
        c_eff += float(np.dot(wind, (sensor_pos - x_emit) / R))
        if c_eff <= 0.0:
            raise ValueError(f"effective sound speed must be positive (got {c_eff:.4g} m/s)")
    rec.update(beta=float(np.sqrt(M_e ** 2 - 1.0)), in_cone=True, R=R, x_emit=x_emit,
               t_emit=t_emit, c_eff=c_eff, t_arrive=t_emit + R / c_eff)
    return rec


def image_positions(sensor_pos, ground_z):
    """Mirror images of sensor positions (N, 3) in the horizontal ground plane z = ground_z."""
    p = np.array(sensor_pos, dtype=float, copy=True)
    p[..., 2] = 2.0 * ground_z - p[..., 2]
    return p


def muzzle_arrival(sensor_pos, shooter_pos, c, wind=None):
    """(arrival delay, range, effective sound speed) of the muzzle blast at a sensor."""
    q = np.asarray(sensor_pos, dtype=float) - np.asarray(shooter_pos, dtype=float)
    r = float(np.linalg.norm(q))
    c_eff = float(c)
    if wind is not None and r > 0:
        c_eff += float(np.dot(wind, q / r))
        if c_eff <= 0.0:
            raise ValueError(f"effective sound speed must be positive (got {c_eff:.4g} m/s)")
    return r / c_eff, r, c_eff


# ===========================================================================
# Shockwave: N-wave amplitude, duration, waveform
# ===========================================================================
def nwave_params(b, M, c, bullet, amp_scale=1.0, dur_scale=1.0, p_atm=P_ATM):
    """Peak overpressure (Pa) and total duration T_N (s) of the N-wave at perpendicular distance b
    from the trajectory (Whitham weak-shock scaling: dP ~ b^-3/4, T_N ~ b^1/4).

      dP  = K_P p_atm (M^2-1)^(1/8) d / (L^(1/4) b^(3/4))
      T_N = K_T M d (b/L)^(1/4) / (c (M^2-1)^(3/8))

    amp_scale and dur_scale are calibration factors. b is limited below by B_MIN."""
    if not np.isfinite(M) or M <= 1.0:
        raise ValueError(f"N-wave model requires M > 1; got M={M:.6g}")
    be = max(float(b), B_MIN)
    k = M * M - 1.0
    dP = WHITHAM_K_P * p_atm * k ** (1 / 8) * bullet["d"] / (bullet["L"] ** 0.25 * be ** 0.75)
    T = WHITHAM_K_T * M * bullet["d"] * (be / bullet["L"]) ** 0.25 / (c * k ** (3 / 8))
    return float(dP * amp_scale), float(T * dur_scale)


def nwave_waveform(t, t_arrive, dP, T_N):
    """Linear N-wave: +dP at the leading shock (t_arrive), 0 at T_N/2, -dP at T_N."""
    p = np.zeros(len(t))
    mask = (t >= t_arrive) & (t < t_arrive + T_N)
    p[mask] = dP * (1.0 - 2.0 * (t[mask] - t_arrive) / T_N)
    return p


# ===========================================================================
# Muzzle blast: Hopkinson-Cranz scaling with the Kinney-Graham fits
# ===========================================================================
_kg_warned = False


def kinney_graham(Z):
    """Free-air burst fits (Kinney & Graham 1985); Z in m/kg^(1/3).
    Returns (peak overpressure / p_atm, positive-phase duration in s per kg^(1/3))."""
    Z = float(Z)
    ps = 808.0 * (1.0 + (Z / 4.5) ** 2) / np.sqrt(
        (1.0 + (Z / 0.048) ** 2) * (1.0 + (Z / 0.32) ** 2) * (1.0 + (Z / 1.35) ** 2))
    td_ms = 980.0 * (1.0 + (Z / 0.54) ** 10) / (
        (1.0 + (Z / 0.02) ** 3) * (1.0 + (Z / 0.74) ** 6) * np.sqrt(1.0 + (Z / 6.9) ** 2))
    return float(ps), float(td_ms * 1e-3)


def blast_params(r, w_kg, amp_scale=1.0, dur_scale=1.0, p_atm=P_ATM):
    """Peak overpressure (Pa) and positive-phase duration (s) of the muzzle blast at range r (m),
    for an equivalent charge w_kg (kg): Z = r / W^(1/3); dP = p_atm f(Z); t_pos = W^(1/3) g(Z).
    Warns once if Z exceeds the published range of the fits (KG_Z_MAX)."""
    global _kg_warned
    if r <= 0 or w_kg <= 0:
        raise ValueError("blast_params needs r > 0 and w_kg > 0")
    Z = r / w_kg ** (1.0 / 3.0)
    if Z > KG_Z_MAX and not _kg_warned:
        _kg_warned = True
        warnings.warn(f"muzzle blast: scaled distance Z = {Z:.0f} m/kg^(1/3) is beyond the published "
                      f"range of the Kinney-Graham fits (Z <= {KG_Z_MAX:.0f}); the blast is extrapolated "
                      "(the duration stops growing). Calibrate with muzzle_blast amp_scale/dur_scale.",
                      RuntimeWarning, stacklevel=2)
    ps, td = kinney_graham(Z)
    return float(ps * p_atm * amp_scale), float(td * w_kg ** (1.0 / 3.0) * dur_scale)


def blast_shape(r, mb_cfg):
    """(rise time in s, N-wave fraction) of the muzzle blast at range r (m) from [muzzle_blast]:
    rise = rise_time_s + rise_time_per_m_s * r (10-90 %, added on top of air absorption);
    N-wave fraction w = r / (r + nwave_half_range_m), 0 when nwave_half_range_m = 0."""
    rise = mb_cfg.get("rise_time_s", 0.0) + mb_cfg.get("rise_time_per_m_s", 0.0) * r
    h = mb_cfg.get("nwave_half_range_m", 0.0)
    return float(rise), (float(r / (r + h)) if h > 0 else 0.0)


def friedlander_waveform(t, t_arrive, dP, t_pos, t_rise=0.0, nwave_frac=0.0):
    """Muzzle-blast pulse for tau = t - t_arrive >= 0 (t uniformly sampled).

    Base: Friedlander pulse dP (1 - tau/t_pos) exp(-tau/t_pos) -- an instant front, a long
    shallow negative phase (minimum -0.135 dP).
    nwave_frac w (0..1): far from the source a weak blast evolves towards an N-wave (equal
    positive and negative phases). The pulse is (1 - w) Friedlander + w N, where N falls
    linearly from +dP to -dP over 2 t_pos. Both parts have their zero crossing at t_pos and
    zero net impulse, so the duration and the impulse balance are kept; the negative phase
    deepens (about -0.5 dP for w = 0.4).
    t_rise (s): 10-90 % rise time of the front, made by a causal raised-cosine smoothing of
    length 2.07 t_rise (unit area: impulse kept; the arrival time is the start of the rise).
    The same smoothing rounds the N part's rear shock. Real blasts are not instant: at 88 m
    the Cipatat blasts rise in about 0.13 ms, at 300 m in about 0.35-0.7 ms.
    Returns the pulse; its actual peak is blast_peak_factor(...) x dP."""
    p = np.zeros(len(t))
    mask = t >= t_arrive
    x = (t[mask] - t_arrive) / t_pos
    f = (1.0 - x) * np.exp(-x)
    if nwave_frac > 0:
        f = (1.0 - nwave_frac) * f + nwave_frac * np.where(x < 2.0, 1.0 - x, 0.0)
    p[mask] = dP * f
    if t_rise > 0 and len(t) > 1:
        dt = float(t[1] - t[0])
        n = max(1, int(round(2.07 * t_rise / dt)))
        if n > 1:
            k = 0.5 - 0.5 * np.cos(2 * np.pi * (np.arange(n) + 0.5) / n)
            p = np.convolve(p, k / k.sum())[:len(t)]
    return p


def blast_peak_factor(t_pos, t_rise=0.0, nwave_frac=0.0, fs=2.0e6):
    """Peak of friedlander_waveform() relative to dP (1.0 for an instant front)."""
    if t_rise <= 0:
        return 1.0
    t = np.arange(int((2.5 * t_pos + 4 * t_rise) * fs) + 2) / fs
    return float(friedlander_waveform(t, 0.0, 1.0, t_pos, t_rise, nwave_frac).max())


# ===========================================================================
# Atmospheric absorption (ISO 9613-1)
# ===========================================================================
DEFAULT_ATMOSPHERE = dict(temp_c=20.0, humidity_pct=50.0, pressure_kpa=101.325)


def atmospheric_absorption_coefficient(freq_hz, temp_c=20.0, humidity_pct=50.0, pressure_kpa=101.325):
    """ISO 9613-1 absorption coefficient (dB/m) for a pure tone at freq_hz."""
    if not 0.0 <= humidity_pct <= 100.0 or pressure_kpa <= 0 or temp_c <= -273.15:
        raise ValueError("invalid atmosphere (humidity 0-100 %, pressure > 0, temperature > -273.15 C)")
    T = temp_c + 273.15       # K
    T0 = 293.15               # reference temperature, 20 C
    T01 = 273.16              # triple-point temperature
    Pr = 101.325              # reference pressure, kPa
    Pa = pressure_kpa
    f = np.asarray(freq_hz, dtype=float)

    psat_over_pr = 10 ** (-6.8346 * (T01 / T) ** 1.261 + 4.6151)
    h = humidity_pct * psat_over_pr * (Pr / Pa)        # molar concentration of water vapour, %

    frO = (Pa / Pr) * (24 + 4.04e4 * h * (0.02 + h) / (0.391 + h))
    frN = (Pa / Pr) * (T / T0) ** (-0.5) * (9 + 280 * h * np.exp(-4.170 * ((T / T0) ** (-1.0 / 3.0) - 1)))

    term1 = 1.84e-11 * (Pr / Pa) * (T / T0) ** 0.5
    term2 = (T / T0) ** (-2.5) * (
        0.01275 * np.exp(-2239.1 / T) / (frO + f ** 2 / frO) +
        0.1068 * np.exp(-3352.0 / T) / (frN + f ** 2 / frN))
    return 8.686 * f ** 2 * (term1 + term2)            # dB/m


def atmospheric_attenuation_db(freq_hz, distance_m, temp_c=20.0, humidity_pct=50.0, pressure_kpa=101.325):
    return atmospheric_absorption_coefficient(freq_hz, temp_c, humidity_pct, pressure_kpa) * distance_m


def spectral_absorption(x, fs, distance_m, atmosphere):
    """Apply ISO 9613-1 absorption, |H(f)| = 10^(-alpha(f) d / 20), to one event signal.

    The filter is minimum-phase (folded cepstrum), so nothing appears before the geometric
    arrival time. atmosphere: dict with temp_c / humidity_pct / pressure_kpa (missing keys fall
    back to DEFAULT_ATMOSPHERE)."""
    x = np.asarray(x, dtype=float)
    n = len(x)
    nfft = 1 << int(np.ceil(np.log2(max(2 * n, 16))))
    f = np.fft.rfftfreq(nfft, 1.0 / fs)
    params = dict(DEFAULT_ATMOSPHERE)
    params.update(atmosphere)
    mag = 10.0 ** (-atmospheric_attenuation_db(f, distance_m, **params) / 20.0)
    logm = np.log(np.maximum(mag, 1e-30))
    full = np.concatenate([logm, logm[-2:0:-1]])
    cep = np.fft.ifft(full).real
    fold = np.zeros(nfft)
    fold[0] = cep[0]
    fold[1:nfft // 2] = 2.0 * cep[1:nfft // 2]
    fold[nfft // 2] = cep[nfft // 2]
    H = np.exp(np.fft.fft(fold))[: nfft // 2 + 1]
    return np.fft.irfft(np.fft.rfft(x, nfft) * H, nfft)[:n]


# ===========================================================================
# Noise and reverberation (Stage 2)
# ===========================================================================
def make_room_ir(rt60, fs, duration=None, seed=None):
    """Synthetic room impulse response: exponentially decaying Gaussian noise (-60 dB in
    amplitude after rt60) with ir[0] = 1. The diffuse tail carries about 9000 times the energy of
    the direct sample at rt60 = 1.25 s (direct-to-reverberant ratio about -40 dB)."""
    if rt60 <= 0:
        raise ValueError("rt60 must be > 0")
    rng = np.random.default_rng(seed)
    if duration is None:
        duration = rt60 * 1.2
    n = int(duration * fs)
    t = np.arange(n) / fs
    ir = 10 ** (-3.0 * t / rt60) * rng.standard_normal(n)
    ir[0] = 1.0
    return ir


def make_colored_noise(n, fs, slope, rms, seed=None):
    """Noise with power spectrum ~ f^slope and zero mean, scaled to the given rms (the rms before
    any later band-pass)."""
    rng = np.random.default_rng(seed)
    X = np.fft.rfft(rng.standard_normal(n))
    freqs = np.fft.rfftfreq(n, d=1 / fs)
    freqs[0] = freqs[1]
    X = X * (freqs ** (slope / 2.0))
    X[0] = 0.0
    colored = np.fft.irfft(X, n=n)
    return colored / (np.sqrt(np.mean(colored ** 2)) + 1e-12) * rms


# ===========================================================================
# Microphone, analog chain, ADC (Stage 3)
# ===========================================================================
def mic_bandpass(x, fs, lo, hi, order=4):
    """Band-pass microphone response, zero-phase (sosfiltfilt): the magnitude response is squared
    and there is no delay."""
    hi_eff = min(hi, fs / 2 * 0.99)
    if not 0 < lo < hi_eff:
        raise ValueError(f"mic_bandpass needs 0 < lo < hi (got lo={lo}, hi={hi_eff} at fs={fs})")
    sos = butter(order, [lo, hi_eff], btype="band", fs=fs, output="sos")
    return sosfiltfilt(sos, x)


def quantize(x, bits, full_scale=1.0):
    """Round to a signed `bits`-bit grid spanning +-full_scale and clip to the code range
    (step full_scale / 2^(bits-1), largest code 2^(bits-1) - 1)."""
    levels = 2 ** (bits - 1)
    code = np.clip(np.round(np.asarray(x, dtype=float) / full_scale * levels), -levels, levels - 1)
    return code / levels * full_scale


def dbv_per_pa_to_v_per_pa(dbv_per_pa):
    """Convert a mic sensitivity in dBV/Pa (datasheet convention, e.g. -38 dBV/Pa) to V/Pa."""
    return 10 ** (dbv_per_pa / 20.0)


def gain_chain_scale(mic_sensitivity_v_per_pa, preamp_gain_db, adc_vref_peak_v):
    """Pa -> normalized code scale: mic sensitivity (V/Pa) x preamp gain / ADC peak input voltage
    that maps to code +-1.0."""
    return mic_sensitivity_v_per_pa * 10 ** (preamp_gain_db / 20.0) / adc_vref_peak_v


def fractional_delay(x, delay_samples):
    """Delay a signal by a (possibly non-integer) number of samples with an FFT-domain linear
    phase shift (exact for band-limited signals). The signal is zero-padded, so nothing wraps
    around; samples shifted past either end are discarded."""
    x = np.asarray(x, dtype=float)
    n = len(x)
    pad = int(np.ceil(abs(delay_samples))) + 256
    nfft = next_fast_len(n + 2 * pad)
    xp = np.zeros(nfft)
    xp[pad:pad + n] = x
    freqs = np.fft.rfftfreq(nfft)
    y = np.fft.irfft(np.fft.rfft(xp) * np.exp(-2j * np.pi * freqs * delay_samples), n=nfft)
    return y[pad:pad + n]
