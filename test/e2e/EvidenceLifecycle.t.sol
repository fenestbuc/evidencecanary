// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/console2.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Constants} from "@uniswap/v4-core/test/utils/Constants.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";

import {EvidenceFixture} from "../utils/EvidenceFixture.sol";
import {EasyPosm} from "../utils/libraries/EasyPosm.sol";
import {EvidenceController} from "../../src/EvidenceController.sol";
import {EvidenceVault} from "../../src/EvidenceVault.sol";

/// @notice Gate G: deterministic end-to-end lifecycle on a real v4 PoolManager.
/// @dev Market flow is SCRIPTED (synthetic two-way volume, then a synthetic price trend) and valuation is a mock
///      oracle tracking pool spot. This demonstrates the mechanism, not real-world manager alpha.
///      Run with `forge test --match-contract EvidenceLifecycleTest -vv` to print the evidence ledger.
contract EvidenceLifecycleTest is EvidenceFixture {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using EasyPosm for IPositionManager;

    function setUp() public {
        _deployEvidence();
    }

    function _ledger(string memory label, bytes32 id) internal view {
        EvidenceController.Strategy memory s = controller.getStrategy(id);
        (uint256 ePlus, uint256 eMinus) = controller.getEvidence(id);
        console2.log(label);
        console2.log("  epochsSettled", uint256(s.epochsSettled));
        console2.log("  E+ (x1e3)", ePlus / 1e15);
        console2.log("  E- (x1e3)", eMinus / 1e15);
        console2.log("  activeTier", uint256(s.activeTier));
        console2.log("  pendingTier", uint256(s.pendingTier));
        console2.log("  capWad (ether)", s.capWad / 1e18);
    }

    function _settleBoth() internal {
        _settle(idA);
        _settle(idB);
    }

    /// @dev Managers act whenever their registered module asks for a rebalance (no-op otherwise).
    function _managersAct() internal {
        _syncOracle();
        vm.prank(MANAGER_A);
        try vault.executeStrategy(idA) {} catch {}
        vm.prank(MANAGER_B);
        try vault.executeStrategy(idB) {} catch {}
    }

    function _catchUp(bytes32 id) internal {
        while (vault.getExperiment(id).end <= vm.getBlockTimestamp()) {
            _settle(id);
        }
    }

    function testEndToEndEvidenceLifecycle() public {
        // --- Unregistered and premature additions are rejected.
        vm.expectRevert(EvidenceController.StrategyMissing.selector);
        vault.activateCanary(keccak256("unregistered"), 1e18);

        vault.activateCanary(idA, _canaryLiquidity());
        vault.activateCanary(idB, 200e18);
        vm.expectRevert(EvidenceController.LimitExceeded.selector);
        vault.allocateProduction(idA, 3_000e18);

        // --- Phase 1: identical scripted two-way flow; the narrow manager earns fees faster than its hold control.
        console2.log("=== Phase 1: positive evidence ===");
        uint256 epochs;
        while (controller.getStrategy(idA).pendingActivation == 0 && epochs < 12) {
            _washRoundTrips(50, 150 ether);
            _settleBoth();
            _managersAct();
            ++epochs;
            _ledger("Manager A (narrow)", idA);
        }
        _ledger("Manager B (patient)", idB);
        EvidenceController.Strategy memory a = controller.getStrategy(idA);
        assertEq(uint256(a.pendingTier), uint256(EvidenceController.Tier.TIER_25), "TIER_25 queued");
        assertEq(uint256(a.activeTier), uint256(EvidenceController.Tier.CANARY), "but not active yet");
        assertEq(uint256(_tier(idB)), uint256(EvidenceController.Tier.CANARY), "B has not earned trust");

        // --- Positive change is challenge-delayed.
        vm.expectRevert(EvidenceController.LimitExceeded.selector);
        vault.allocateProduction(idA, 3_000e18);
        vm.expectRevert(EvidenceController.ChallengeActive.selector);
        controller.finalizeTierIncrease(idA);

        vm.warp(a.pendingActivation);
        _catchUp(idA); // missed epochs are still recorded; nothing can be skipped
        _catchUp(idB);
        vm.prank(KEEPER);
        controller.finalizeTierIncrease(idA);
        assertEq(uint256(_tier(idA)), uint256(EvidenceController.Tier.TIER_25));
        _ledger("Manager A after challenge delay", idA);

        // --- The same production addition now succeeds, mirrored at the treatment range with its own salt.
        _syncOracle();
        vault.allocateProduction(idA, 3_000e18);
        EvidenceVault.Experiment memory e = vault.getExperiment(idA);
        assertEq(e.sleeves[1].pos.low, e.sleeves[0].pos.low);
        assertEq(e.sleeves[1].pos.high, e.sleeves[0].pos.high);
        (uint128 prodLiq,,) = poolManager.getPositionInfo(
            key.toId(), address(vault), e.sleeves[1].pos.low, e.sleeves[1].pos.high, controller.expectedSalt(idA, 1)
        );
        assertEq(prodLiq, 3_000e18);
        assertLe(
            controller.getStrategy(idA).treatmentBookWad + controller.getStrategy(idA).productionBookWad,
            controller.getStrategy(idA).capWad,
            "INV-1 capital ceiling"
        );

        // --- Phase 2: a whipsaw market (alternating +/-60% moves). A re-centring narrow range buys high and sells
        //     low relative to holding its epoch-start inventory, so it accumulates negative evidence.
        console2.log("=== Phase 2: adverse evidence (whipsaw) ===");
        _externalLp(90_000e18); // another ordinary LP joins; no registration, no gating
        epochs = 0;
        while (_tier(idA) == EvidenceController.Tier.TIER_25 && epochs < 10) {
            (, int24 tick,,) = poolManager.getSlot0(key.toId());
            _moveTo(epochs % 2 == 0 ? tick + 4_700 : tick - 4_700);
            _settleBoth();
            ++epochs;
            _ledger("Manager A (narrow)", idA);
            if (_tier(idA) != EvidenceController.Tier.TIER_25) break;
            vm.prank(MANAGER_A);
            vault.executeStrategy(idA); // identical instruction to treatment and production
            e = vault.getExperiment(idA);
            assertEq(e.sleeves[1].pos.low, e.sleeves[0].pos.low, "mirrored execution");
        }

        // --- Negative change is immediate and de-risking is permissionless.
        a = controller.getStrategy(idA);
        assertEq(uint256(a.activeTier), uint256(EvidenceController.Tier.CANARY), "stepped down in-settlement");
        assertTrue(a.needsSync);
        _syncOracle();
        vm.prank(MANAGER_A);
        vm.expectRevert(EvidenceController.StrategyInactive.selector);
        vault.executeStrategy(idA);
        vm.prank(KEEPER);
        vault.forceDeallocate(idA);
        a = controller.getStrategy(idA);
        assertEq(a.productionBookWad, 0);
        assertFalse(a.needsSync);
        assertEq(vault.getExperiment(idA).sleeves[1].pos.liquidity, 0);
        _ledger("Manager A after forced de-allocation", idA);

        // --- Ordinary LP exit was never gated; full vault exit still works.
        positionManager.decreaseLiquidity(lpTokenId, 1e18, 0, 0, address(this), type(uint256).max, Constants.ZERO_BYTES);
        vault.unwind(idA);
        vault.unwind(idB);
        assertEq(vault.earmarked0(), 0);
        assertEq(vault.earmarked1(), 0);
    }
}
