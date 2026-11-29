#!/usr/bin/env python3
"""
util_cipatat_names.py
=====================
File names of the Cipatat recordings (sound/Cipatat_ori, Cipatat_clean, Cipatat_synth).

The recordings were renamed in Nov 2026 from shot-NN_* to rec-<weapon>_* (weapon + counter
in shot order, see sound/Cipatat_ori/metadata.md). The scripts keep the reference shot
number ("01" ... "17", "06a") as the internal key; these helpers turn it into the file prefix.

    rec_name("01")       -> "rec-m16"
    rec_name("06a")      -> "rec-steyr-2"
    shot_id("rec-ak47-2") -> "15"     (also accepts "15", "shot-15")
"""

REC = {
    "01": "rec-m16",         "02": "rec-ak47",        "03": "rec-dragunov",   "04": "rec-minimi",
    "05": "rec-ax338",       "06": "rec-steyr",       "06a": "rec-steyr-2",   "07": "rec-cannon",
    "08": "rec-cannon-2",    "09": "rec-cannon-3",    "10": "rec-tp-t-gdots", "11": "rec-cannon-4",
    "12": "rec-cannon-5",    "13": "rec-rpg7",        "14": "rec-cannon-6",   "15": "rec-ak47-2",
    "16": "rec-m16-2",       "17": "rec-ak47-3",
}
SHOT = {v: k for k, v in REC.items()}


def shot_id(s):
    """Reference shot number of a shot number, an old shot-NN name or a rec-<weapon> name."""
    s = str(s)
    if s in SHOT:
        return SHOT[s]
    if s.startswith("shot-"):
        s = s[5:]
    if s in REC:
        return s
    if len(s) == 1 and s.isdigit():
        return "0" + s
    raise KeyError(f"unknown Cipatat recording: {s}")


def rec_name(s):
    """File prefix (rec-<weapon>) of a shot number or name."""
    return REC[shot_id(s)]
