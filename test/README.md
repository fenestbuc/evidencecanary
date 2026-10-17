# Tests

| Directory | What | Runs against |
| --- | --- | --- |
| `unit/` | EvidenceMath (incl. fuzz), generated Python reference vectors, controller state machine, StrategyID | Pure / mocked vault NAV |
| `integration/` | Vault v2 lifecycle, FirstHook | Real v4 PoolManager + PositionManager (template `BaseTest`) |
| `invariant/` | Controller (65k calls/property) and vault (INV-1/3/5/6/9) campaigns | Mocked NAV / real PoolManager |
| `adversarial/` | Spec §35 attacks | Real PoolManager |
| `e2e/` | Full evidence lifecycle with ledger output | Real PoolManager, scripted flow, mock oracle |
| `course/` | Gate E range limit-order hook | Real PoolManager |

`forge test` runs everything; `FOUNDRY_PROFILE=ci forge test` uses deeper fuzz/invariant settings (as in CI).
All valuation uses `MockValuationOracle`; no result here is evidence of real-market LP alpha.
