// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {Constants} from "@uniswap/v4-core/test/utils/Constants.sol";
import {LiquidityAmounts} from "@uniswap/v4-core/test/utils/LiquidityAmounts.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";

import {EasyPosm} from "../utils/libraries/EasyPosm.sol";
import {BaseTest} from "../utils/BaseTest.sol";
import {RangeLimitOrderHook} from "../../src/course/RangeLimitOrderHook.sol";

/// @notice Gate E: range limit-order hook against the REAL v4 PoolManager.
contract RangeLimitOrderHookTest is BaseTest {
    using EasyPosm for IPositionManager;
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    int24 constant SPACING = 60;

    Currency currency0;
    Currency currency1;
    PoolKey key;
    PoolKey plainKey; // identical pool without the hook, for "unaffected" comparisons
    PoolId poolId;
    RangeLimitOrderHook hook;
    PoolSwapTest swapper;
    PoolModifyLiquidityTest lp;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        deployArtifactsAndLabel();
        (currency0, currency1) = deployCurrencyPair();

        address flags = address(uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.AFTER_SWAP_FLAG) ^ (0x4466 << 144));
        deployCodeTo("RangeLimitOrderHook.sol:RangeLimitOrderHook", abi.encode(poolManager), flags);
        hook = RangeLimitOrderHook(flags);

        swapper = new PoolSwapTest(poolManager);
        lp = new PoolModifyLiquidityTest(poolManager);
        _approveAll(address(this), address(swapper));
        _approveAll(address(this), address(lp));

        key = PoolKey(currency0, currency1, 3000, SPACING, IHooks(hook));
        plainKey = PoolKey(currency0, currency1, 3000, SPACING, IHooks(address(0)));
        poolId = key.toId();
        poolManager.initialize(key, Constants.SQRT_PRICE_1_1);
        poolManager.initialize(plainKey, Constants.SQRT_PRICE_1_1);
        _addFullRange(key);
        _addFullRange(plainKey);

        address[2] memory users = [alice, bob];
        for (uint256 i; i < 2; i++) {
            MockERC20(Currency.unwrap(currency0)).mint(users[i], 1e30);
            MockERC20(Currency.unwrap(currency1)).mint(users[i], 1e30);
            _approveAll(users[i], address(hook));
        }
    }

    // ------------------------------------------------------------------ helpers

    function _approveAll(address owner, address spender) internal {
        vm.startPrank(owner);
        MockERC20(Currency.unwrap(currency0)).approve(spender, type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(spender, type(uint256).max);
        vm.stopPrank();
    }

    function _addFullRange(PoolKey memory k) internal {
        int24 lo = TickMath.minUsableTick(SPACING);
        int24 hi = TickMath.maxUsableTick(SPACING);
        uint128 liq = 100e18;
        (uint256 a0, uint256 a1) = LiquidityAmounts.getAmountsForLiquidity(
            Constants.SQRT_PRICE_1_1, TickMath.getSqrtPriceAtTick(lo), TickMath.getSqrtPriceAtTick(hi), liq
        );
        positionManager.mint(k, lo, hi, liq, a0 + 1, a1 + 1, address(this), block.timestamp, Constants.ZERO_BYTES);
    }

    /// @dev Exact-input swap with a huge budget, stopped by a price limit at `targetTick`.
    function _swapTo(PoolKey memory k, int24 targetTick) internal returns (BalanceDelta) {
        (, int24 tick,,) = poolManager.getSlot0(k.toId());
        bool zeroForOne = targetTick < tick;
        return swapper.swap(
            k,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -1e24,
                sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(targetTick)
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function _swapExactIn(PoolKey memory k, bool zeroForOne, int256 amountIn) internal returns (BalanceDelta) {
        return swapper.swap(
            k,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -amountIn,
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function _place(address user, int24 tickLower, bool zeroForOne, uint128 liq) internal returns (uint256 epoch) {
        vm.prank(user);
        epoch = hook.place(key, tickLower, zeroForOne, liq);
    }

    function _bal(Currency c, address who) internal view returns (uint256) {
        return MockERC20(Currency.unwrap(c)).balanceOf(who);
    }

    function _range(int24 tickLower) internal pure returns (uint160, uint160) {
        return (TickMath.getSqrtPriceAtTick(tickLower), TickMath.getSqrtPriceAtTick(tickLower + SPACING));
    }

    function _tick() internal view returns (int24 t) {
        (, t,,) = poolManager.getSlot0(poolId);
    }

    // ------------------------------------------------------------------ tests

    function test_permissionsMatchAddress() public view {
        Hooks.Permissions memory p = hook.getHookPermissions();
        assertTrue(p.afterInitialize && p.afterSwap);
        assertFalse(p.beforeSwap || p.beforeAddLiquidity || p.afterSwapReturnDelta);
        assertEq(hook.lastTick(poolId), 0);
    }

    function test_sellToken0_fillsWhenPriceCrossesAbove_andOwnerClaimsToken1() public {
        uint128 liq = 1e18;
        (uint160 sa, uint160 sb) = _range(120);
        uint256 a0Before = _bal(currency0, alice);
        uint256 epoch = _place(alice, 120, true, liq);

        uint256 deposited = a0Before - _bal(currency0, alice);
        assertApproxEqAbs(deposited, LiquidityAmounts.getAmount0ForLiquidity(sa, sb, liq), 1, "single-sided token0");
        assertEq(_bal(currency1, alice), 1e30, "no token1 pulled");

        _swapTo(key, 240); // price rises fully through [120,180)
        assertGe(_tick(), 180);
        (bool filled,,,,, uint256 t1) = hook.epochInfo(epoch);
        assertTrue(filled, "filled");
        assertEq(hook.currentEpoch(hook.orderKey(poolId, 120, true)), 0);

        uint256 principal1 = LiquidityAmounts.getAmount1ForLiquidity(sa, sb, liq);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.withdraw(epoch);
        assertEq(out0, 0, "no token0 left (fees were paid in token1)");
        assertEq(out1, t1);
        assertGe(out1 + 1, principal1, "at least the converted principal");
        // fees are 0.3% of the swap volume that traded through the order's liquidity
        assertApproxEqRel(out1, principal1, 0.004e18, "principal + small fee");
        assertGt(out1, deposited, "sold token0 above price 1 => more token1 than token0 given");

        vm.prank(alice);
        vm.expectRevert(RangeLimitOrderHook.NothingToClaim.selector);
        hook.withdraw(epoch);
    }

    function test_sellToken1_fillsWhenPriceCrossesBelow() public {
        uint128 liq = 2e18;
        (uint160 sa, uint160 sb) = _range(-180);
        uint256 epoch = _place(alice, -180, false, liq);
        _swapTo(key, -300);
        assertLt(_tick(), -180);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.withdraw(epoch);
        assertEq(out1, 0);
        assertApproxEqRel(out0, LiquidityAmounts.getAmount0ForLiquidity(sa, sb, liq), 0.004e18);
        assertGe(out0 + 1, LiquidityAmounts.getAmount0ForLiquidity(sa, sb, liq));
    }

    function test_cancelUncrossedOrder_returnsOriginalToken() public {
        uint256 b0 = _bal(currency0, alice);
        uint256 b1 = _bal(currency1, alice);
        uint256 epoch = _place(alice, 300, true, 5e18);
        assertLt(_bal(currency0, alice), b0);

        _swapExactIn(key, false, 0.01e18); // small move, nowhere near 300
        assertLt(_tick(), 300);

        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.cancel(epoch);
        assertEq(out1, 0);
        assertApproxEqAbs(_bal(currency0, alice), b0, 2, "token0 back within rounding");
        assertEq(_bal(currency1, alice), b1);
        assertGt(out0, 0);
        assertEq(hook.openEpochs(poolId), 0);

        vm.prank(alice);
        vm.expectRevert(RangeLimitOrderHook.NothingToClaim.selector);
        hook.cancel(epoch);
    }

    function test_revert_inRangeOrWrongSide() public {
        // tick = 0. Range [0,60) contains the price -> not single-sided for either direction.
        vm.startPrank(alice);
        vm.expectRevert(RangeLimitOrderHook.WrongSide.selector);
        hook.place(key, 0, true, 1e18);
        vm.expectRevert(RangeLimitOrderHook.WrongSide.selector);
        hook.place(key, 0, false, 1e18);
        // Selling token0 below price / selling token1 above price.
        vm.expectRevert(RangeLimitOrderHook.WrongSide.selector);
        hook.place(key, -120, true, 1e18);
        vm.expectRevert(RangeLimitOrderHook.WrongSide.selector);
        hook.place(key, 120, false, 1e18);
        vm.expectRevert(RangeLimitOrderHook.MisalignedTick.selector);
        hook.place(key, 130, true, 1e18);
        vm.expectRevert(RangeLimitOrderHook.ZeroLiquidity.selector);
        hook.place(key, 120, true, 0);
        vm.stopPrank();
    }

    function test_twoUsers_proRataSameRange() public {
        uint256 e1 = _place(alice, 60, true, 1e18);
        uint256 e2 = _place(bob, 60, true, 3e18);
        assertEq(e1, e2, "same epoch");
        _swapTo(key, 180);

        vm.prank(alice);
        (, uint256 a1) = hook.withdraw(e1);
        vm.prank(bob);
        (, uint256 b1) = hook.withdraw(e1);
        assertApproxEqAbs(b1, 3 * a1, 3, "bob gets 3x alice");
        (,,, uint128 liqLeft, uint256 t0, uint256 t1) = hook.epochInfo(e1);
        assertEq(liqLeft, 0);
        assertEq(t0, 0);
        assertEq(t1, 0, "fully distributed");

        // range is reusable: a new order at the same range opens a fresh epoch (fresh salt)
        _swapTo(key, -10);
        uint256 e3 = _place(alice, 60, true, 1e18);
        assertGt(e3, e1);
    }

    function test_partialCross_doesNotFill() public {
        uint256 epoch = _place(alice, 120, true, 1e18);
        _swapTo(key, 150); // inside [120,180)
        assertGe(_tick(), 120);
        assertLt(_tick(), 180);
        (bool filled,,,,,) = hook.epochInfo(epoch);
        assertFalse(filled);

        vm.prank(alice);
        vm.expectRevert(RangeLimitOrderHook.NotFilled.selector);
        hook.withdraw(epoch);

        // price comes back below the range: still not filled
        _swapTo(key, 0);
        (filled,,,,,) = hook.epochInfo(epoch);
        assertFalse(filled);

        // move into range again and cancel -> mixed tokens
        _swapTo(key, 150);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.cancel(epoch);
        assertGt(out0, 0);
        assertGt(out1, 0);
    }

    function test_filledOrderCannotBeCancelled() public {
        uint256 epoch = _place(alice, 60, true, 1e18);
        _swapTo(key, 200);
        vm.prank(alice);
        vm.expectRevert(RangeLimitOrderHook.AlreadyFilled.selector);
        hook.cancel(epoch);
    }

    function test_ordinarySwapAndLP_unaffected() public {
        // An order far away does not change an ordinary swap vs an identical hookless pool.
        _place(alice, 1200, true, 1e18);
        BalanceDelta d1 = _swapExactIn(key, false, 1e17);
        BalanceDelta d2 = _swapExactIn(plainKey, false, 1e17);
        assertEq(BalanceDelta.unwrap(d1), BalanceDelta.unwrap(d2), "same swap output");
        BalanceDelta d3 = _swapExactIn(key, true, 2e17);
        BalanceDelta d4 = _swapExactIn(plainKey, true, 2e17);
        assertEq(BalanceDelta.unwrap(d3), BalanceDelta.unwrap(d4), "same swap output (other way)");

        // Ordinary LP add/remove works on the hooked pool.
        ModifyLiquidityParams memory p =
            ModifyLiquidityParams({tickLower: -600, tickUpper: 600, liquidityDelta: 1e18, salt: 0});
        lp.modifyLiquidity(key, p, "");
        p.liquidityDelta = -1e18;
        lp.modifyLiquidity(key, p, "");
        assertEq(hook.openEpochs(poolId), 1, "order untouched");
    }

    function test_afterInitializeRecordsStartTick() public {
        PoolKey memory k2 = PoolKey(currency0, currency1, 500, 10, IHooks(hook));
        poolManager.initialize(k2, TickMath.getSqrtPriceAtTick(-777));
        assertEq(hook.lastTick(k2.toId()), -777);
    }

    // ------------------------------------------------------------------ fuzz

    /// @notice Conservation: hook balances always cover what is claimable; owners receive pro-rata.
    function testFuzz_conservation(uint128 liqA, uint128 liqB, bool zeroForOne, uint8 rangeIdx) public {
        liqA = uint128(bound(liqA, 1e9, 1e21));
        liqB = uint128(bound(liqB, 1e9, 1e21));
        int24 offset = int24(int256(uint256(bound(rangeIdx, 1, 5)))) * SPACING;
        int24 tl = zeroForOne ? offset : -offset - SPACING;

        uint256 e = _place(alice, tl, zeroForOne, liqA);
        _place(bob, tl, zeroForOne, liqB);
        _checkCovered(e);

        _swapTo(key, zeroForOne ? tl + 2 * SPACING : tl - SPACING);
        _withdrawBothAndCheck(e, zeroForOne, liqA, liqB);
    }

    function _withdrawBothAndCheck(uint256 e, bool zeroForOne, uint128 liqA, uint128 liqB) internal {
        (bool filled,,,, uint256 t0, uint256 t1) = hook.epochInfo(e);
        assertTrue(filled);
        _checkCovered(e);

        vm.prank(alice);
        (uint256 a0, uint256 a1) = hook.withdraw(e);
        _checkCovered(e);
        vm.prank(bob);
        (uint256 b0, uint256 b1) = hook.withdraw(e);
        _checkCovered(e);

        assertEq(a0 + b0, t0, "token0 fully distributed");
        assertEq(a1 + b1, t1, "token1 fully distributed");
        // proceeds are in the bought token only, split pro-rata within 1 wei
        if (zeroForOne) {
            assertEq(t0, 0);
            assertApproxEqAbs(a1, t1 * liqA / (uint256(liqA) + liqB), 1);
        } else {
            assertEq(t1, 0);
            assertApproxEqAbs(a0, t0 * liqA / (uint256(liqA) + liqB), 1);
        }
    }

    function _checkCovered(uint256 e) internal view {
        (,,,, uint256 t0, uint256 t1) = hook.epochInfo(e);
        assertGe(_bal(currency0, address(hook)), t0, "token0 covered");
        assertGe(_bal(currency1, address(hook)), t1, "token1 covered");
    }
}
