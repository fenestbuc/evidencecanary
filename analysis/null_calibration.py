#!/usr/bin/env python3
"""Monte Carlo check of the e-process false-graduation rate (Gate C).

Under the null (conditional mean of bounded alpha x <= 0) the mixture E+ is a nonnegative supermartingale
starting at 1, so Ville's inequality bounds P(sup_t E+_t >= 20) <= 1/20 = 5%. This script estimates that
probability for several null streams and shows how selective reporting (dropping losing epochs) breaks it --
the reason EvidenceCanary uses fixed, permissionless, non-selective epochs.

Synthetic only: says nothing about real-world LP alpha.  Run: python3 analysis/null_calibration.py
"""
from __future__ import annotations

import random

LAMBDAS = (0.70, 0.85, 0.95)
THRESHOLDS = (20, 100, 500, 2500)


def crossed(xs, threshold):
    w = [1.0, 1.0, 1.0]
    for x in xs:
        w = [wi * (1 + lam * x) for wi, lam in zip(w, LAMBDAS)]
        if sum(w) / 3 >= threshold:
            return True
    return False


def rate(gen, threshold, paths, epochs, rng, selective=False):
    hits = 0
    for _ in range(paths):
        xs = [gen(rng) for _ in range(epochs)]
        if selective:
            xs = [x for x in xs if x > 0]
        hits += crossed(xs, threshold)
    return hits / paths


def main():
    rng = random.Random(11)
    paths, epochs = 20_000, 60
    streams = {
        "coin +/-1 (mean 0)": lambda r: 1.0 if r.random() < 0.5 else -1.0,
        "uniform[-1,1] (mean 0)": lambda r: r.uniform(-1, 1),
        "uniform[-1,0.9] (mean<0)": lambda r: r.uniform(-1, 0.9),
    }
    print(f"paths={paths} epochs={epochs}; Ville bound for E+>=20 is 5.00%")
    for name, gen in streams.items():
        cells = ", ".join(f"E>={t}: {100 * rate(gen, t, paths, epochs, rng):.3f}%" for t in THRESHOLDS)
        print(f"{name:26s} {cells}")
    sel = rate(streams["uniform[-1,1] (mean 0)"], 20, 5_000, epochs, rng, selective=True)
    print(f"selective reporting (drop losing epochs), uniform null: E>=20: {100 * sel:.2f}%")


if __name__ == "__main__":
    main()
