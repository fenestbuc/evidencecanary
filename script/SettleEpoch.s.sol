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

/// @notice Live-chain settlement: publish the MOCK close snapshot at the epoch end (pool-spot tracking,
///         demo only) and settle. Env: VAULT, STRATEGY_ID.
contract SettleEpochScript is Script {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    function run() external {
        EvidenceVault vault = EvidenceVault(vm.envAddress("VAULT"));
        bytes32 id = vm.envBytes32("STRATEGY_ID");
        EvidenceVault.Experiment memory e = vault.getExperiment(id);
        require(block.timestamp >= e.end, "epoch not ended");
        MockValuationOracle oracle = MockValuationOracle(address(vault.oracle()));
        (uint160 sqrtP,,,) = vault.manager().getSlot0(vault.getPoolKey().toId());
        uint256 price0 = FullMath.mulDiv(FullMath.mulDiv(sqrtP, sqrtP, 1 << 96), 1e18, 1 << 96);

        vm.startBroadcast();
        oracle.set(e.end, price0, 1e18);
        vault.settleAndRoll(id);
        oracle.set(uint64(block.timestamp), price0, 1e18);
        vm.stopBroadcast();

        EvidenceController c = vault.controller();
        (uint256 ePlus, uint256 eMinus) = c.getEvidence(id);
        console2.log("epochsSettled", uint256(c.getStrategy(id).epochsSettled));
        console2.log("E+ (x1e3)", ePlus / 1e15);
        console2.log("E- (x1e3)", eMinus / 1e15);
    }
}
