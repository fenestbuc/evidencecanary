# Threat model

Scope: the contracts in `src/` excluding `src/course/`. **Not audited.** This is a hackathon research prototype.

## Trust assumptions

| Actor | Trusted for | Not trusted for |
| --- | --- | --- |
| Owner (allocator) | Registering strategies and modules, seeding, sizing canaries and production, setting vault/hook/pool once | Nothing evidence-related: owner cannot write evidence, skip epochs or raise tiers |
| Guardian | Cancelling pending increases, pausing (both risk-reducing) | Raising anything |
| Valuation oracle | Honest close-window prices | **Explicit residual risk**: the repo ships only a mock |
| Manager | Nothing | Chooses nothing but *when* to call its own module, within envelope and action caps |
| Keeper / anyone | Nothing | Can only settle, finalise after the delay, force-deallocate when required, unwind stopped experiments |

## Round-5 attacks: implementation status

| # | Attack | Mitigation in code | Test |
| --- | --- | --- | --- |
| 1 | Benchmark cherry-picking | Control = treatment start inventory, earmarked automatically; benchmark id in StrategyID | `Vault.t.sol: testCanaryCreatesRealPositionAndMatchedControl`, `testSettlementIsPermissionlessOncePerEpochAndRolls` |
| 2 | Selective reporting | Fixed grid epochs, permissionless settlement, `epochId == settled + 1` | `testDelayedSettlementCannotSkipEpochs`, `invariant_oneAtomPerEpoch`, `invariant_epochsSequential`; Monte Carlo shows 100% false graduation without this |
| 3 | Evidence splitting | One atom per epoch regardless of actions; actions capped per epoch | `testActionSpamCappedAndCreatesNoEvidence`, `testRebalanceFollowsModuleAndCountsActions` |
| 4 | Strategy mutation | StrategyID binds module code hash, envelope, benchmark, version; envelope hash re-checked at activation | `testStrategyIdBindsEveryMaterialField`, `testModuleSwapCreatesFreshIdentity`, `testEnvelopeHashMismatchRejected` |
| 5 | Sybil / whitewashing | Max 4 active strategies; 5% aggregate budget; per-canary 0.5% cap | `testSybilSwarmBoundedBySlotsAndBudget`, `testCanaryAboveCapRejected`, `testCannotWhitewashBeyondFourSlots` |
| 6 | Test-vs-production divergence | One module instruction applied to both sleeves; production added only at treatment range | `EvidenceLifecycle: "mirrored execution"` asserts |
| 7 | Evidence oracle fabrication | Real v4 positions + physical control; only terminal valuation is external | Integration and e2e on a real PoolManager |
| 8 | Wash-volume subsidy | Evidence bounded per epoch; donation/wash flow costs the attacker real tokens | `testDonationCostsMoreThanItBuys`. **Residual risk: material** (see below) |
| 9 | Epoch-boundary price manipulation | Close at `oracle.at(end)`; principal decomposed at oracle price, not spot; additions blocked if spot deviates from oracle | `testSpotDeviationBlocksAdditions`, `testStaleOracleBlocksAdditions` |
| 10 | Malicious cap increase | Challenge delay; finalisation re-checks E⁺; guardian cancel; decreases immediate | `testEvidenceQueuesButDoesNotImmediatelyRaiseCap`, `testAdverseEvidenceDuringChallengeBlocksPromotion`, `testNegativeWinsOverPendingInSameEpoch` |

## Spec §34 invariants

| INV | Where checked |
| --- | --- |
| 1 Capital ceiling | `ControllerInvariant.invariant_capitalCeiling` (65k calls), `VaultInvariant.invariant_capitalCeiling` |
| 2 Experiment budget | `reserveTreatment` check; `invariant_aggregateBook`; `testSybilSwarmBoundedBySlotsAndBudget` |
| 3 Reserve conservation | `VaultInvariant.invariant_reserveConservation`; per-test `_assertConservation` |
| 4 PoolManager settlement | Every successful unlock (PoolManager reverts on unsettled deltas); vault invariant runs |
| 5 Exit safety | `VaultInvariant.invariant_exitAlwaysPossible` (snapshot → unwind → assert → revert) |
| 6 One evidence atom | `invariant_oneAtomPerEpoch`, `invariant_epochsSequential`, `testDuplicateEpochRejected` |
| 7 No action omission | `testManagerFrozenAfterEpochEndUntilSettled` |
| 8 Version isolation | Handler ghost check in `ControllerInvariant`; `testTwoStrategiesHaveIsolatedSleeves` |
| 9 Salt binding | `VaultInvariant.invariant_saltBinding`; `testImpersonatedHookDataIsJustAnOrdinaryLp` |
| 10 External LP neutrality | `testOrdinaryLpRemainsPermissionless`; e2e adds a 90k-liquidity LP mid-run |
| 11 Positive change delay | Handler ghost check on every `finalize` |
| 12 Negative immediacy | Handler ghost check: E⁻ never left ≥ 20 after a settlement |
| 13 Evidence boundedness | `EvidenceMath.update` reverts outside [−1, 1]; `testFuzzNormalizeBounded` |
| 14 Oracle consistency | Structural: one `close` snapshot is used for both NAVs in `settleAndRoll` |

## Bugs found and fixed by this test campaign

1. **Promotion could lower the ceiling below entrusted capital** after a NAV drawdown (`finalizeTierIncrease`
   re-checkpointed from current NAV). Fixed in `10f0668`; regression `testPromotionAfterNavDropNeverBreachesCeiling`.
2. **Treatment bookings ignored production** in the ceiling check. Fixed in `c286c3e`; regression
   `testTreatmentBookingCountsProductionAgainstCeiling`.
3. **`EvidenceVault` exceeded EIP-170** (template left the optimizer off). Fixed in `bc4d18e`.

The CI invariant profile (random seeds, deeper runs) found bugs 1 and 2.

## Residual risks (do not overclaim)

- **Valuation oracle.** Only a mock exists. A production deployment needs a robust external or TWAP close-window
  source with staleness and deviation checks. Evidence is only as honest as the close price.
- **Wash-volume / flow subsidy.** A manager able to route material volume through its own narrow range can buy
  positive evidence at a cost. The live control, bounded per-epoch evidence and deep-pool eligibility raise that cost,
  but don't remove it.
- **Liveness.** Settlement needs `oracle.at(end)`. A missing snapshot freezes the strategy (no actions) but never blocks exit.
- **Guardian pause** stops settlement for that strategy (by design: risk-reducing). It is a governance trust point.
- **Exploration-slot DoS.** Four slots can be occupied by junk registrations; the owner registers, so this is an
  allocator-curation problem. A refundable admission bond is P1 in the spec.
- **Swap leg** executes in the target pool with an oracle-anchored price limit. In shallow pools rebalances may be
  partially filled, which counts against the manager.
- **`block.timestamp`** is compared at epoch (minutes or more) granularity; validator skew of seconds is immaterial.

## Static analysis

`forge lint` and Slither 0.11.3 (CI job `static-analysis`, fail-on-high). **No high-severity findings.** Mediums
excluded after triage:

| Detector | Verdict |
| --- | --- |
| `reentrancy-no-eth` (5, vault) | Accepted. All entry points are behind the vault's `guarded` lock; strategy modules are called via `view` (STATICCALL); the only intended re-entry is PoolManager → `unlockCallback`, which checks both caller and lock |
| `unused-return` (5) | Intentional. `feesAccrued` from `modifyLiquidity` is deliberately ignored (spec §19); `getSlot0` is partially destructured |
| `divide-before-multiply` | Intentional floor-to-tick-spacing in `RangeStrategy._floor` |
| `uninitialized-local` | False positive: Solidity zero-initialises memory arrays |

`forge lint` typecast notes: each cast is either range-checked before use, or uses `SafeCast` (alpha, swap amount,
accumulators), or is bounded by construction (wealth ≤ 1e30 < 2¹²⁸).
