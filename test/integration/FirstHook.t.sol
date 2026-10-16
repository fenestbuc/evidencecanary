// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Constants} from "@uniswap/v4-core/test/utils/Constants.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-core/test/utils/LiquidityAmounts.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {EasyPosm} from "../utils/libraries/EasyPosm.sol";
import {BaseTest} from "../utils/BaseTest.sol";
import {FirstHook} from "../../src/FirstHook.sol";

/// @notice Uniswap/v4-template fixture-dependent integration test.
/// @dev Copy this package into the pinned v4-template, retaining test/utils and lib submodules.
contract FirstHookIntegrationTest is BaseTest {
    using EasyPosm for IPositionManager;
    using PoolIdLibrary for PoolKey;

    function testRealPoolManagerInvokesBeforeAddLiquidity() public {
        deployArtifactsAndLabel();
        (Currency currency0, Currency currency1) = deployCurrencyPair();
        address hookAddress = address(uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG) ^ (0x4455 << 144));
        deployCodeTo("FirstHook.sol:FirstHook", abi.encode(poolManager), hookAddress);
        FirstHook hook = FirstHook(hookAddress);
        PoolKey memory key = PoolKey(currency0, currency1, 3000, 60, IHooks(hook));
        PoolId poolId = key.toId();
        poolManager.initialize(key, Constants.SQRT_PRICE_1_1);
        int24 lo = TickMath.minUsableTick(key.tickSpacing);
        int24 hi = TickMath.maxUsableTick(key.tickSpacing);
        uint128 liq = 100e18;
        (uint256 a0, uint256 a1) = LiquidityAmounts.getAmountsForLiquidity(
            Constants.SQRT_PRICE_1_1,
            TickMath.getSqrtPriceAtTick(lo),
            TickMath.getSqrtPriceAtTick(hi),
            liq
        );
        positionManager.mint(key, lo, hi, liq, a0 + 1, a1 + 1, address(this), block.timestamp, Constants.ZERO_BYTES);
        assertEq(hook.additions(poolId), 1, "beforeAddLiquidity was not invoked");
    }
}
