# EvidenceCanary

**Evidence-gated capital for Uniswap v4 liquidity managers.** Uniswap Hook Incubator, Cohort 11 (UHI11).
Theme: Active Management & Curation / Curated Liquidity.

An allocator cannot infer durable liquidity-management skill from short-term APY. EvidenceCanary makes every
manager strategy earn its capital ceiling with **prospective, benchmark-relative evidence**:

1. A new strategy starts with a small **canary** treatment sleeve (0.5% of vault NAV; all experiments share a 5% budget).
2. Each fixed, non-overlapping **epoch** compares the treatment's full NAV with a **matched hold-control**: the same
   starting token inventory, physically held by the vault, valued at the same oracle snapshot.
3. The bounded benchmark-relative alpha feeds an onchain **anytime-valid e-process** (E⁺ for skill, E⁻ for decay).
4. E⁺ ≥ 20 / 100 / 500 / 2500 queues the 25 / 50 / 75 / 100% capital ceiling, one tier at a time, behind a
   **challenge delay**. E⁻ ≥ 20 steps rights down **immediately**, and anyone can then force-deallocate production.
5. Evidence belongs to an immutable **StrategyID** (manager, pool, module code hash, benchmark, risk envelope, version).
   A material change starts over at CANARY.
6. A single Uniswap v4 hook callback, **`beforeAddLiquidity`**, ensures vault-owned liquidity enters the pool only
   through an authorised, one-shot grant for the right strategy, sleeve and salt. Ordinary LPs are never gated, and
   removals are never hooked.

> **Status: research prototype for UHI11. Not audited. Not for real funds.** Valuation in tests and demos uses
> `MockValuationOracle` (owner-set prices). Demo market flow is scripted. Nothing here is evidence of real-world LP alpha.

## Quick start

```bash
git clone --recurse-submodules https://github.com/fenestbuc/evidencecanary.git
cd evidencecanary
forge build
forge test                                                   # 93 tests: unit, vectors, fuzz, invariant, adversarial, e2e
forge test --match-contract EvidenceLifecycleTest -vv        # prints the end-to-end evidence ledger
python3 analysis/reference_vectors.py                        # regenerates the independent EvidenceMath vectors
python3 analysis/null_calibration.py                         # Monte Carlo false-graduation check
```

Toolchain: Foundry **v1.7.1**, solc **0.8.30** (`via_ir`, optimizer 200 runs), Python 3.10+ (stdlib only).
Based on [Uniswap/v4-template](https://github.com/Uniswap/v4-template) @ `1fbf955` (uniswap-hooks v1.1.0, forge-std v1.10.0).

## Repository map

| Path | What |
| --- | --- |
| `src/EvidenceController.sol` | StrategyID registry, e-process state, tiers, challenge-delayed promotion, immediate step-down, capital books |
| `src/EvidenceVault.sol` | Custody, treatment/production sleeves, matched control, PoolManager `unlock` settlement, epochs, de-risking |
| `src/EvidenceHook.sol` | `beforeAddLiquidity` gate for vault-owned additions |
| `src/libraries/EvidenceMath.sol` | Bounded alpha normalisation and fixed-point e-process |
| `src/libraries/SleeveMath.sol` | Position principal at the oracle-implied price |
| `src/strategies/RangeStrategy.sol` | Two deterministic demo managers: Narrow (A) and Patient (B) |
| `src/FirstHook.sol` | Course warm-up hook (Gate B) |
| `src/course/RangeLimitOrderHook.sol` | Week-2 limit-order / liquidity-operator exercise (Gate E) |
| `test/` | `unit/`, `integration/`, `invariant/`, `adversarial/`, `e2e/`, `course/` |
| `analysis/` | Independent Python reference vectors and null-calibration Monte Carlo |
| `script/` | FirstHook deploy, full-system deploy, live epoch settlement |
| `docs/` | Architecture, methodology, threat model, deployment, demo script, evidence ledger |

## Partner integrations

No partner integrations. EvidenceCanary uses only Uniswap v4 core and periphery (via `Uniswap/v4-template`) and
OpenZeppelin `uniswap-hooks` `BaseHook`. `src/course/RangeLimitOrderHook.sol` credits OpenZeppelin's
`LimitOrderHook` as reference.

## Documentation

- [Architecture](docs/ARCHITECTURE.md): contracts, state machines, epoch accounting, v4 integration
- [Methodology and economics](docs/METHODOLOGY.md): the e-process, calibration, what the evidence does and doesn't mean
- [Threat model](docs/THREAT_MODEL.md): attacks, mitigations, residual risks, static-analysis triage
- [Deployment](docs/DEPLOYMENT.md): local rehearsal and testnet runbook
- [Demo script](docs/DEMO_SCRIPT.md): 3-minute Demo Day walkthrough
- [Evidence ledger](docs/EVIDENCE_LEDGER.md): what is verified, with commits, commands and receipts
- [Course exercise](docs/course-exercise.md): Gate E limit-order hook

## License

MIT
