// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {EvidenceController} from "../../src/EvidenceController.sol";
import {TestVault, TestModule} from "../unit/Controller.t.sol";

/// @notice Random sequences of evidence, tier finalisation, capital moves, pauses and time.
contract ControllerHandler is Test {
    EvidenceController public c;
    TestVault public v;
    bytes32[2] public ids;
    mapping(bytes32 => uint64) public ghostEpochs;
    mapping(bytes32 => uint8) public ghostTier;
    uint256 public ghostViolations;
    uint256 public ghostActivations;
    uint256 public ghostStepdowns;

    constructor(EvidenceController c_, TestVault v_, bytes32 a, bytes32 b) {
        c = c_;
        v = v_;
        ids = [a, b];
    }

    function _id(uint256 seed) internal view returns (bytes32) {
        return ids[seed % 2];
    }

    bool public goodRegime = true;

    /// @dev Regimes create sustained evidence runs so tier activations and stepdowns are actually exercised.
    function flipRegime() external {
        goodRegime = !goodRegime;
    }

    /// @dev Concentrated on strategy A so multi-step paths (graduate -> finalize -> deteriorate) occur.
    function recordStrong() external {
        _record(0, goodRegime ? int256(1e18) : -int256(1e18));
    }

    function record(uint256 seed, int256 x) external {
        _record(seed, bound(x, -1e18, 1e18));
    }

    function _record(uint256 seed, int256 x) internal {
        bytes32 id = _id(seed);
        EvidenceController.Strategy memory before = c.getStrategy(id);
        if (before.paused || before.retired) return;
        uint64 epoch = before.epochsSettled + 1;
        v.record(c, id, epoch, x);
        ghostEpochs[id] = epoch;
        EvidenceController.Strategy memory s = c.getStrategy(id);
        // INV-12: a settlement never leaves E- at/above the stepdown threshold (it is acted on immediately).
        (, uint256 eMinus) = c.getEvidence(id);
        if (eMinus >= 20e18) ++ghostViolations;
        // INV-11: recording evidence never raises the active tier.
        if (uint8(s.activeTier) > uint8(before.activeTier)) ++ghostViolations;
        // Isolation (INV-8): the other strategy is untouched.
        bytes32 other = ids[(seed + 1) % 2];
        if (c.getStrategy(other).epochsSettled != ghostEpochs[other]) ++ghostViolations;
        if (uint8(s.activeTier) < uint8(before.activeTier)) ++ghostStepdowns;
        ghostTier[id] = uint8(s.activeTier);
    }

    function finalize(uint256 seed) external {
        bytes32 id = _id(seed);
        EvidenceController.Strategy memory s = c.getStrategy(id);
        try c.finalizeTierIncrease(id) {
            // INV-11: activation only after the challenge window and one step at a time.
            if (s.pendingActivation == 0 || block.timestamp < s.pendingActivation) ++ghostViolations;
            if (uint8(c.getStrategy(id).activeTier) != uint8(s.activeTier) + 1) ++ghostViolations;
            ++ghostActivations;
        } catch {}
    }

    function warp(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 1, 3 days));
    }

    function bookTreatment(uint256 seed, uint256 amt) external {
        try v.treatment(c, _id(seed), bound(amt, 1, 200 ether)) {} catch {}
    }

    function bookProduction(uint256 seed, uint256 amt) external {
        try v.production(c, _id(seed), bound(amt, 1, 6_000 ether)) {} catch {}
    }

    function releaseProduction(uint256 seed) external {
        bytes32 id = _id(seed);
        uint256 b = c.getStrategy(id).productionBookWad;
        if (b > 0) v.releaseProduction(c, id, b);
    }

    function releaseTreatment(uint256 seed) external {
        bytes32 id = _id(seed);
        uint256 b = c.getStrategy(id).treatmentBookWad;
        if (b > 0) v.releaseTreatment(c, id, b);
    }

    function navShock(uint256 nav) external {
        v.setNav(bound(nav, 1_000 ether, 50_000 ether));
    }
}

/// forge-config: default.invariant.depth = 256
/// forge-config: ci.invariant.depth = 256
contract ControllerInvariantTest is StdInvariant, Test {
    EvidenceController c;
    TestVault v;
    ControllerHandler h;
    bytes32 a;
    bytes32 b;

    function setUp() public {
        v = new TestVault();
        TestModule mod = new TestModule();
        c = new EvidenceController(address(this), 1 days);
        c.setVault(address(v));
        c.setPoolAllowed(keccak256("pool"), true);
        c.setModuleAllowed(address(mod), true);
        EvidenceController.RegisterParams memory p = EvidenceController.RegisterParams({
            manager: address(0xA),
            module: address(mod),
            poolId: keccak256("pool"),
            benchmarkPolicyId: keccak256("hold"),
            riskEnvelopeHash: keccak256("env"),
            version: 1
        });
        a = c.registerStrategy(p);
        p.version = 2;
        b = c.registerStrategy(p);
        h = new ControllerHandler(c, v, a, b);
        targetContract(address(h));
    }

    /// INV-1: entrusted book capital never exceeds the ceiling unless the strategy is flagged needsSync.
    function invariant_capitalCeiling() public view {
        bytes32[2] memory ids = [a, b];
        for (uint256 i; i < 2; ++i) {
            EvidenceController.Strategy memory s = c.getStrategy(ids[i]);
            if (!s.needsSync) assertLe(s.treatmentBookWad + s.productionBookWad, s.capWad);
            if (s.activeTier == EvidenceController.Tier.CANARY && !s.needsSync) assertEq(s.productionBookWad, 0);
        }
    }

    /// INV-2 accounting: the aggregate treatment book equals the sum of per-strategy books.
    function invariant_aggregateBook() public view {
        assertEq(c.aggregateTreatmentBookWad(), c.getStrategy(a).treatmentBookWad + c.getStrategy(b).treatmentBookWad);
    }

    /// INV-6 / INV-8 / INV-11 / INV-12 ghost checks recorded by the handler.
    function invariant_noGhostViolations() public view {
        assertEq(h.ghostViolations(), 0);
    }

    /// INV-6: one evidence atom per epoch, strictly sequential.
    function invariant_epochsSequential() public view {
        assertEq(c.getStrategy(a).epochsSettled, h.ghostEpochs(a));
        assertEq(c.getStrategy(b).epochsSettled, h.ghostEpochs(b));
    }

    /// Pending increases always target exactly the next tier.
    function invariant_pendingIsNextTier() public view {
        bytes32[2] memory ids = [a, b];
        for (uint256 i; i < 2; ++i) {
            EvidenceController.Strategy memory s = c.getStrategy(ids[i]);
            if (s.pendingActivation != 0) assertEq(uint8(s.pendingTier), uint8(s.activeTier) + 1);
        }
    }
}
