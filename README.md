# EvidenceCanary

Uniswap v4 hook project for the Uniswap Hook Incubator, Cohort 11 (theme: Active Management & Curation).

A vault raises a liquidity manager's capital ceiling only after the manager accumulates prospective,
benchmark-relative evidence against a matched passive control, using a bounded anytime-valid e-process
over fixed epochs. Promotions are challenge-delayed; negative evidence steps the ceiling down immediately.
The hook (`beforeAddLiquidity` only) enforces that vault-owned sleeve additions are authorized; ordinary
LPs and exits are unaffected.

> **Status: work in progress.** Not audited, not deployed. `MockValuationOracle` is for tests only.
> Statistical results to date are synthetic and are not evidence of live-market LP alpha.

## Build and test

```bash
git clone --recurse-submodules <repo-url>
forge build
forge test -vvv
```

Toolchain: Foundry v1.7.1, solc 0.8.30. Based on [Uniswap/v4-template](https://github.com/Uniswap/v4-template) @ `1fbf955`.

## Layout

| Path | Purpose |
| --- | --- |
| `src/EvidenceController.sol` | Strategy identities, epochs, e-process wealth, tier ceilings |
| `src/EvidenceVault.sol` | Depositor funds, treatment/control sleeves, PoolManager unlock settlement |
| `src/EvidenceHook.sol` | `beforeAddLiquidity` authorization gate |
| `src/libraries/EvidenceMath.sol` | Fixed-point e-process updates |
| `src/FirstHook.sol` | Course warm-up hook |
| `test/unit`, `test/integration` | Unit/fuzz tests; integration tests against a real v4 PoolManager |
