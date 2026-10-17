// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EvidenceController} from "../../src/EvidenceController.sol";
import {IVaultNAV} from "../../src/interfaces/IVaultNAV.sol";

contract TestModule {}

contract TestVault is IVaultNAV {
    uint256 public override vaultNavWad = 10_000 ether;

    function setNav(uint256 nav) external {
        vaultNavWad = nav;
    }

    function record(EvidenceController c, bytes32 id, uint64 epoch, int256 x) external {
        c.recordEpoch(id, epoch, x);
    }

    function treatment(EvidenceController c, bytes32 id, uint256 value) external {
        c.reserveTreatment(id, value);
    }

    function releaseTreatment(EvidenceController c, bytes32 id, uint256 value) external {
        c.releaseTreatment(id, value);
    }

    function production(EvidenceController c, bytes32 id, uint256 value) external {
        c.reserveProduction(id, value);
    }

    function releaseProduction(EvidenceController c, bytes32 id, uint256 value) external {
        c.releaseProduction(id, value);
    }
}

contract ControllerTest is Test {
    EvidenceController c;
    TestVault v;
    TestModule mod;
    bytes32 constant POOL = keccak256("pool");
    bytes32 constant RISK = keccak256("fixed-risk");
    bytes32 id;

    function setUp() public {
        v = new TestVault();
        mod = new TestModule();
        c = new EvidenceController(address(this), 1 days);
        c.setVault(address(v));
        c.setPoolAllowed(POOL, true);
        c.setModuleAllowed(address(mod), true);
        id = _register(1);
    }

    function _register(uint64 version) internal returns (bytes32) {
        return c.registerStrategy(
            EvidenceController.RegisterParams({
                manager: address(0xBEEF),
                module: address(mod),
                poolId: POOL,
                benchmarkPolicyId: keccak256("hold"),
                riskEnvelopeHash: RISK,
                version: version
            })
        );
    }

    function testInitialCanaryAndSalt() public {
        EvidenceController.Strategy memory s = c.getStrategy(id);
        assertEq(uint256(s.activeTier), uint256(EvidenceController.Tier.CANARY));
        assertEq(s.capWad, 50 ether);
        (uint256 plus, uint256 minus) = c.getEvidence(id);
        assertEq(plus, 1 ether);
        assertEq(minus, 1 ether);
        assertEq(c.expectedSalt(id, 0), keccak256(abi.encode(id, uint8(0))));
    }

    function testCannotFabricateEpoch() public {
        vm.expectRevert(EvidenceController.Unauthorized.selector);
        c.recordEpoch(id, 1, 1 ether);
    }

    function testDuplicateEpochRejected() public {
        v.record(c, id, 1, 0);
        vm.expectRevert(EvidenceController.EpochOutOfOrder.selector);
        v.record(c, id, 1, 0);
    }

    function testCanaryTreatmentCapAndNoProduction() public {
        v.treatment(c, id, 50 ether);
        vm.expectRevert(EvidenceController.LimitExceeded.selector);
        v.treatment(c, id, 1);
        vm.expectRevert(EvidenceController.LimitExceeded.selector);
        v.production(c, id, 1 ether);
        v.releaseTreatment(c, id, 50 ether);
    }

    function testEvidenceQueuesButDoesNotImmediatelyRaiseCap() public {
        for (uint64 i = 1; i <= 8; ++i) {
            v.record(c, id, i, 1 ether);
        }
        EvidenceController.Strategy memory s = c.getStrategy(id);
        assertEq(uint256(s.activeTier), 0);
        assertEq(uint256(s.pendingTier), 1);
        assertEq(s.capWad, 50 ether);
        vm.expectRevert(EvidenceController.ChallengeActive.selector);
        c.finalizeTierIncrease(id);
        vm.warp(block.timestamp + 1 days);
        c.finalizeTierIncrease(id);
        s = c.getStrategy(id);
        assertEq(uint256(s.activeTier), 1);
        assertEq(s.capWad, 2500 ether);
        v.production(c, id, 1000 ether);
        vm.expectRevert(EvidenceController.LimitExceeded.selector);
        v.production(c, id, 2000 ether);
    }

    function testNegativeEvidenceStepsDownAndBlocksFreshAllocations() public {
        for (uint64 i = 1; i <= 8; ++i) {
            v.record(c, id, i, 1 ether);
        }
        vm.warp(block.timestamp + 1 days);
        c.finalizeTierIncrease(id);
        v.production(c, id, 1000 ether);
        for (uint64 i = 9; i <= 16; ++i) {
            v.record(c, id, i, -1 ether);
        }
        EvidenceController.Strategy memory s = c.getStrategy(id);
        assertEq(uint256(s.activeTier), uint256(EvidenceController.Tier.CANARY));
        assertTrue(s.needsSync);
        vm.expectRevert(EvidenceController.StrategyInactive.selector);
        v.treatment(c, id, 1 ether);
        v.releaseProduction(c, id, 1000 ether);
        s = c.getStrategy(id);
        assertFalse(s.needsSync);
    }

    function testCannotWhitewashBeyondFourSlots() public {
        _register(2);
        _register(3);
        _register(4);
        vm.expectRevert(EvidenceController.BadInput.selector);
        _register(5);
    }

    function testNewVersionCannotInheritEvidence() public {
        for (uint64 i = 1; i <= 6; ++i) {
            v.record(c, id, i, 1 ether);
        }
        bytes32 newId = _register(2);
        assertTrue(newId != id);
        (uint256 plus, uint256 minus) = c.getEvidence(newId);
        assertEq(plus, 1 ether);
        assertEq(minus, 1 ether);
    }

    function testStrategyIdBindsEveryMaterialField() public {
        EvidenceController.RegisterParams memory base = EvidenceController.RegisterParams({
            manager: address(0xBEEF),
            module: address(mod),
            poolId: POOL,
            benchmarkPolicyId: keccak256("hold"),
            riskEnvelopeHash: RISK,
            version: 1
        });
        bytes32 id0 = c.computeStrategyId(base);
        assertEq(id0, id, "deterministic");
        EvidenceController.RegisterParams memory p = base;
        p.manager = address(0xCAFE);
        assertTrue(c.computeStrategyId(p) != id0);
        p = base;
        p.module = address(new TestVault()); // different code hash
        assertTrue(c.computeStrategyId(p) != id0);
        p = base;
        p.poolId = keccak256("other-pool");
        assertTrue(c.computeStrategyId(p) != id0);
        p = base;
        p.benchmarkPolicyId = keccak256("other-benchmark");
        assertTrue(c.computeStrategyId(p) != id0);
        p = base;
        p.riskEnvelopeHash = keccak256("wider");
        assertTrue(c.computeStrategyId(p) != id0);
        p = base;
        p.version = 2;
        assertTrue(c.computeStrategyId(p) != id0);
    }

    function testDuplicateRegistrationRejected() public {
        vm.expectRevert(EvidenceController.BadInput.selector);
        _register(1);
    }

    /// Spec 35: pending positive tier and negative evidence in the same settlement -> negative path wins.
    function testNegativeWinsOverPendingInSameEpoch() public {
        for (uint64 i = 1; i <= 8; ++i) {
            v.record(c, id, i, 1 ether);
        }
        vm.warp(block.timestamp + 1 days);
        c.finalizeTierIncrease(id); // TIER_25, negative monitor reset
        uint64 e = 9;
        for (; c.getStrategy(id).pendingActivation == 0; ++e) {
            v.record(c, id, e, 1 ether); // queue TIER_50
        }
        assertEq(uint256(c.getStrategy(id).pendingTier), 2);
        for (uint256 k; k < 20 && c.getStrategy(id).pendingActivation != 0; ++k) {
            v.record(c, id, e++, -1 ether);
        }
        assertEq(c.getStrategy(id).pendingActivation, 0, "pending cancelled by the stepdown settlement");
        assertEq(uint256(c.getStrategy(id).activeTier), 0, "stepped down one tier");
    }

    /// Spec 35: price appreciation above the book ceiling forces no sale, but buys no new capital right.
    function testAppreciationDoesNotExpandRights() public {
        v.treatment(c, id, 50 ether);
        v.setNav(1_000_000 ether); // vault NAV explodes
        assertEq(c.getStrategy(id).capWad, 50 ether, "cap is a checkpoint, not live NAV");
        vm.expectRevert(EvidenceController.LimitExceeded.selector);
        v.treatment(c, id, 1);
        assertFalse(c.getStrategy(id).needsSync, "no forced sale");
    }

    function testTierThresholdsAndCeilings() public view {
        assertEq(c.threshold(EvidenceController.Tier.TIER_25), 20 ether);
        assertEq(c.threshold(EvidenceController.Tier.TIER_50), 100 ether);
        assertEq(c.threshold(EvidenceController.Tier.TIER_75), 500 ether);
        assertEq(c.threshold(EvidenceController.Tier.TIER_100), 2500 ether);
        assertEq(c.tierBps(EvidenceController.Tier.CANARY), 50);
        assertEq(c.tierBps(EvidenceController.Tier.TIER_25), 2500);
        assertEq(c.tierBps(EvidenceController.Tier.TIER_100), 10_000);
    }

    function testReleaseCannotUnderflow() public {
        v.treatment(c, id, 10 ether);
        vm.expectRevert(EvidenceController.BadInput.selector);
        v.releaseTreatment(c, id, 11 ether);
    }

    function testPausedStrategyCannotReceiveCapital() public {
        c.pauseStrategy(id);
        vm.expectRevert(EvidenceController.StrategyInactive.selector);
        v.treatment(c, id, 1 ether);
    }

    function testOnlyGuardianOrOwnerCancels() public {
        vm.prank(address(0xDEAD));
        vm.expectRevert(EvidenceController.Unauthorized.selector);
        c.cancelPendingIncrease(id);
    }

    function testFuzzOneTierPerQueue(int256[20] memory xs) public {
        for (uint64 i; i < 20; ++i) {
            v.record(c, id, i + 1, bound(xs[i], -1 ether, 1 ether));
            EvidenceController.Strategy memory s = c.getStrategy(id);
            if (s.pendingActivation != 0) assertEq(uint8(s.pendingTier), uint8(s.activeTier) + 1);
            (, uint256 eMinus) = c.getEvidence(id);
            assertLt(eMinus, 20 ether, "negative threshold acted on immediately");
        }
    }

    /// Regression (CI invariant INV-1): a promotion must never re-checkpoint the absolute ceiling below
    /// capital already entrusted, e.g. after vault NAV has fallen.
    function testPromotionAfterNavDropNeverBreachesCeiling() public {
        v.treatment(c, id, 50 ether); // full canary cap at NAV 10,000
        for (uint64 i = 1; i <= 8; ++i) {
            v.record(c, id, i, 1 ether);
        }
        v.setNav(100 ether); // vault NAV collapses before finalisation
        vm.warp(block.timestamp + 1 days);
        c.finalizeTierIncrease(id);
        EvidenceController.Strategy memory s = c.getStrategy(id);
        assertEq(uint256(s.activeTier), 1);
        assertGe(s.capWad, s.treatmentBookWad + s.productionBookWad, "promotion cannot shrink cap below book");
    }

    /// Regression (CI invariant INV-1): treatment bookings count against the same ceiling as production.
    function testTreatmentBookingCountsProductionAgainstCeiling() public {
        for (uint64 i = 1; i <= 8; ++i) {
            v.record(c, id, i, 1 ether);
        }
        vm.warp(block.timestamp + 1 days);
        c.finalizeTierIncrease(id); // cap = 2,500
        v.production(c, id, 2_500 ether); // ceiling fully used by production
        vm.expectRevert(EvidenceController.LimitExceeded.selector);
        v.treatment(c, id, 1);
    }
}
