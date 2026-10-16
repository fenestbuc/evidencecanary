// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Trusted accounting boundary. The real vault must account for reserves,
///         ALL strategy sleeves and escrowed controls without double-counting.
interface IVaultNAV {
    function vaultNavWad() external view returns (uint256);
}
