// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";

import {EvidenceVault} from "../src/EvidenceVault.sol";
import {EvidenceController} from "../src/EvidenceController.sol";
import {MockValuationOracle} from "../src/oracles/MockValuationOracle.sol";

/// @notice Live-chain keeper: for every active experiment, publish the MOCK close snapshot at each ended epoch
///         (pool-spot tracking, demo only) and settle until caught up, then refresh the latest snapshot.
///         Env: VAULT. Optional MAX_SETTLEMENTS (default 24).
contract SettleEpochScript is Script {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    function run() external {
        EvidenceVault vault = EvidenceVault(vm.envAddress("VAULT"));
        uint256 maxSettlements = vm.envOr("MAX_SETTLEMENTS", uint256(24));
        MockValuationOracle oracle = MockValuationOracle(address(vault.oracle()));
        EvidenceController c = vault.controller();
        (uint160 sqrtP,,,) = vault.manager().getSlot0(vault.getPoolKey().toId());
        uint256 price0 = FullMath.mulDiv(FullMath.mulDiv(sqrtP, sqrtP, 1 << 96), 1e18, 1 << 96);
        uint64 nowTs = uint64(vm.getBlockTimestamp());

        vm.startBroadcast();
        uint256 done;
        for (uint256 i; i < vault.activeCount() + 16 && done < maxSettlements; ++i) {
            bytes32 id;
            try vault.enrolledIds(i) returns (bytes32 x) {
                id = x;
            } catch {
                break;
            }
            EvidenceVault.Experiment memory e = vault.getExperiment(id);
            while (e.active && !e.stopped && e.end <= nowTs && done < maxSettlements) {
                oracle.set(e.end, price0, 1e18);
                vault.settleAndRoll(id);
                ++done;
                e = vault.getExperiment(id);
            }
        }
        oracle.set(nowTs, price0, 1e18);
        vm.stopBroadcast();

        console2.log("settlements", done);
        for (uint256 i; i < 2; ++i) {
            bytes32 id = vault.enrolledIds(i);
            (uint256 ePlus, uint256 eMinus) = c.getEvidence(id);
            console2.logBytes32(id);
            console2.log("  epochsSettled", uint256(c.getStrategy(id).epochsSettled));
            console2.log("  E+ (x1e3)", ePlus / 1e15);
            console2.log("  E- (x1e3)", eMinus / 1e15);
        }
    }
}
