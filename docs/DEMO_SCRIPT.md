# Demo Day script (3 minutes)

Live command: `forge test --match-contract EvidenceLifecycleTest -vv` (≈1 s; ledger reference in
`docs/demo/e2e-evidence-ledger.txt`). Optional second screen: Sepolia explorer page for the deployed hook.

| Time | Say | Show |
| --- | --- | --- |
| 0:00–0:30 **Problem** | "Curated liquidity scales managers on APY or a short track record. Our research found a manager that wins 4 epochs out of 5 can still fail right after it's trusted. And if a manager picks its own benchmark or which epochs count, false 'skill' reaches 100%." | Methodology table: selective reporting → 100% |
| 0:30–1:00 **Mechanism** | "Every strategy version starts with canary capital, half a percent of the vault. Each fixed epoch, the vault holds the same starting inventory untouched as a control. Evidence is treatment NAV minus control NAV at one oracle snapshot, one observation per epoch, and anyone can settle it." | Architecture diagram: sleeves + control |
| 1:00–1:40 **Evidence** | "Same market for both managers. The narrow manager beats its control. E⁺ climbs 1.8, 2.9, 4.6 … and crosses 20 at epoch 7, so 25% is *queued*, not granted. The patient manager is at 1.7. Under no skill, the chance of ever crossing 20 is at most 5%; we measure 3.6–4.5%." | Ledger, Phase 1 |
| 1:40–2:10 **Hook enforcement** | "The allocator tries to add production liquidity now. It reverts. After the challenge delay anyone can finalise, the same addition succeeds, and the v4 hook only accepts it at the strategy's salt with a one-shot grant. Ordinary LPs never touch our checks." | Test asserts: `LimitExceeded` → success; production position at treatment range |
| 2:10–2:40 **Deterioration** | "Now a whipsaw market. Re-centring a narrow range buys high and sells low against holding. E⁻ goes 1.6, 2.9, 5.3, 9.8, 18.1, then crosses 20, and in that same settlement the right drops to canary. Any keeper can pull production out. Nobody can block exits." | Ledger, Phase 2 + `forceDeallocate` |
| 2:40–3:00 **Thesis** | "EvidenceCanary isn't another liquidity manager. It's trial-and-capital infrastructure: many managers can compete for Uniswap liquidity without asking LPs to trust APY first. Mock oracle and scripted flow in this demo; valuation and wash-flow are our stated residual risks." | README status box |

## Likely judge questions

1. **Why not just use APY or Sharpe?** Those are point estimates that can be checked at any time and gamed by
   picking the window. The e-process stays valid however often you look, as long as the observations are non-selective.
2. **What stops a manager wash-trading fees?** Per-epoch evidence is capped at ±30pp, the attacker pays real tokens
   (`testDonationCostsMoreThanItBuys`), and deep-pool eligibility raises the cost. It's a residual risk; we don't
   claim it's impossible.
3. **Why only `beforeAddLiquidity`?** Least privilege. No swap or fee logic, no return deltas, and removals are
   never hooked, so exits can't be blocked.
4. **What's the oracle?** A mock in the demo. Production needs a close-window external or TWAP price. Positions are
   valued at the oracle price, never spot, so last-block spot pushes don't move evidence.
5. **Can a manager change strategy and keep its reputation?** No. The module code hash, envelope, benchmark and
   version are in the StrategyID, so a change starts over at canary.
6. **What did testing find?** The invariant campaign found two real capital-ceiling bugs (promotion after a NAV drop;
   treatment bookings ignoring production). Both are fixed with regression tests.
