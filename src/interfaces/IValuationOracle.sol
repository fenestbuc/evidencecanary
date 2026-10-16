// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice An external closing-window valuation source, not the traded pool spot.
/// @dev Both prices expressed in the same 1e18-scaled numeraire per raw token unit.
/// For example, a token with 18 decimals and $1 price has priceWad=1e18.
interface IValuationOracle {
    struct Snapshot {
        bytes32 id;
        uint64 timestamp;
        uint256 price0Wad;
        uint256 price1Wad;
    }
    function latest() external view returns (Snapshot memory);
    function at(uint64 targetTimestamp) external view returns (Snapshot memory);
}
