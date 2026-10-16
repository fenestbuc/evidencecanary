// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Authorization boundary for a future direct-PoolManager EvidenceVault.
/// @dev The vault MUST bind grants to book capital and one-time settlement operations;
///      never trust an arbitrary manager-supplied amount or hookData alone.
interface IVaultCapGate {
    function canAddLiquidity(bytes32 strategyId, uint8 sleeve, int256 liquidityDelta, bytes32 salt)
        external
        view
        returns (bool);
}
