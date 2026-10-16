// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IManagerStrategy} from "../interfaces/IManagerStrategy.sol";

/// @notice Deterministic range policy shared by the two demo managers.
/// @dev Centres a range of `halfWidthSpacings` tick spacings on the oracle tick. Rebalances when the oracle tick
///      leaves the inner `triggerBps` fraction of the current range (10_000 = rebalance only once out of range).
///      Parameters are immutables, so they are part of the runtime code hash and therefore of the StrategyID.
abstract contract RangeStrategy is IManagerStrategy {
    int24 public immutable halfWidthSpacings;
    uint16 public immutable triggerBps;
    uint16 public immutable maxActions;

    constructor(int24 halfWidth, uint16 trigger, uint16 actions) {
        require(halfWidth > 0 && trigger > 0 && trigger <= 10_000 && actions > 0, "bad params");
        halfWidthSpacings = halfWidth;
        triggerBps = trigger;
        maxActions = actions;
    }

    function riskEnvelope() external view returns (RiskEnvelope memory e) {
        e.minWidth = 2 * halfWidthSpacings;
        e.maxWidth = 2 * halfWidthSpacings;
        e.maxActionsPerEpoch = maxActions;
    }

    function getAction(bytes32, bytes calldata context) external view returns (Action memory a) {
        (int24 tick, int24 spacing, int24 lower, int24 upper) = abi.decode(context, (int24, int24, int24, int24));
        int24 centre = _floor(tick, spacing);
        a.tickLower = centre - halfWidthSpacings * spacing;
        a.tickUpper = centre + halfWidthSpacings * spacing;
        if (lower == upper) {
            a.rebalance = true; // no position yet
            return a;
        }
        int24 inner = int24(int256((int256(upper - lower) * int256(uint256(triggerBps))) / 20_000));
        int24 mid = lower + (upper - lower) / 2;
        a.rebalance = tick < mid - inner || tick >= mid + inner;
    }

    function _floor(int24 tick, int24 spacing) private pure returns (int24 c) {
        c = tick / spacing;
        if (tick < 0 && tick % spacing != 0) c--;
        c *= spacing;
    }
}

/// @notice Manager A: narrow, active range (re-centres when price drifts out of the inner half of the range).
contract NarrowStrategy is RangeStrategy {
    constructor() RangeStrategy(2, 5_000, 4) {}
}

/// @notice Manager B: wide, patient range (re-centres only once price has left the range).
contract PatientStrategy is RangeStrategy {
    constructor() RangeStrategy(20, 10_000, 1) {}
}
