// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseTest} from "../utils/BaseTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Constants} from "@uniswap/v4-core/test/utils/Constants.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {EvidenceController} from "../../src/EvidenceController.sol";
import {EvidenceHook} from "../../src/EvidenceHook.sol";
import {EvidenceVault} from "../../src/EvidenceVault.sol";
import {MockValuationOracle} from "../../src/oracles/MockValuationOracle.sol";
import {IVaultCapGate} from "../../src/interfaces/IVaultCapGate.sol";

contract FixedManagerModule {}

contract EvidenceVaultIntegrationTest is BaseTest {
    using PoolIdLibrary for PoolKey;
    Currency a;
    Currency b;
    PoolKey key;
    EvidenceController c;
    EvidenceVault v;
    EvidenceHook hook;
    MockValuationOracle valuation;
    FixedManagerModule module;
    bytes32 id;

    function setUp() public {
        deployArtifactsAndLabel();
        (a, b) = deployCurrencyPair();
        module = new FixedManagerModule();
        valuation = new MockValuationOracle();
        valuation.set(uint64(block.timestamp), 1e18, 1e18);
        c = new EvidenceController(address(this), 1 days);
        v = new EvidenceVault(poolManager, c, valuation, a, b, 5 minutes);
        c.setVault(address(v));
        address flags = address(uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG) ^ (0x4456 << 144));
        deployCodeTo("EvidenceHook.sol:EvidenceHook", abi.encode(poolManager, c, IVaultCapGate(v)), flags);
        hook = EvidenceHook(flags);
        v.setHook(address(hook));
        key = PoolKey(a, b, 3000, 60, IHooks(hook));
        poolManager.initialize(key, Constants.SQRT_PRICE_1_1);
        MockERC20(Currency.unwrap(a)).approve(address(v), 5_000 ether);
        MockERC20(Currency.unwrap(b)).approve(address(v), 5_000 ether);
        v.seed(5_000 ether, 5_000 ether);
        c.setPoolAllowed(PoolId.unwrap(key.toId()), true);
        c.setModuleAllowed(address(module), true);
        id = c.registerStrategy(
            EvidenceController.RegisterParams({
                manager: address(this),
                module: address(module),
                poolId: PoolId.unwrap(key.toId()),
                benchmarkPolicyId: keccak256("fixed-hold-v1"),
                riskEnvelopeHash: keccak256("single-range-no-rebalance"),
                version: 1
            })
        );
    }

    function _start() private {
        int24 low = TickMath.minUsableTick(key.tickSpacing);
        int24 high = TickMath.maxUsableTick(key.tickSpacing);
        v.activateCanary(id, key, low, high, 2 ether);
    }

    function testCanaryCreatesRealPositionAndMatchedControl() public {
        _start();
        EvidenceVault.Sleeve memory sl = v.getSleeve(id);
        assertTrue(sl.active);
        assertTrue(sl.control0 > 0);
        assertTrue(sl.control1 > 0);
        assertEq(address(hook.poolManager()), address(poolManager));
        EvidenceController.Strategy memory state = c.getStrategy(id);
        assertEq(state.treatmentBookWad, sl.bookWad);
        assertEq(v.lockedControl0(), sl.control0);
        assertEq(v.lockedControl1(), sl.control1);
    }

    function testOneEpochCannotBeDuplicatedAndAnyoneMayExitAfterSettlement() public {
        _start();
        vm.expectRevert(EvidenceVault.EpochNotEnded.selector);
        v.settleAndRoll(id);
        EvidenceVault.Sleeve memory sl = v.getSleeve(id);
        vm.warp(uint256(sl.end));
        valuation.set(sl.end, 1e18, 1e18);
        vm.prank(address(0xAA));
        v.settleAndRoll(id);
        EvidenceController.Strategy memory state = c.getStrategy(id);
        assertEq(state.epochsSettled, 1);
        vm.expectRevert(EvidenceVault.EpochNotEnded.selector);
        v.settleAndRoll(id);
        vm.prank(address(0xAA));
        v.unwindTreatment(id);
        assertEq(v.lockedControl0(), 0);
        assertEq(v.lockedControl1(), 0);
    }

    function testEarlyUnwindCannotCherryPickEpoch() public {
        _start();
        vm.prank(address(0xAA));
        vm.expectRevert(EvidenceVault.EpochNotEnded.selector);
        v.unwindTreatment(id);
    }

    function testNoFakeVaultGrant() public {
        assertFalse(v.canAddLiquidity(id, 0, 100, c.expectedSalt(id, 0)));
    }
}
