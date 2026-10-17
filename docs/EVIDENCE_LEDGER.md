# Evidence ledger

Format from the handoff: milestone | commit | test command | CI | explorer / chain | demo asset | result | verified | open risk.
**An empty evidence field means NOT DONE.** Repo: `github.com/fenestbuc/evidencecanary` (private).

CI reference run for everything below: [run 38990446934](https://github.com/fenestbuc/evidencecanary/actions/runs/38990446934)
on `07e408a`. All three jobs succeeded: *Foundry Project* (fmt, build + sizes, 93 tests under the `ci` profile),
*Slither* (no high findings), *Python reference vectors are current*.

| Gate | Milestone | Commit | Command | CI | Chain / explorer | Demo asset | Result | Verified | Open risk |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| A | Recovered source builds on pinned v4-template; CI green; static checks | `2f63080` (import), `bc4d18e` (EIP-170 fix), `07e408a` | `forge build --sizes && forge test`; Slither job | 38990446934 ✅ | n/a | n/a | Archive sha256 `91e86d09…31af815` restored unaltered in `2f63080` | 2026-10-17 | The original 13-Oct repo was never located, so hashes could not be compared with it |
| B | FirstHook: mined `beforeAddLiquidity` address, real PoolManager test, deploy script, **Sepolia deploy** | `c286c3e` | `forge test --match-path test/integration/FirstHook.t.sol`; `script/DeployFirstHook.s.sol` | ✅ | **Sepolia 11155111**: [FirstHook](https://sepolia.etherscan.io/address/0xa6417f444679cA39981cdA3535C8C08360E44800), 13/13 receipts, Sourcify full match | n/a | Real Sepolia PoolManager invoked the hook: `additions(0x6fb6a5ca…22d7) = 1` | 2026-10-17 | None for the gate |
| C | Evidence math + controller: vectors, fuzz, invariants, StrategyID, delay, step-down | `2ca7ffd`, `10f0668`, `c286c3e` | `forge test --match-path 'test/unit/*'`, `--match-contract ControllerInvariantTest`; `python3 analysis/*.py` | ✅ | n/a | `analysis/null_calibration.out` | Bit-exact vectors (≤2.2e-16 rel. error vs exact); null false-graduation 3.6–4.5% (≤5% bound); 2 ceiling bugs found and fixed | 2026-10-17 | Calibration is synthetic, not real-market |
| D | Vault + real v4 integration: salts, unlock settlement, conservation, gates, oracle rules | `4349fcb`, `14d9c3c` | `--match-path test/integration/Vault.t.sol`, `--match-contract VaultInvariantTest`, `AdversarialTest` | ✅ | n/a | n/a | 18 integration + 5 invariant + 10 adversarial tests on a real PoolManager | 2026-10-17 | Mock oracle only |
| E | Week-2 limit-order / liquidity-operator exercise + implication | `359b67b` | `forge test --match-path 'test/course/*'` | ✅ | n/a | `docs/course-exercise.md` | 11 tests incl. fuzz; implication documented | 2026-10-17 | Educational, unaudited; gas grows with ticks crossed |
| F | Epoch lifecycle: fixed grid, matched control, settle-and-roll, stale/oracle failure, one atom per epoch | `4349fcb`, `14d9c3c` | Vault + invariant suites | ✅ | Local anvil: live `settleAndRoll` OK | n/a | Delayed settlement records every epoch; actions frozen after end | 2026-10-17 | Liveness depends on the close snapshot |
| G | End-to-end: two strategies, delayed graduation, rejected early adds, LP unaffected, step-down, permissionless unwind | `14d9c3c` | `forge test --match-contract EvidenceLifecycleTest -vv` | ✅ | n/a | `docs/demo/e2e-evidence-ledger.txt`, `docs/demo/dashboard.html`, `docs/demo/evidencecanary-demo.mp4` | A: E⁺ 20.75 at epoch 7 → TIER_25; B: E⁺ 1.7; whipsaw → E⁻ crosses 20 → CANARY → keeper force-deallocates | 2026-10-17 | Scripted flow; recording is silent and captioned (a narrated Demo Day take is optional) |
| H | Release quality: README, architecture, threat model, methodology, scripts, CI, verified testnet deployment | `07e408a`, `4ed96a8` | as above | ✅ | **Sepolia**: full system 32/32 receipts; vault/controller/hook/FirstHook Sourcify full match (see table below) | docs/, `docs/demo/dashboard.html` | Docs complete; repo private by owner choice | 2026-10-17 | Mock oracle on testnet (disclosed) |
| I | Programme administration: lock-in, final submission, Demo Day rehearsal | none | none | none | none | `docs/DEMO_SCRIPT.md` | **NOT DONE, cannot be done yet.** The LMS idea-submission form is still the UHI10 version and the UHI11 dates aren't published; the final submission needs code written during the Hookathon period. Requirements are mapped in `docs/SUBMISSION.md` | none | Owner must find the form in Discord/LMS, approve and submit |

## Pending owner actions (cannot be done without the owner)

1. ~~Testnet deploy (Gates B and H)~~: done on 17 Oct 2026 (see below).
2. ~~Demo video (Gate G)~~: `docs/demo/evidencecanary-demo.mp4` (93 s, rendered by `analysis/make_demo_video.py` from the live test output, ledger and Sepolia receipts). Optional: record a narrated take for Demo Day.
3. **Lock-in / submission (Gate I):** locate the official UHI11 form (Discord `#announcements` or the LMS), check
   its fields against `docs/SUBMISSION.md`, and submit.
4. **Reply to Atrium (Regina, 7 Oct check-in):** draft text in `docs/SUBMISSION.md`; send it yourself to team@atrium.academy.

## Sepolia deployment (17 Oct 2026)

Deployer `0xf233A928C545cB3899edd7F0183eFf98A665A69E` (throwaway testnet keystore). Chain id 11155111. Demo config:
10-minute epochs, 30-minute challenge delay, mock oracle, demo tokens. Broadcast logs:
`broadcast/DeployFirstHook.s.sol/11155111/run-latest.json`, `broadcast/DeployEvidenceCanary.s.sol/11155111/run-latest.json`.

| Contract | Address | Source |
| --- | --- | --- |
| FirstHook | [0xa6417f444679cA39981cdA3535C8C08360E44800](https://sepolia.etherscan.io/address/0xa6417f444679cA39981cdA3535C8C08360E44800) | Sourcify full match |
| EvidenceVault | [0x120b0fd03c0a0ebbf6d1577a6f4e613fba660c38](https://sepolia.etherscan.io/address/0x120b0fd03c0a0ebbf6d1577a6f4e613fba660c38) | Sourcify full match |
| EvidenceController | [0x8525df5878245301645bbe6f45993d29e4d56444](https://sepolia.etherscan.io/address/0x8525df5878245301645bbe6f45993d29e4d56444) | Sourcify full match |
| EvidenceHook | [0xd5b0bd5e790b763e9c727d51edf8005cdbc08800](https://sepolia.etherscan.io/address/0xd5b0bd5e790b763e9c727d51edf8005cdbc08800) | Sourcify full match |
| MockValuationOracle | [0x7a3018cbba8897cf762ce62cd49585837e06a8f2](https://sepolia.etherscan.io/address/0x7a3018cbba8897cf762ce62cd49585837e06a8f2) | deployed |
| NarrowStrategy | [0xf4800f7c6a50346747872fe1acef0c458bbd3913](https://sepolia.etherscan.io/address/0xf4800f7c6a50346747872fe1acef0c458bbd3913) | deployed |
| PatientStrategy | [0xb91a1166522f6448e73d5c8674ef436e4a0e5765](https://sepolia.etherscan.io/address/0xb91a1166522f6448e73d5c8674ef436e4a0e5765) | deployed |
| v4 PoolManager (canonical) | [0xE03A1074c86CFeDd5C142C4F04F1a1536e203543](https://sepolia.etherscan.io/address/0xE03A1074c86CFeDd5C142C4F04F1a1536e203543) | canonical Uniswap |

Live checks (`cast`, 17 Oct): vault `activeCount = 2`, `vaultNavWad = 20,000e18`; EvidenceHook address bits `0x800`;
FirstHook `additions(poolId) = 1`.

First attempt failed: [`0x8fd63823…177d`](https://sepolia.etherscan.io/tx/0x8fd63823fa259caa82d842ce395000c7ab43d0698a088b4b934c4f66898e177d)
reverted because Forge's local gas estimate (670,530) was below what Sepolia required (3,300,099). The redeploys used
`--skip-simulation`.

<details><summary>All 45 transactions (all status 0x1)</summary>

| Script | Contract | Call | Tx |
| --- | --- | --- | --- |
| DeployFirstHook | FirstHook | create | [0xfcd9bf46…](https://sepolia.etherscan.io/tx/0xfcd9bf46747165813341221a2c8f53840d87f6a7d43a211b59ece17237b8a050) |
| DeployFirstHook | MockERC20 | create | [0x18a83468…](https://sepolia.etherscan.io/tx/0x18a834682a3c92accf6d88a5c1970892c8d08be49aa4b76608eeb1a88622cd82) |
| DeployFirstHook | MockERC20 | create | [0x404b08bd…](https://sepolia.etherscan.io/tx/0x404b08bd3776e3d16a029103deaa8b270ffe9c9e083ce1e00792c95051ef7d6e) |
| DeployFirstHook | MockERC20 | mint(address,uint256) | [0x1b05e420…](https://sepolia.etherscan.io/tx/0x1b05e420bba570c615b278ebd03c7196424e950209c87683e83a97b801d791d9) |
| DeployFirstHook | MockERC20 | mint(address,uint256) | [0xf2d5b682…](https://sepolia.etherscan.io/tx/0xf2d5b682cedd73a377bd137dbfd6d70e4815b4dd27177e43deb981c4ee056d03) |
| DeployFirstHook | MockERC20 | approve(address,uint256) | [0x513aee81…](https://sepolia.etherscan.io/tx/0x513aee815cdf87afddd80973de697ad62e146b356a7c905ec44a7590ffebbc89) |
| DeployFirstHook | MockERC20 | approve(address,uint256) | [0x98b983e2…](https://sepolia.etherscan.io/tx/0x98b983e2c0e32b158113a57f5ba86c18b8dd193592c56d0a428a8e7f4a79ed02) |
| DeployFirstHook |  | approve(address,address,uint160,uint48) | [0x03f52f82…](https://sepolia.etherscan.io/tx/0x03f52f82aedae2bf81396c773f292c3c6cf5a5052ca17e362e0d297abc5097c4) |
| DeployFirstHook | MockERC20 | approve(address,uint256) | [0x539b96c9…](https://sepolia.etherscan.io/tx/0x539b96c9cccf390ca1fd38d39e0f82e799f88e1b6be7d1391b54be5f34eff7f7) |
| DeployFirstHook | MockERC20 | approve(address,uint256) | [0x20db2f8f…](https://sepolia.etherscan.io/tx/0x20db2f8fbbea9d574ca02394b673735458b66bd487306008243c40fc2445a5d6) |
| DeployFirstHook |  | approve(address,address,uint160,uint48) | [0x915d7b5f…](https://sepolia.etherscan.io/tx/0x915d7b5fe809d6bec6760490c4fa3dd62ccdb0dcfb9516c1bbde2da9f38c610f) |
| DeployFirstHook |  | initialize((address,address,uint24,int24,address),uint160) | [0xa0371f42…](https://sepolia.etherscan.io/tx/0xa0371f42a8af735e8b9c0bcff7c32aa8b1c885e1e3362c7503a97aeb10609e00) |
| DeployFirstHook |  | modifyLiquidities(bytes,uint256) | [0xd8c2c72b…](https://sepolia.etherscan.io/tx/0xd8c2c72b4e8aec2713920c2480607068ef229c7ea7867785028000eb0357c49c) |
| DeployEvidenceCanary | MockERC20 | create | [0xc95e19be…](https://sepolia.etherscan.io/tx/0xc95e19be216fce7ebb9dee489ac3db53baa6600797d8ce5019ceec9e626262c2) |
| DeployEvidenceCanary | MockERC20 | create | [0x9d6cf00f…](https://sepolia.etherscan.io/tx/0x9d6cf00f4a471fc6e418f4a27cb33ff40c0d9f39a5a990e9f2d5f028d6290b80) |
| DeployEvidenceCanary | MockERC20 | mint(address,uint256) | [0xa8ef0542…](https://sepolia.etherscan.io/tx/0xa8ef05426fe71c993f99c7e898f9b5c8f6aae2f70c232221896b3855a9c3ba54) |
| DeployEvidenceCanary | MockERC20 | mint(address,uint256) | [0xce0d4168…](https://sepolia.etherscan.io/tx/0xce0d4168639aa96221cee8227aaea50248b09841ff136c215b5a3ea60d64473a) |
| DeployEvidenceCanary | MockERC20 | approve(address,uint256) | [0x7b24a032…](https://sepolia.etherscan.io/tx/0x7b24a032c0cd5c83a1c9dde307893c42dc61982930e882ea40e6b8d94b9c4dae) |
| DeployEvidenceCanary | MockERC20 | approve(address,uint256) | [0x0d829425…](https://sepolia.etherscan.io/tx/0x0d829425c0aeb22b767d688672efa90a55512a27f58942742f4ea32cc27bed50) |
| DeployEvidenceCanary |  | approve(address,address,uint160,uint48) | [0xb93f3cbc…](https://sepolia.etherscan.io/tx/0xb93f3cbc46479ec95a4c55b12b4f896b55ed255428187612df0e61b978dcaea0) |
| DeployEvidenceCanary | MockERC20 | approve(address,uint256) | [0xbd28a964…](https://sepolia.etherscan.io/tx/0xbd28a9647732f9956e771aa560d9b80dc69bf19cb06fb07b8ffe6e0827ad9fb6) |
| DeployEvidenceCanary | MockERC20 | approve(address,uint256) | [0xa5ab805a…](https://sepolia.etherscan.io/tx/0xa5ab805abdbb94988e089c255a32ad3ca0043b8eb6005c7e73137710c24b3d94) |
| DeployEvidenceCanary |  | approve(address,address,uint160,uint48) | [0x538ec41a…](https://sepolia.etherscan.io/tx/0x538ec41ab0f5243a7997ec22d6eb08f51c493439eb93ac0ca801a83ba39c9255) |
| DeployEvidenceCanary | MockValuationOracle | create | [0x8dc32fdb…](https://sepolia.etherscan.io/tx/0x8dc32fdb08d05b2cce7cd1064448362df77c93873b45c4feae13590dc2a3732e) |
| DeployEvidenceCanary | EvidenceController | create | [0xb26721be…](https://sepolia.etherscan.io/tx/0xb26721be4c2d0653073cbd254122832020cbfc6c27cfbcf432a6fa64408e06e1) |
| DeployEvidenceCanary | EvidenceVault | create | [0xa08ba0d2…](https://sepolia.etherscan.io/tx/0xa08ba0d2a7eb66281caefb512746671f1d8642c1261cd67006ac112ce02e7bc0) |
| DeployEvidenceCanary | EvidenceController | setVault(address) | [0xb8e9b7c4…](https://sepolia.etherscan.io/tx/0xb8e9b7c49fcc4bc6c13e7a3d989f8d39d08774b0e47e198f249defd5184aef54) |
| DeployEvidenceCanary | EvidenceHook | create | [0x64997add…](https://sepolia.etherscan.io/tx/0x64997add8a0be77b40d2ba618c8a745d50c76ace5b6eaa6127c1240928451e88) |
| DeployEvidenceCanary | EvidenceVault | setHook(address) | [0xf4ab8252…](https://sepolia.etherscan.io/tx/0xf4ab8252f2566bdccc57705897e66e5d646bee027d1bbeab29b0265fe9ca212f) |
| DeployEvidenceCanary |  | initialize((address,address,uint24,int24,address),uint160) | [0xe30a5b64…](https://sepolia.etherscan.io/tx/0xe30a5b645c9913133ccab96ce1f9e64a1384d04b6c7c5fe4636bd1f784d67edf) |
| DeployEvidenceCanary | EvidenceVault | setPool((address,address,uint24,int24,address)) | [0x9f2fa53a…](https://sepolia.etherscan.io/tx/0x9f2fa53a2970f6bff97ab1befa9536d9f855a840b343f86d9677a1638639e688) |
| DeployEvidenceCanary | MockValuationOracle | set(uint64,uint256,uint256) | [0x38a57377…](https://sepolia.etherscan.io/tx/0x38a57377244e208c211dfe094f08b70a3bf37f0e0cf0689b2b053b64f5ba0489) |
| DeployEvidenceCanary |  | modifyLiquidities(bytes,uint256) | [0x02aa2577…](https://sepolia.etherscan.io/tx/0x02aa257757bedd3efbdd6251fe3103d6421fbdc04bdb0e058da3d1a9fd41f711) |
| DeployEvidenceCanary | MockERC20 | approve(address,uint256) | [0xcf902665…](https://sepolia.etherscan.io/tx/0xcf902665f7907d443ee601b8b78afaab6a08491d1e050877eb86d3038f667ab4) |
| DeployEvidenceCanary | MockERC20 | approve(address,uint256) | [0x47428e2c…](https://sepolia.etherscan.io/tx/0x47428e2c6503409ab3d207aef8992e3da354f2af05538defcfc30192566bfa63) |
| DeployEvidenceCanary | EvidenceVault | seed(uint256,uint256) | [0x07126d07…](https://sepolia.etherscan.io/tx/0x07126d07e765cf7a497512bf343b94de67fbdaaf6a359eb189d4210bad16f9aa) |
| DeployEvidenceCanary | NarrowStrategy | create | [0xa82fdb92…](https://sepolia.etherscan.io/tx/0xa82fdb92704448724d29c00313c91031f2d36e4df051d8afb4339f5a311e55c9) |
| DeployEvidenceCanary | PatientStrategy | create | [0x5c516f36…](https://sepolia.etherscan.io/tx/0x5c516f368b9482fc3a1e22d43856dedf8dbb3624340b4394f77803fbeb592987) |
| DeployEvidenceCanary | EvidenceController | setPoolAllowed(bytes32,bool) | [0x3e9f6974…](https://sepolia.etherscan.io/tx/0x3e9f6974905f7f6c0abacea055e149503932e31e1c24c5b24fc2445a72b980ce) |
| DeployEvidenceCanary | EvidenceController | setModuleAllowed(address,bool) | [0xf3596673…](https://sepolia.etherscan.io/tx/0xf35966737cc7925f5a87d0982e69c1884f1c70accb526d4c0b555bd69fac74b3) |
| DeployEvidenceCanary | EvidenceController | setModuleAllowed(address,bool) | [0x41467e1c…](https://sepolia.etherscan.io/tx/0x41467e1c7a371a00637a4a9c813216abe2072ca46eeb1beba2d8c541c88d012c) |
| DeployEvidenceCanary | EvidenceController | registerStrategy((address,address,bytes32,bytes32,bytes32,uint64)) | [0xf9942a4b…](https://sepolia.etherscan.io/tx/0xf9942a4b28ba69f3ce2ae5bb875425fd2bd931b12fce99007b0bae2de7860235) |
| DeployEvidenceCanary | EvidenceController | registerStrategy((address,address,bytes32,bytes32,bytes32,uint64)) | [0x0e1cdf69…](https://sepolia.etherscan.io/tx/0x0e1cdf693d3700067a20094e36dd6300a394b3730d4d9a39d3b89c9b5eeedf26) |
| DeployEvidenceCanary | EvidenceVault | activateCanary(bytes32,uint128) | [0x5eedef4c…](https://sepolia.etherscan.io/tx/0x5eedef4c866b7101ce3246ffde3738c9887aff520737c7d312549d3eae4f07c2) |
| DeployEvidenceCanary | EvidenceVault | activateCanary(bytes32,uint128) | [0x498e5c60…](https://sepolia.etherscan.io/tx/0x498e5c60c25d02bd1492b19b0cee8563df8f19d4316e0df62c265fd18367a9b0) |

</details>
