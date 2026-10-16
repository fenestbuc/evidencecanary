# Test classification

- `test/unit/EvidenceMath.t.sol` — drafted pure Solidity math vectors / fuzz, **not executed in EVM**.
- `test/unit/Controller.t.sol` — drafted mocked-vault controller state tests, **not executed in EVM**.
- `test/integration/FirstHook.t.sol` — drafted v4-template-fixture PoolManager hook callback test, **not executed in EVM**; requires official template `test/utils/`.

Do **not** count these as passing onchain tests until real `forge test` logs and a successful CI job link are recorded. `tools/reference_vectors.py` and `tools/simulate_evidence.py` are separate, independently executed **Python-only** checks.
