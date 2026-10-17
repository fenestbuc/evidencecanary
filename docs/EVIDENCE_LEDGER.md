# Evidence ledger

Format from the handoff: milestone | commit | test command | CI | explorer / chain | demo asset | result | verified | open risk.
**An empty evidence field means NOT DONE.** Repo: `github.com/fenestbuc/evidencecanary` (private).

CI reference run for everything below: [run 38990446934](https://github.com/fenestbuc/evidencecanary/actions/runs/38990446934)
on `07e408a`. All three jobs succeeded: *Foundry Project* (fmt, build + sizes, 93 tests under the `ci` profile),
*Slither* (no high findings), *Python reference vectors are current*.

| Gate | Milestone | Commit | Command | CI | Chain / explorer | Demo asset | Result | Verified | Open risk |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| A | Recovered source builds on pinned v4-template; CI green; static checks | `2f63080` (import), `bc4d18e` (EIP-170 fix), `07e408a` | `forge build --sizes && forge test`; Slither job | 38990446934 ✅ | n/a | n/a | Archive sha256 `91e86d09…31af815` restored unaltered in `2f63080` | 2026-10-17 | The original 13-Oct repo was never located, so hashes could not be compared with it |
| B | FirstHook: mined `beforeAddLiquidity` address, real PoolManager test, deploy script | `c286c3e` | `forge test --match-path test/integration/FirstHook.t.sol`; `script/DeployFirstHook.s.sol` | ✅ | **Local anvil only** (31337): 16/16 receipts, hook bits `0x0800` | n/a | Hook invoked by the PoolManager on liquidity add | 2026-10-17 | **Testnet deploy NOT DONE: needs owner signer and testnet ETH** |
| C | Evidence math + controller: vectors, fuzz, invariants, StrategyID, delay, step-down | `2ca7ffd`, `10f0668`, `c286c3e` | `forge test --match-path 'test/unit/*'`, `--match-contract ControllerInvariantTest`; `python3 analysis/*.py` | ✅ | n/a | `analysis/null_calibration.out` | Bit-exact vectors (≤2.2e-16 rel. error vs exact); null false-graduation 3.6–4.5% (≤5% bound); 2 ceiling bugs found and fixed | 2026-10-17 | Calibration is synthetic, not real-market |
| D | Vault + real v4 integration: salts, unlock settlement, conservation, gates, oracle rules | `4349fcb`, `14d9c3c` | `--match-path test/integration/Vault.t.sol`, `--match-contract VaultInvariantTest`, `AdversarialTest` | ✅ | n/a | n/a | 18 integration + 5 invariant + 10 adversarial tests on a real PoolManager | 2026-10-17 | Mock oracle only |
| E | Week-2 limit-order / liquidity-operator exercise + implication | `359b67b` | `forge test --match-path 'test/course/*'` | ✅ | n/a | `docs/course-exercise.md` | 11 tests incl. fuzz; implication documented | 2026-10-17 | Educational, unaudited; gas grows with ticks crossed |
| F | Epoch lifecycle: fixed grid, matched control, settle-and-roll, stale/oracle failure, one atom per epoch | `4349fcb`, `14d9c3c` | Vault + invariant suites | ✅ | Local anvil: live `settleAndRoll` OK | n/a | Delayed settlement records every epoch; actions frozen after end | 2026-10-17 | Liveness depends on the close snapshot |
| G | End-to-end: two strategies, delayed graduation, rejected early adds, LP unaffected, step-down, permissionless unwind | `14d9c3c` | `forge test --match-contract EvidenceLifecycleTest -vv` | ✅ | n/a | `docs/demo/e2e-evidence-ledger.txt` | A: E⁺ 20.75 at epoch 7 → TIER_25; B: E⁺ 1.7; whipsaw → E⁻ crosses 20 → CANARY → keeper force-deallocates | 2026-10-17 | Scripted flow; **video recording NOT DONE (owner)** |
| H | Release quality: README, architecture, threat model, methodology, scripts, CI | `07e408a` | as above | ✅ | **Verified testnet contracts NOT DONE** | docs/ | Docs complete; repo private by owner choice | 2026-10-17 | Testnet receipts and screenshots pending |
| I | Programme administration: lock-in, final submission, Demo Day rehearsal | none | none | none | none | `docs/DEMO_SCRIPT.md` | **NOT DONE.** No UHI11 lock-in or submission form found in email or Notion; Discord not readable by Claude | none | Owner must find the form in Discord/LMS, approve and submit |

## Pending owner actions (cannot be done without the owner)

1. **Testnet deploy (Gates B and H):** run `docs/DEPLOYMENT.md §2` with your own keystore account and testnet ETH,
   then paste addresses and transaction hashes here.
2. **Demo video (Gate G):** record `forge test --match-contract EvidenceLifecycleTest -vv` plus the explorer pages,
   following `docs/DEMO_SCRIPT.md`.
3. **Lock-in / submission (Gate I):** locate the official UHI11 form (Discord `#announcements` or the LMS), check
   its fields against `docs/SUBMISSION.md`, and submit.
4. **Reply to Atrium (Regina, 7 Oct check-in):** draft text in `docs/SUBMISSION.md`; send it yourself to team@atrium.academy.
