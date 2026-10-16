// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

import {EvidenceFixture} from "../utils/EvidenceFixture.sol";
import {EvidenceController} from "../../src/EvidenceController.sol";
import {EvidenceVault} from "../../src/EvidenceVault.sol";

/// @notice Owns the full deployment (it is the vault owner) and exposes bounded random actions.
contract VaultHandler is EvidenceFixture {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    bool public goodRegime = true;
    uint256 public settlements;
    uint256 public allocations;
    uint256 public deallocations;
    uint256 public actions;

    constructor() {
        _deployEvidence();
        vault.activateCanary(idA, _canaryLiquidity());
        vault.activateCanary(idB, 200e18);
        // Bootstrap: graduate A to TIER_25 through the real mechanism so production paths get fuzzed.
        while (controller.getStrategy(idA).pendingActivation == 0) {
            _washRoundTrips(50, 150 ether);
            _settle(idA);
            _settle(idB);
            _syncOracle();
            vm.prank(MANAGER_A);
            try vault.executeStrategy(idA) {} catch {}
        }
        vm.warp(controller.getStrategy(idA).pendingActivation);
        while (vault.getExperiment(idA).end <= vm.getBlockTimestamp()) _settle(idA);
        while (vault.getExperiment(idB).end <= vm.getBlockTimestamp()) _settle(idB);
        controller.finalizeTierIncrease(idA);
    }

    function getVault() external view returns (EvidenceVault) {
        return vault;
    }

    function getController() external view returns (EvidenceController) {
        return controller;
    }

    function getPoolManager() external view returns (IPoolManager) {
        return poolManager;
    }

    function ids() external view returns (bytes32, bytes32) {
        return (idA, idB);
    }

    function _pick(uint256 s) internal view returns (bytes32) {
        return s % 2 == 0 ? idA : idB;
    }

    function flow(uint256 n) external {
        if (goodRegime) _washRoundTrips(bound(n, 1, 20), 150 ether);
        else _whip(n);
    }

    function _whip(uint256 n) internal {
        (, int24 tick,,) = poolManager.getSlot0(key.toId());
        int24 d = int24(int256(bound(n, 200, 4_700)));
        _moveTo(n % 2 == 0 ? tick + d : tick - d);
    }

    function flipRegime() external {
        goodRegime = !goodRegime;
    }

    function settle(uint256 s) external {
        bytes32 id = _pick(s);
        EvidenceVault.Experiment memory e = vault.getExperiment(id);
        if (!e.active || e.stopped) return;
        try this.settleExternal(id) {
            ++settlements;
        } catch {}
    }

    function settleExternal(bytes32 id) external {
        require(msg.sender == address(this));
        _settle(id);
    }

    function managerAct(uint256 s) external {
        bytes32 id = _pick(s);
        _syncOracle();
        vm.prank(id == idA ? MANAGER_A : MANAGER_B);
        try vault.executeStrategy(id) {
            ++actions;
        } catch {}
    }

    function finalize(uint256 s) external {
        try controller.finalizeTierIncrease(_pick(s)) {} catch {}
    }

    function allocate(uint256 s, uint256 liq) external {
        _syncOracle();
        try vault.allocateProduction(_pick(s), uint128(bound(liq, 1e18, 20_000e18))) {
            ++allocations;
        } catch {}
    }

    function deallocate(uint256 s) external {
        vm.prank(KEEPER);
        try vault.forceDeallocate(_pick(s)) {
            ++deallocations;
        } catch {}
    }

    function guardianPause(uint256 s) external {
        vm.prank(GUARDIAN);
        controller.pauseStrategy(_pick(s));
    }

    function warp(uint256 dt) external {
        vm.warp(vm.getBlockTimestamp() + bound(dt, 1 minutes, 30 hours));
    }

    function ownerUnwindAll() external {
        (bytes32 a, bytes32 b) = (idA, idB);
        if (vault.getExperiment(a).active) vault.unwind(a);
        if (vault.getExperiment(b).active) vault.unwind(b);
    }
}

/// forge-config: default.invariant.runs = 48
/// forge-config: default.invariant.depth = 64
/// forge-config: ci.invariant.runs = 64
/// forge-config: ci.invariant.depth = 96
contract VaultInvariantTest is StdInvariant, Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    VaultHandler h;
    EvidenceVault vault;
    EvidenceController controller;

    function setUp() public {
        h = new VaultHandler();
        vault = h.getVault();
        controller = h.getController();
        bytes4[] memory sels = new bytes4[](10);
        sels[0] = VaultHandler.flow.selector;
        sels[1] = VaultHandler.flipRegime.selector;
        sels[2] = VaultHandler.settle.selector;
        sels[3] = VaultHandler.managerAct.selector;
        sels[4] = VaultHandler.finalize.selector;
        sels[5] = VaultHandler.allocate.selector;
        sels[6] = VaultHandler.deallocate.selector;
        sels[7] = VaultHandler.warp.selector;
        sels[8] = VaultHandler.settle.selector; // weight settlement
        sels[9] = VaultHandler.guardianPause.selector;
        targetSelector(FuzzSelector({addr: address(h), selectors: sels}));
        targetContract(address(h));
    }

    function _bal(Currency c) internal view returns (uint256) {
        return MockERC20(Currency.unwrap(c)).balanceOf(address(vault));
    }

    /// INV-3: tokens held cover every earmark, and earmarks equal the sum of sleeve cash and controls.
    function invariant_reserveConservation() public view {
        assertGe(_bal(vault.currency0()), vault.earmarked0());
        assertGe(_bal(vault.currency1()), vault.earmarked1());
        (bytes32 a, bytes32 b) = h.ids();
        uint256 e0;
        uint256 e1;
        bytes32[2] memory ids = [a, b];
        for (uint256 i; i < 2; ++i) {
            EvidenceVault.Experiment memory e = vault.getExperiment(ids[i]);
            e0 += e.sleeves[0].cash0 + e.sleeves[1].cash0 + e.control0;
            e1 += e.sleeves[0].cash1 + e.sleeves[1].cash1 + e.control1;
        }
        assertEq(e0, vault.earmarked0());
        assertEq(e1, vault.earmarked1());
    }

    /// INV-1: entrusted book never exceeds the ceiling unless the strategy is flagged for de-risking.
    function invariant_capitalCeiling() public view {
        (bytes32 a, bytes32 b) = h.ids();
        bytes32[2] memory ids = [a, b];
        for (uint256 i; i < 2; ++i) {
            EvidenceController.Strategy memory s = controller.getStrategy(ids[i]);
            if (!s.needsSync) assertLe(s.treatmentBookWad + s.productionBookWad, s.capWad);
            assertEq(vault.getExperiment(ids[i]).sleeves[1].bookWad, s.productionBookWad);
        }
    }

    /// INV-6: the vault's epoch counter and the controller's evidence atoms advance in lockstep.
    function invariant_oneAtomPerEpoch() public view {
        (bytes32 a, bytes32 b) = h.ids();
        bytes32[2] memory ids = [a, b];
        for (uint256 i; i < 2; ++i) {
            EvidenceVault.Experiment memory e = vault.getExperiment(ids[i]);
            if (e.active && !e.stopped) assertEq(controller.getStrategy(ids[i]).epochsSettled + 1, e.epochId);
        }
    }

    /// INV-9: the vault's recorded sleeve positions are exactly the PoolManager positions under the expected salts.
    function invariant_saltBinding() public view {
        (bytes32 a, bytes32 b) = h.ids();
        bytes32[2] memory ids = [a, b];
        PoolKey memory key = vault.getPoolKey();
        for (uint256 i; i < 2; ++i) {
            EvidenceVault.Experiment memory e = vault.getExperiment(ids[i]);
            for (uint8 k; k < 2; ++k) {
                EvidenceVault.Position memory p = e.sleeves[k].pos;
                if (p.liquidity == 0) continue;
                (uint128 liq,,) = h.getPoolManager()
                    .getPositionInfo(key.toId(), address(vault), p.low, p.high, controller.expectedSalt(ids[i], k));
                assertEq(liq, p.liquidity);
            }
        }
    }

    /// INV-5: whatever state the evidence machinery is in, the owner can always fully exit.
    function invariant_exitAlwaysPossible() public {
        uint256 snap = vm.snapshotState();
        h.ownerUnwindAll();
        assertEq(vault.earmarked0(), 0);
        assertEq(vault.earmarked1(), 0);
        vm.revertToState(snap);
    }
}
