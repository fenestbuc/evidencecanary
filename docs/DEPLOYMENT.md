# Deployment

All deployments use **demo tokens and a mock oracle**. Never deploy with real funds.

## 1. Local rehearsal (verified)

Each script expects a **fresh** anvil chain, because v4 artifacts are deployed at deterministic CREATE2 addresses.

```bash
anvil --port 8546
# Gate B: FirstHook at a mined beforeAddLiquidity address + pool + liquidity add
forge script script/DeployFirstHook.s.sol --rpc-url http://127.0.0.1:8546 --broadcast \
  --unlocked --sender 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
# (restart anvil) Full system with a 120 s epoch and 300 s challenge delay
EPOCH_SECONDS=120 CHALLENGE_SECONDS=300 forge script script/DeployEvidenceCanary.s.sol \
  --rpc-url http://127.0.0.1:8546 --broadcast --unlocked --sender 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
# after the epoch ends:
cast rpc evm_increaseTime 130 --rpc-url http://127.0.0.1:8546 && cast rpc evm_mine --rpc-url http://127.0.0.1:8546
VAULT=<vault> STRATEGY_ID=<id> forge script script/SettleEpoch.s.sol --rpc-url http://127.0.0.1:8546 \
  --broadcast --unlocked --sender 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
```

Rehearsal results (16–17 Oct 2026): FirstHook 16/16 receipts successful, hook address low bits `0x0800`, hook
invoked by the PoolManager. Full system 35/35 receipts successful, 2 canaries active, vault NAV 20,000.
Live `settleAndRoll` succeeded (epochsSettled = 1).

## 2. Testnet (requires owner approval and a funded signer)

Supported by the canonical v4 addresses in `lib/hookmate`: **Sepolia (11155111)**, **Unichain Sepolia (1301)**,
**Base Sepolia (84532)**. Sepolia PoolManager `0xE03A1074c86CFeDd5C142C4F04F1a1536e203543` (matches the dossier).

The owner runs these with their own keystore account. No private key in env vars or files:

```bash
cast wallet import uhi11-deployer --interactive          # once; stores an encrypted keystore
export RPC=<sepolia or unichain-sepolia rpc url>
forge script script/DeployFirstHook.s.sol --rpc-url $RPC --account uhi11-deployer --broadcast --slow --skip-simulation
EPOCH_SECONDS=600 CHALLENGE_SECONDS=1800 \
  forge script script/DeployEvidenceCanary.s.sol --rpc-url $RPC --account uhi11-deployer --broadcast --slow --skip-simulation
# optional source verification (needs ETHERSCAN_API_KEY): add --verify
```

**Use `--skip-simulation` on Sepolia.** On 17 Oct 2026, Forge's local EVM estimated 670,530 gas for the CREATE2 hook
deployment, while the Sepolia node (reth v2.7.0) required 3,300,099; the first broadcast reverted
(`0x8fd63823…177d`). With `--skip-simulation`, each transaction's gas comes from the node's `eth_estimateGas`.

Estimated cost: about 30–40 transactions on testnet ETH. Record every address, transaction hash and explorer URL in
`docs/EVIDENCE_LEDGER.md` from `broadcast/<script>/<chainid>/run-latest.json`.

## 3. Live demo on testnet

- **Settlement:** after `EPOCH_SECONDS`, run `script/SettleEpoch.s.sol` with `VAULT` and `STRATEGY_ID`.
- **Manager action:** `cast send <vault> "executeStrategy(bytes32)" <id> --account uhi11-deployer` (the deployer
  is both demo managers).
- **Rejected premature production** (no gas spent, simulation only):
  `cast call <vault> "allocateProduction(bytes32,uint128)" <id> 3000000000000000000000 --from <deployer>`, which
  reverts with `LimitExceeded()`.
- **Ordinary LP** adds through the PositionManager are unaffected (already part of the deploy script).

Reaching tier promotion on testnet needs several real epochs plus scripted flow. The full lifecycle is demonstrated
deterministically by `forge test --match-contract EvidenceLifecycleTest -vv`.
