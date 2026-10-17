# Architecture

Design authority: *EvidenceCanary — UHI11 Implementation Specification v0.1* and the *Round 5 Protocol Red Team*.
This document describes what is **implemented** in this repository, and notes where it narrows or deviates from the spec.

## Contracts

```
             manager ──executeStrategy──┐            owner ──activateCanary / allocateProduction──┐
                                        ▼                                                         ▼
 IManagerStrategy (module) ◀─getAction── EvidenceVault ──unlock / modifyLiquidity / swap──▶ v4 PoolManager
                                        │   ▲   │                                               │
                     reserve/release/   │   │   │ canAddLiquidity (one-shot grant)               │ beforeAddLiquidity
                     recordEpoch        ▼   │   └──────────────────── EvidenceHook ◀─────────────┘
                                 EvidenceController ◀─ requireAddAuthorizedStrategy / requireExpectedSalt ─┘
                                        ▲
             keeper ──settleAndRoll / forceDeallocate / finalizeTierIncrease (permissionless)
```

| Contract | Responsibility | Trust |
| --- | --- | --- |
| `EvidenceController` | StrategyID registry; E⁺/E⁻ wealth; tiers; pending increases; immediate step-downs; treatment/production book capital; experiment budget | Authoritative capital-right state; only the vault may book or record |
| `EvidenceVault` | Custody; sleeves; matched control; PoolManager `unlockCallback`; fixed epochs; settlement; de-risking | Only contract that moves protocol capital |
| `EvidenceHook` | `beforeAddLiquidity` only: vault additions must match strategy, pool, salt and a live grant | Pool-level gate; ignores non-vault senders |
| `EvidenceMath` | Bounded alpha, three-λ e-process, wealth cap | Pure; bit-exact vs Python reference |
| `SleeveMath` | Oracle-implied sqrt price; position principal with Uniswap core rounding | Pure |
| `IManagerStrategy` | `getAction` (range plus a rebalance flag) and `riskEnvelope` | Code hash and envelope bound into StrategyID |
| `MockValuationOracle` | Owner-set snapshots | **Test/demo only** |

## Strategy identity

```
StrategyID = keccak256(chainid, manager, poolId, module.codehash, benchmarkPolicyId, riskEnvelopeHash, version)
```

The vault additionally requires `riskEnvelopeHash == keccak256(abi.encode(module.riskEnvelope()))` at activation, so
a strategy cannot register a safer envelope than its module enforces. Module parameters are immutables and therefore
part of the code hash. Changing any field means a new StrategyID that starts with E⁺ = E⁻ = 1 at CANARY.

## Sleeves, salts and the control

Each StrategyID has two v4 positions owned by the vault, separated by deterministic salts
(`keccak256(abi.encode(id, sleeve))`), plus a control basket:

- **Treatment**: canary capital that runs the manager's strategy and produces evidence.
- **Production**: capital entrusted after promotion. It always sits at the **same range** as the treatment, because
  every manager action is applied identically to both sleeves (Round-5 Attack 6).
- **Control**: at each epoch start the vault earmarks, from free reserve, exactly the treatment's inventory
  (cash + principal) and does nothing with it until the epoch ends.

Vault token accounting: `balance = free reserve + earmarked`, where `earmarked = Σ sleeve cash + Σ controls`.
This is invariant INV-3 and is fuzzed against a real PoolManager.

## Epoch lifecycle

```
activateCanary ─▶ EPOCH_OPEN ──(block.timestamp ≥ end)──▶ FROZEN ──settleAndRoll (anyone)──▶ EPOCH_OPEN (+1)
                     │  manager may executeStrategy                     │ one evidence atom recorded
                     │  (≤ maxActionsPerEpoch, spot≈oracle)             │ control := treatment end inventory
                     ▼                                                  ▼ (or STOPPED if retired/paused/unfundable)
```

- Epochs sit on a fixed grid: `end(n+1) = end(n) + epochLength`. Late settlement can't merge, skip or erase epochs;
  every missed epoch is still recorded.
- Manager actions are only allowed while `now < end`. After that the strategy is frozen until settlement.
- Settlement pokes both positions (fees become real cash), values treatment and control at the **same** close
  snapshot `oracle.at(end)`, computes `α = (NAV_T − NAV_C) / NAV_start`, clamps to ±30pp, normalises to x ∈ [−1, 1]
  and calls `controller.recordEpoch(id, epochId, x)`. The controller rejects any epoch other than `settled + 1`.

### Valuation at the oracle price (deviation from a naive design)

Position principal is decomposed at the **oracle-implied sqrt price**, not pool spot. The close-time NAV therefore
does not depend on where pool spot sits at settlement, and a last-block spot push cannot move measured evidence. The
control inventory is computed the same way, so treatment and control start NAVs are equal by construction.

## Manager action

`executeStrategy(id)` (manager only): module `getAction(id, (oracleTick, spacing, lower, upper))` → validate the
range against the envelope → for each sleeve: remove all, **swap toward the new range ratio** (price limit
`oracleTick ± maxDeviationTicks`), add the maximum liquidity from cash. Leftover inventory stays as idle sleeve cash.
Fees, swap costs and price impact all land in treatment NAV. Gas is not reimbursed and not scored (spec §18).

## Capital rights

- Canary: treatment ≤ 0.5% NAV per strategy, and `2 × Σ treatment ≤ 5% NAV` (treatment + matched control).
- `capWad` is an absolute checkpoint set at registration and at each promotion. A promotion **never lowers** it
  (fix found by the invariant campaign). Profits above the cap force no sale, but buy no new rights.
- `treatment + production + new ≤ capWad` for every booking (second fix found by the invariant campaign).
- Promotion: E⁺ crosses the next threshold → `pendingTier = active + 1`, `pendingActivation = now + challengeDelay`.
  Anyone can finalise after the delay **only if E⁺ is still at or above the threshold**. Guardian or owner can cancel.
- Step-down: E⁻ ≥ 20 → one tier down; E⁻ ≥ 100 → CANARY. Either applies in the same settlement transaction,
  cancels any pending increase, resets E⁻ and sets `needsSync` while production capital exists.
  `needsSync` blocks all additions; `forceDeallocate` is then permissionless.

## Exit safety

Removals are never hooked. `unwind(id)` (owner any time; anyone once stopped, paused or retired) and
`forceDeallocate` rely only on `controller.release*`, which cannot be blocked by evidence state. INV-5 (owner can
always fully exit) is fuzz-checked by snapshot → unwind → assert → revert.

## v4 integration notes

- All pool interactions run inside `PoolManager.unlock`. Per-operation deltas are netted and settled once
  (`sync` → `transfer` → `settle`, or `take`). The callback requires `msg.sender == poolManager` and the vault's own lock.
- Hook address bits must equal exactly `BEFORE_ADD_LIQUIDITY_FLAG` (`0x0800`). Scripts mine the address with `HookMiner`.
- `feesAccrued` is never used as a score (spec §19). Only realised tokens and principal count.

## Deviations from spec v0.1 (all within its intent)

| Spec | Implementation | Why |
| --- | --- | --- |
| `IValuationOracle.snapshot/quote0/quote1` | `latest()` / `at(timestamp)` returning wad prices | Same information, simpler; the snapshot id is still carried into events |
| `RiskEnvelope.allowIdleCash` | Omitted; idle cash is always allowed | No swap leg can fully deploy every inventory |
| `executeStrategy(id, actionData)` | `executeStrategy(id)` | The manager supplies nothing the module could be steered by; the module decides from oracle state |
| One global epoch start | Per-strategy grid from activation | Strategies activate at different times; the grid is still fixed |
| Control "need not be a Uniswap position" | Control held as vault tokens | As specified |
