// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {EvidenceController} from "./EvidenceController.sol";
import {IVaultCapGate} from "./interfaces/IVaultCapGate.sol";

/// @notice Minimal hook gate: protects ONLY protocol-owned vault liquidity additions.
/// @dev External LPs remain permissionless. Removal is NEVER hooked.
///      NOT SAFE to use with a vault unless canAddLiquidity binds capital to a one-shot action.
contract EvidenceHook is BaseHook {
    using PoolIdLibrary for PoolKey;

    EvidenceController public immutable controller;
    IVaultCapGate public immutable evidenceVault;

    error InvalidLiquidityAdd();
    error UnauthorizedSleeve();
    error MissingAssignment();

    constructor(IPoolManager manager, EvidenceController c, IVaultCapGate v) BaseHook(manager) {
        controller = c;
        evidenceVault = v;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeAddLiquidity = true;
    }

    function _beforeAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata hookData
    ) internal view override returns (bytes4) {
        // Do not gate or censor ordinary external LPs.
        if (sender != address(evidenceVault)) return IHooks.beforeAddLiquidity.selector;
        if (params.liquidityDelta <= 0) revert InvalidLiquidityAdd();

        (bytes32 strategyId, uint8 sleeve) = abi.decode(hookData, (bytes32, uint8));
        if (sleeve > 1) revert UnauthorizedSleeve();
        controller.requireAddAuthorizedStrategy(strategyId, PoolId.unwrap(key.toId()));
        controller.requireExpectedSalt(strategyId, sleeve, params.salt);
        if (!evidenceVault.canAddLiquidity(strategyId, sleeve, params.liquidityDelta, params.salt)) {
            revert MissingAssignment();
        }
        return IHooks.beforeAddLiquidity.selector;
    }
}
