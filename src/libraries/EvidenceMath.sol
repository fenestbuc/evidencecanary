// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Fixed-point sequential evidence for bounded benchmark-relative alpha.
/// @dev A null-calibrated e-process requires CONDITIONAL mean(x) <= 0 and
///      protocol-enforced, non-selective observations. This library alone cannot enforce those assumptions.
library EvidenceMath {
    uint256 internal constant WAD = 1e18;
    int256 internal constant ALPHA_BOUND_WAD = 3e17; // +/- 30 percentage points
    uint256 internal constant MAX_WEALTH_WAD = 1e30;
    uint256 internal constant LAMBDA_0 = 7e17;
    uint256 internal constant LAMBDA_1 = 85e16;
    uint256 internal constant LAMBDA_2 = 95e16;

    error ObservationOutOfRange();

    /// @notice Clamp benchmark-relative raw alpha and normalize to [-1, 1] WAD.
    function normalizeAlpha(int256 rawAlphaWad) internal pure returns (int256) {
        if (rawAlphaWad > ALPHA_BOUND_WAD) rawAlphaWad = ALPHA_BOUND_WAD;
        if (rawAlphaWad < -ALPHA_BOUND_WAD) rawAlphaWad = -ALPHA_BOUND_WAD;
        return (rawAlphaWad * int256(WAD)) / ALPHA_BOUND_WAD;
    }

    function initialWealth() internal pure returns (uint128[3] memory w) {
        w = [uint128(WAD), uint128(WAD), uint128(WAD)];
    }

    function update(uint128[3] memory plus, uint128[3] memory minus, int256 xWad)
        internal
        pure
        returns (uint128[3] memory newPlus, uint128[3] memory newMinus)
    {
        if (xWad < -int256(WAD) || xWad > int256(WAD)) revert ObservationOutOfRange();
        uint256[3] memory lambdas = [LAMBDA_0, LAMBDA_1, LAMBDA_2];
        for (uint256 i; i < 3; ++i) {
            int256 move = (int256(lambdas[i]) * xWad) / int256(WAD);
            uint256 posFactor = uint256(int256(WAD) + move);
            uint256 negFactor = uint256(int256(WAD) - move);
            // MAX_WEALTH * (1 + maxLambda) fits uint256, so ordinary multiplication is safe.
            uint256 p = uint256(plus[i]) * posFactor / WAD;
            uint256 n = uint256(minus[i]) * negFactor / WAD;
            if (p > MAX_WEALTH_WAD) p = MAX_WEALTH_WAD;
            if (n > MAX_WEALTH_WAD) n = MAX_WEALTH_WAD;
            newPlus[i] = uint128(p);
            newMinus[i] = uint128(n);
        }
    }

    function mixture(uint128[3] memory wealth) internal pure returns (uint256) {
        return (uint256(wealth[0]) + uint256(wealth[1]) + uint256(wealth[2])) / 3;
    }
}
