// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

import {EvidenceFixture} from "../utils/EvidenceFixture.sol";
import {EvidenceController} from "../../src/EvidenceController.sol";
import {EvidenceVault} from "../../src/EvidenceVault.sol";
import {MockValuationOracle} from "../../src/oracles/MockValuationOracle.sol";

contract EvidenceVaultIntegrationTest is EvidenceFixture {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    function setUp() public {
        _deployEvidence();
    }

    function _activateA() internal {
        vault.activateCanary(idA, _canaryLiquidity());
    }

    function _bal(Currency c) internal view returns (uint256) {
        return MockERC20(Currency.unwrap(c)).balanceOf(address(vault));
    }

    /// INV-3: every token the vault holds is free reserve or earmarked (sleeve cash + controls), never negative.
    function _assertConservation() internal view {
        assertGe(_bal(c0), vault.earmarked0(), "reserve0 negative");
        assertGe(_bal(c1), vault.earmarked1(), "reserve1 negative");
        uint256 e0;
        uint256 e1;
        bytes32[2] memory ids = [idA, idB];
        for (uint256 i; i < 2; ++i) {
            EvidenceVault.Experiment memory e = vault.getExperiment(ids[i]);
            if (!e.active) continue;
            e0 += e.sleeves[0].cash0 + e.sleeves[1].cash0 + e.control0;
            e1 += e.sleeves[0].cash1 + e.sleeves[1].cash1 + e.control1;
        }
        assertEq(e0, vault.earmarked0(), "earmark0 drift");
        assertEq(e1, vault.earmarked1(), "earmark1 drift");
    }

    function testCanaryCreatesRealPositionAndMatchedControl() public {
        _activateA();
        EvidenceVault.Experiment memory e = vault.getExperiment(idA);
        assertTrue(e.active);
        assertEq(e.epochId, 1);
        assertEq(e.sleeves[0].pos.low, -400);
        assertEq(e.sleeves[0].pos.high, 400);
        (uint128 liq,,) =
            poolManager.getPositionInfo(key.toId(), address(vault), -400, 400, controller.expectedSalt(idA, 0));
        assertEq(liq, _canaryLiquidity(), "real v4 position owned by vault with treatment salt");
        (uint256 t0, uint256 t1) = vault.getTreatmentInventory(idA);
        assertEq(e.control0, t0, "control0 matches treatment start inventory");
        assertEq(e.control1, t1, "control1 matches treatment start inventory");
        assertGt(e.startNavWad, 0);
        assertEq(controller.getStrategy(idA).treatmentBookWad, e.sleeves[0].bookWad);
        _assertConservation();
    }

    function testOrdinaryLpRemainsPermissionless() public {
        _activateA();
        uint256 tokenId = _externalLp(1e18); // goes through the hook; sender is PositionManager, not the vault
        assertGt(tokenId, 0);
    }

    function testHookRejectsGrantOutsideVaultUnlock() public {
        _activateA();
        assertFalse(vault.canAddLiquidity(idA, 0, 1, controller.expectedSalt(idA, 0)));
        vm.prank(address(hook));
        assertFalse(vault.canAddLiquidity(idA, 0, 1, controller.expectedSalt(idA, 0)));
    }

    function testProductionBeforeTierActivationReverts() public {
        _activateA();
        vm.expectRevert(EvidenceController.LimitExceeded.selector);
        vault.allocateProduction(idA, 100e18);
    }

    function testOnlyManagerMayExecute() public {
        _activateA();
        vm.expectRevert(EvidenceVault.Unauthorized.selector);
        vault.executeStrategy(idA);
    }

    function testNoActionWhenModuleSaysHold() public {
        _activateA();
        vm.prank(MANAGER_A);
        vm.expectRevert(EvidenceVault.NothingToDo.selector);
        vault.executeStrategy(idA);
    }

    function testRebalanceFollowsModuleAndCountsActions() public {
        _activateA();
        _moveTo(300);
        _syncOracle();
        vm.prank(MANAGER_A);
        vault.executeStrategy(idA);
        EvidenceVault.Experiment memory e = vault.getExperiment(idA);
        assertEq(e.sleeves[0].pos.low, 200 - 400);
        assertEq(e.sleeves[0].pos.high, 200 + 400);
        assertEq(e.actions, 1);
        assertEq(e.epochId, 1, "actions never create evidence atoms");
        _assertConservation();
    }

    function testManagerFrozenAfterEpochEndUntilSettled() public {
        _activateA();
        EvidenceVault.Experiment memory e = vault.getExperiment(idA);
        vm.warp(e.end);
        _moveTo(300);
        _syncOracle();
        vm.prank(MANAGER_A);
        vm.expectRevert(EvidenceVault.EpochEnded.selector);
        vault.executeStrategy(idA);
    }

    function testSettlementIsPermissionlessOncePerEpochAndRolls() public {
        _activateA();
        vm.expectRevert(EvidenceVault.EpochNotEnded.selector);
        vault.settleAndRoll(idA);
        EvidenceVault.Experiment memory before = vault.getExperiment(idA);
        _settle(idA);
        EvidenceVault.Experiment memory afterE = vault.getExperiment(idA);
        assertEq(controller.getStrategy(idA).epochsSettled, 1);
        assertEq(afterE.epochId, 2);
        assertEq(afterE.end, before.end + EPOCH, "fixed grid, no drift");
        (uint256 t0, uint256 t1) = vault.getTreatmentInventory(idA);
        assertEq(afterE.control0, t0);
        assertEq(afterE.control1, t1);
        vm.expectRevert(EvidenceVault.EpochNotEnded.selector);
        vault.settleAndRoll(idA);
        _assertConservation();
    }

    function testDelayedSettlementCannotSkipEpochs() public {
        _activateA();
        EvidenceVault.Experiment memory e = vault.getExperiment(idA);
        vm.warp(e.end + 3 * EPOCH + 5);
        _closeOracle(e.end);
        vault.settleAndRoll(idA);
        e = vault.getExperiment(idA);
        _closeOracle(e.end);
        vault.settleAndRoll(idA); // epoch 2 is still recorded even though nobody acted in it
        assertEq(controller.getStrategy(idA).epochsSettled, 2);
    }

    function testMissingCloseSnapshotBlocksSettlementNotExit() public {
        _activateA();
        EvidenceVault.Experiment memory e = vault.getExperiment(idA);
        vm.warp(e.end + 1);
        vm.expectRevert(MockValuationOracle.MissingSnapshot.selector);
        vault.settleAndRoll(idA);
        vault.unwind(idA); // owner exit is never blocked by evidence/oracle state
        assertFalse(vault.getExperiment(idA).active);
        _assertConservation();
    }

    function testStaleOracleBlocksAdditions() public {
        _activateA();
        vm.warp(vm.getBlockTimestamp() + 45 minutes);
        _moveTo(300);
        vm.prank(MANAGER_A);
        vm.expectRevert(EvidenceVault.StaleOracle.selector);
        vault.executeStrategy(idA);
    }

    function testSpotDeviationBlocksAdditions() public {
        _activateA();
        _moveTo(900); // pool pushed away from the external valuation
        vm.prank(MANAGER_A);
        vm.expectRevert(EvidenceVault.PriceDeviation.selector);
        vault.executeStrategy(idA);
    }

    function testFeesFromFlowProducePositiveAlpha() public {
        _activateA();
        _washRoundTrips(10, 60 ether);
        _settle(idA);
        (uint256 ePlus, uint256 eMinus) = controller.getEvidence(idA);
        assertGt(ePlus, 1e18, "fees beat the hold control");
        assertLt(eMinus, 1e18);
    }

    function testAdversePriceTrendProducesNegativeAlpha() public {
        _activateA();
        _moveTo(3000);
        _settle(idA);
        (uint256 ePlus, uint256 eMinus) = controller.getEvidence(idA);
        assertLt(ePlus, 1e18);
        assertGt(eMinus, 1e18, "narrow LP sold the appreciating asset vs hold");
    }

    function testForceDeallocateOnlyWhenRequired() public {
        _activateA();
        vm.expectRevert(EvidenceVault.NotRequired.selector);
        vault.forceDeallocate(idA);
    }

    function testAnyoneUnwindsAfterRetirement() public {
        _activateA();
        vm.prank(KEEPER);
        vm.expectRevert(EvidenceVault.Unauthorized.selector);
        vault.unwind(idA);
        controller.retireStrategy(idA);
        vm.prank(KEEPER);
        vault.unwind(idA);
        assertEq(vault.earmarked0(), 0);
        assertEq(vault.earmarked1(), 0);
        assertEq(controller.getStrategy(idA).treatmentBookWad, 0);
        (uint128 liq,,) =
            poolManager.getPositionInfo(key.toId(), address(vault), -400, 400, controller.expectedSalt(idA, 0));
        assertEq(liq, 0);
    }

    function testTwoStrategiesHaveIsolatedSleeves() public {
        _activateA();
        vault.activateCanary(idB, 200e18);
        EvidenceVault.Experiment memory b = vault.getExperiment(idB);
        assertEq(b.sleeves[0].pos.low, -4000);
        assertEq(b.sleeves[0].pos.high, 4000);
        _settle(idA);
        assertEq(controller.getStrategy(idB).epochsSettled, 0, "A's settlement never writes B's evidence");
        _assertConservation();
    }
}
