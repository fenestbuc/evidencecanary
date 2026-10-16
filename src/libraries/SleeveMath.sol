// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {FixedPointMathLib} from "solmate/src/utils/FixedPointMathLib.sol";

/// @notice Position decomposition at an externally supplied (oracle) price, using Uniswap core rounding.
library SleeveMath {
    error PriceOutOfRange();

    /// @notice sqrt(price0 / price1) in Q64.96, i.e. the pool price (token1 per token0) implied by two numeraire prices.
    function oracleSqrtPrice(uint256 price0Wad, uint256 price1Wad) internal pure returns (uint160) {
        if (price0Wad == 0 || price1Wad == 0) revert PriceOutOfRange();
        uint256 ratioX128 = FullMath.mulDiv(price0Wad, 1 << 128, price1Wad);
        uint256 sqrtX96 = FixedPointMathLib.sqrt(ratioX128) << 32;
        if (sqrtX96 < TickMath.MIN_SQRT_PRICE || sqrtX96 >= TickMath.MAX_SQRT_PRICE) revert PriceOutOfRange();
        return uint160(sqrtX96);
    }

    /// @notice Token amounts represented by `liquidity` in [low, high) at sqrt price `sqrtP` (rounded down).
    function principal(int24 low, int24 high, uint128 liquidity, uint160 sqrtP)
        internal
        pure
        returns (uint256 amount0, uint256 amount1)
    {
        if (liquidity == 0) return (0, 0);
        uint160 lower = TickMath.getSqrtPriceAtTick(low);
        uint160 upper = TickMath.getSqrtPriceAtTick(high);
        if (sqrtP <= lower) {
            amount0 = SqrtPriceMath.getAmount0Delta(lower, upper, liquidity, false);
        } else if (sqrtP < upper) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtP, upper, liquidity, false);
            amount1 = SqrtPriceMath.getAmount1Delta(lower, sqrtP, liquidity, false);
        } else {
            amount1 = SqrtPriceMath.getAmount1Delta(lower, upper, liquidity, false);
        }
    }
}
