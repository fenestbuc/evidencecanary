// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Immutable manager strategy module. Its code hash and risk envelope are bound into the StrategyID.
/// @dev The vault applies the SAME returned action to treatment and production sleeves.
interface IManagerStrategy {
    struct Action {
        int24 tickLower;
        int24 tickUpper;
        bool rebalance;
    }

    struct RiskEnvelope {
        int24 minWidth;
        int24 maxWidth;
        uint16 maxActionsPerEpoch;
    }

    /// @param context abi.encode(int24 oracleTick, int24 tickSpacing, int24 currentLower, int24 currentUpper)
    function getAction(bytes32 strategyId, bytes calldata context) external view returns (Action memory);

    function riskEnvelope() external view returns (RiskEnvelope memory);
}
