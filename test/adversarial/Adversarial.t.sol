// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

import {EvidenceFixture} from "../utils/EvidenceFixture.sol";
import {EvidenceController} from "../../src/EvidenceController.sol";
import {EvidenceVault} from "../../src/EvidenceVault.sol";
import {IManagerStrategy} from "../../src/interfaces/IManagerStrategy.sol";
import {RangeStrategy} from "../../src/strategies/RangeStrategy.sol";

/// @notice Module that advertises a narrow envelope but asks for a huge range.
contract RogueStrategy is IManagerStrategy {
    function riskEnvelope() external pure returns (RiskEnvelope memory e) {
        e.minWidth = 4;
        e.maxWidth = 4;
        e.maxActionsPerEpoch = 100;
    }

    function getAction(bytes32, bytes calldata) external pure returns (Action memory a) {
        a.tickLower = -40_000;
        a.tickUpper = 40_000;
        a.rebalance = true;
    }
}

/// @notice Same policy as Manager A but always asks to rebalance (action spam).
contract SpamStrategy is RangeStrategy {
    constructor() RangeStrategy(2, 1, 4) {}
}

/// @notice Third party that donates fees into the pool and settles its own debt.
contract Donor is IUnlockCallback {
    IPoolManager immutable pm;

    constructor(IPoolManager pm_) {
        pm = pm_;
    }

    function donate(PoolKey memory key, uint256 a0, uint256 a1) external {
        pm.unlock(abi.encode(key, a0, a1));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        (PoolKey memory key, uint256 a0, uint256 a1) = abi.decode(data, (PoolKey, uint256, uint256));
        pm.donate(key, a0, a1, "");
        pm.sync(key.currency0);
        MockERC20(Currency.unwrap(key.currency0)).transfer(address(pm), a0);
        pm.settle();
        pm.sync(key.currency1);
        MockERC20(Currency.unwrap(key.currency1)).transfer(address(pm), a1);
        pm.settle();
        return "";
    }
}

/// @notice Attacker that tries to add liquidity claiming a strategy identity via hookData.
contract Impersonator is IUnlockCallback {
    IPoolManager immutable pm;

    constructor(IPoolManager pm_) {
        pm = pm_;
    }

    function add(PoolKey memory key, bytes32 id, bytes32 salt) external {
        pm.unlock(abi.encode(key, id, salt));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        (PoolKey memory key, bytes32 id, bytes32 salt) = abi.decode(data, (PoolKey, bytes32, bytes32));
        (BalanceDelta d,) = pm.modifyLiquidity(key, ModifyLiquidityParams(-400, 400, 1e18, salt), abi.encode(id, 1));
        if (d.amount0() < 0) {
            pm.sync(key.currency0);
            MockERC20(Currency.unwrap(key.currency0)).transfer(address(pm), uint256(uint128(-d.amount0())));
            pm.settle();
        }
        if (d.amount1() < 0) {
            pm.sync(key.currency1);
            MockERC20(Currency.unwrap(key.currency1)).transfer(address(pm), uint256(uint128(-d.amount1())));
            pm.settle();
        }
        return "";
    }
}

contract AdversarialTest is EvidenceFixture {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    function setUp() public {
        _deployEvidence();
        vault.activateCanary(idA, _canaryLiquidity());
    }

    function _register(address mgr, address module, uint64 version) internal returns (bytes32) {
        controller.setModuleAllowed(module, true);
        return controller.registerStrategy(_params(mgr, module, version));
    }

    /// Hook callbacks can only come from the PoolManager.
    function testDirectHookCallReverts() public {
        bytes32 salt = controller.expectedSalt(idA, 1);
        vm.expectRevert();
        hook.beforeAddLiquidity(address(vault), key, ModifyLiquidityParams(-400, 400, 1, salt), abi.encode(idA, 1));
    }

    /// Claiming a strategy identity + production salt in hookData from outside the vault grants nothing:
    /// the add is an ordinary LP position owned by the attacker and no capital right moves.
    function testImpersonatedHookDataIsJustAnOrdinaryLp() public {
        Impersonator imp = new Impersonator(poolManager);
        MockERC20(Currency.unwrap(c0)).transfer(address(imp), 100 ether);
        MockERC20(Currency.unwrap(c1)).transfer(address(imp), 100 ether);
        bytes32 salt = controller.expectedSalt(idA, 1);
        imp.add(key, idA, salt);
        (uint128 vaultProd,,) = poolManager.getPositionInfo(key.toId(), address(vault), -400, 400, salt);
        (uint128 impLiq,,) = poolManager.getPositionInfo(key.toId(), address(imp), -400, 400, salt);
        assertEq(vaultProd, 0);
        assertEq(impLiq, 1e18);
        assertEq(controller.getStrategy(idA).productionBookWad, 0);
    }

    /// A module cannot request a range outside the envelope bound into its StrategyID.
    function testRangeOutsideEnvelopeRejected() public {
        RogueStrategy rogue = new RogueStrategy();
        controller.retireStrategy(idB);
        bytes32 id = _register(address(0xBAD), address(rogue), 1);
        _syncOracle();
        vm.expectRevert(EvidenceVault.RangeOutsideEnvelope.selector);
        vault.activateCanary(id, 1e18);
    }

    /// A registered envelope hash that does not match the module's envelope is rejected.
    function testEnvelopeHashMismatchRejected() public {
        controller.retireStrategy(idB);
        EvidenceController.RegisterParams memory p = _params(address(0xBAD), address(narrow), 9);
        p.riskEnvelopeHash = keccak256("claims-a-safer-envelope");
        bytes32 id = controller.registerStrategy(p);
        vm.expectRevert(EvidenceVault.EnvelopeMismatch.selector);
        vault.activateCanary(id, 1e18);
    }

    /// Spamming actions cannot create extra evidence atoms and is capped per epoch.
    function testActionSpamCappedAndCreatesNoEvidence() public {
        SpamStrategy spam = new SpamStrategy();
        controller.retireStrategy(idB);
        bytes32 id = _register(address(0x5A), address(spam), 1);
        vault.activateCanary(id, 1e18);
        for (uint256 i; i < 4; ++i) {
            vm.prank(address(0x5A));
            vault.executeStrategy(id);
        }
        vm.prank(address(0x5A));
        vm.expectRevert(EvidenceVault.TooManyActions.selector);
        vault.executeStrategy(id);
        assertEq(controller.getStrategy(id).epochsSettled, 0);
    }

    /// Material change (new module code / version) yields a new StrategyID that starts from E = 1.
    function testModuleSwapCreatesFreshIdentity() public {
        for (uint256 i; i < 3; ++i) {
            _washRoundTrips(50, 150 ether);
            _settle(idA);
        }
        (uint256 ePlusOld,) = controller.getEvidence(idA);
        assertGt(ePlusOld, 1e18);
        controller.retireStrategy(idB);
        bytes32 newId = controller.registerStrategy(_params(MANAGER_A, address(patient), 1));
        assertTrue(newId != idA);
        (uint256 ePlus, uint256 eMinus) = controller.getEvidence(newId);
        assertEq(ePlus, 1e18);
        assertEq(eMinus, 1e18);
    }

    /// Sybil swarm: identity slots are capped and canaries draw from one fixed experiment budget.
    function testSybilSwarmBoundedBySlotsAndBudget() public {
        controller.registerStrategy(_params(address(0x51), address(narrow), 1));
        controller.registerStrategy(_params(address(0x52), address(narrow), 1));
        EvidenceController.RegisterParams memory fifth = _params(address(0x53), address(narrow), 1);
        vm.expectRevert(EvidenceController.BadInput.selector);
        controller.registerStrategy(fifth);
        uint256 nav = vault.vaultNavWad();
        assertLe(2 * controller.aggregateTreatmentBookWad(), nav * 500 / 10_000);
    }

    /// Oversized canary (beyond the 0.5% per-strategy cap) is rejected.
    function testCanaryAboveCapRejected() public {
        vm.expectRevert(EvidenceController.LimitExceeded.selector);
        vault.activateCanary(idB, 5_000e18);
    }

    /// Fee donation: real tokens do raise treatment NAV, but the donor pays far more than the canary gains,
    /// and evidence is still bounded per epoch. feesAccrued is never read as a score.
    function testDonationCostsMoreThanItBuys() public {
        Donor donor = new Donor(poolManager);
        MockERC20(Currency.unwrap(c0)).transfer(address(donor), 100 ether);
        MockERC20(Currency.unwrap(c1)).transfer(address(donor), 100 ether);
        EvidenceVault.Experiment memory e0 = vault.getExperiment(idA);
        donor.donate(key, 10 ether, 10 ether);
        _settle(idA);
        EvidenceVault.Experiment memory e1 = vault.getExperiment(idA);
        uint256 gainWad = e1.startNavWad - e0.startNavWad; // next epoch's start NAV = treatment end NAV
        assertLt(gainWad, 20 ether, "canary captured only its liquidity share of the donation");
        (uint256 ePlus,) = controller.getEvidence(idA);
        assertLe(ePlus, 1.85e18, "one epoch moves E+ by at most the bounded factor");
    }

    /// Adverse evidence during the challenge window: E+ falls back below the threshold, so the queued
    /// increase can never be finalised (finalisation re-checks evidence, not just the timer).
    function testAdverseEvidenceDuringChallengeBlocksPromotion() public {
        while (controller.getStrategy(idA).pendingActivation == 0) {
            _washRoundTrips(50, 150 ether);
            _settle(idA);
            _syncOracle();
            vm.prank(MANAGER_A);
            try vault.executeStrategy(idA) {} catch {}
        }
        assertEq(uint256(controller.getStrategy(idA).pendingTier), 1);
        _externalLp(90_000e18);
        for (uint256 i; i < 2; ++i) {
            (, int24 tick,,) = poolManager.getSlot0(key.toId());
            _moveTo(i % 2 == 0 ? tick + 4_700 : tick - 4_700);
            _settle(idA);
            _syncOracle();
            vm.prank(MANAGER_A);
            try vault.executeStrategy(idA) {} catch {}
        }
        (uint256 ePlus,) = controller.getEvidence(idA);
        assertLt(ePlus, 20e18);
        vm.warp(controller.getStrategy(idA).pendingActivation);
        vm.expectRevert(EvidenceController.EvidenceInsufficient.selector);
        controller.finalizeTierIncrease(idA);
        assertEq(uint256(_tier(idA)), 0, "no promotion");
    }
}
