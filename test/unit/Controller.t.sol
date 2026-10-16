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
}
