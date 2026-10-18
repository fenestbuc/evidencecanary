# Methodology and economics

## The question EvidenceCanary answers

Not "is this manager profitable?" but **"how much capital has this exact strategy version earned the right to
manage, given what we have observed so far, without letting it choose what we observe?"**

## Observation

For strategy *s* in fixed epoch *t*:

- `NAV_T` is the treatment's cash, principal and realised fees at the epoch-end oracle snapshot.
- `NAV_C` is the epoch-start treatment inventory, held untouched, valued at the same snapshot.
- `α_t = (NAV_T − NAV_C) / NAV_start`: benchmark-relative return, net of fees earned, swap costs, price impact and
  inventory drift.
- `x_t = clamp(α_t, ±0.30) / 0.30 ∈ [−1, 1]`.

The control is a *hold of the same inventory*. It fixes market beta at the epoch start and cannot be chosen after
the outcome (Round-5 Attack 1).

## E-process

Three betting fractions λ ∈ {0.70, 0.85, 0.95}, each wealth starting at 1:

```
W⁺_i ← W⁺_i · (1 + λ_i · x_t)        W⁻_i ← W⁻_i · (1 − λ_i · x_t)
E⁺ = mean(W⁺_i)                       E⁻ = mean(W⁻_i)
```

If conditionally `E[x_t | past] ≤ 0` (no skill), each `W⁺_i` is a nonnegative supermartingale, and so is their
mean. Ville's inequality then gives `P(sup_t E⁺_t ≥ c) ≤ 1/c`: at most a 5% chance of *ever* reaching the first
promotion threshold (c = 20), however often it is checked. The guarantee needs:

1. bounded observations (enforced: `x ∈ [−1, 1]`, INV-13);
2. non-selective observations (enforced: fixed epochs, permissionless settlement, `epochId == settled + 1`);
3. honest valuation (assumed: the oracle is an external dependency).

E⁻ resets after each tier change, so negative monitoring guarantees are **per stage**, not one lifetime error rate.

## Verified numbers

**Fixed-point fidelity** (`analysis/reference_vectors.py`, test `EvidenceVectorsTest`): Solidity matches an
independent integer emulation **bit for bit** on 7 sequences (122 steps). Worst relative error against exact rational
arithmetic is **2.2 × 10⁻¹⁶**.

**Epochs to each threshold at maximal evidence (x = +1 every epoch):** E⁺ ≥ 20 after **5**, ≥ 100 after **8**,
≥ 500 after **11**, ≥ 2500 after **13**. Promotion is still one tier per challenge window.

**Null calibration** (`analysis/null_calibration.py`, 20,000 paths × 60 epochs; output in
`analysis/null_calibration.out`):

| Null stream | P(E⁺ ever ≥ 20) | ≥ 100 | ≥ 500 | ≥ 2500 |
| --- | --- | --- | --- | --- |
| ±1 coin, mean 0 | 4.46% | 0.87% | 0.13% | 0.04% |
| Uniform[−1, 1], mean 0 | 3.63% | 0.73% | 0.10% | 0.03% |
| Uniform[−1, 0.9], mean < 0 | 1.26% | 0.11% | 0.02% | 0.00% |
| **Selective reporting** (drop losing epochs) | **100%** | | | |

All null rows sit inside the 5% Ville bound, consistent with the Round-4 figure of 3.3%. The last row shows why the
protocol, not the manager, must define which epochs exist.

## What the end-to-end demo shows (and does not)

`test/e2e/EvidenceLifecycle.t.sol` (ledger in `docs/demo/e2e-evidence-ledger.txt`):

- **Phase 1:** identical scripted two-way flow. Manager A (narrow, ±400 ticks) earns fees much faster than its
  hold-control and reaches E⁺ = 20.75 at epoch 7 → TIER_25 queued. Manager B (patient, ±4000 ticks) reaches only
  E⁺ ≈ 1.7. Same market, different trust earned.
- **Phase 2:** a whipsaw market (alternating ±60% moves). Re-centring a narrow range buys high and sells low relative
  to holding, so E⁻ reaches 18.1 after 5 epochs and crosses 20 in the next settlement. A drops to CANARY in that
  settlement, and a keeper force-deallocates production.

The flow is **synthetic** and the oracle is a **mock that tracks pool spot**. The demo shows the mechanism's
behaviour, not that narrow ranges are good or bad, and not that any real manager has alpha.

## Parameter provenance and open conflicts

| Parameter | Implemented | Source | Note |
| --- | --- | --- | --- |
| λ | 0.70 / 0.85 / 0.95 | Spec §23 | |
| Alpha bound | ±30pp | Spec §22 | |
| Promotion thresholds | 20 / 100 / 500 / 2500 | Spec §11 | |
| Step-down thresholds | E⁻ ≥ 20 one tier; ≥ 100 → CANARY | Spec §26 | Round 4 used 5 / 20. **Resolved 18 Oct 2026: frozen spec kept.** Decision below |
| Canary sleeve | 0.5% NAV | Spec §12 | Round 4 used 1%. **Resolved 18 Oct 2026: frozen spec kept.** Decision below |
| Experiment budget | 5% NAV (treatment + control) | Spec §12 | |
| Max active strategies | 4 | Spec §12 | |
| Challenge delay | constructor parameter (tests: 1 day; demo deploy: 30 min) | Spec §25 | No value in the spec |
| Epoch length | constructor parameter (tests: 1 h; demo deploy: 10 min) | Spec §13: 24 h research default | Demo config compiled separately, as the spec allows |
| Oracle max age / deviation | 30 min / 100 ticks (tests) | Spec §21 asks for staleness and deviation checks | Tunable |

### Decision record: Round 4 vs frozen spec (18 Oct 2026)

Both conflicts are resolved in favour of the frozen implementation spec (v0.1):

- **Precedence.** The spec was frozen after the Round-5 red team and is named the design authority in the handoff.
  Round 4's values were exploratory inputs to it.
- **Step-down at E⁻ ≥ 20 / ≥ 100 rather than 5 / 20.** Under the null, E⁻ ≥ 5 is crossed far more often than E⁻ ≥ 20
  (Ville bound 20% vs 5%), so a 5-threshold would demote honest managers on noise. Demotion is immediate and
  forces de-allocation, so its false-alarm rate matters as much as promotion's. The cost is slower revocation
  (Round 5: median ~17 epochs to E⁻ ≥ 20 after a strategy turns bad), mitigated by version-bound identity,
  guardian pause, and the finalisation re-check that blocks promotion during adverse runs.
- **Canary at 0.5% rather than 1% of NAV.** It halves the capital an unproven strategy controls, and therefore the
  depositor capital exposed to wash-flow evidence buying (Round-5 Attack 8). The aggregate 5% experiment budget
  is unchanged.

No code change was needed: the contracts already implement the spec values (`EvidenceController`
`CANARY_TREATMENT_BPS = 50`, step-down at `20 * WAD` / `100 * WAD`).

