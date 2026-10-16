// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/console2.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Constants} from "@uniswap/v4-core/test/utils/Constants.sol";
import {LiquidityAmounts} from "@uniswap/v4-core/test/utils/LiquidityAmounts.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";

import {EvidenceScriptBase} from "./base/EvidenceScriptBase.sol";
import {FirstHook} from "../src/FirstHook.sol";

/// @notice Gate B: mine a beforeAddLiquidity-flagged address, deploy FirstHook via CREATE2, create a pool
///         with demo tokens and add liquidity so the hook is invoked by the real PoolManager.
/// @dev forge script script/DeployFirstHook.s.sol --rpc-url <rpc> --broadcast [--verify]
contract DeployFirstHookScript is EvidenceScriptBase {
    using PoolIdLibrary for PoolKey;

    function run() external {
        _artifacts();
        uint160 flags = uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG);
        bytes memory args = abi.encode(poolManager);
        (address mined, bytes32 salt) = HookMiner.find(CREATE2_FACTORY, flags, type(FirstHook).creationCode, args);

        vm.startBroadcast();
        address me = msg.sender;
        FirstHook hook = new FirstHook{salt: salt}(poolManager);
        require(address(hook) == mined, "hook address mismatch");
        (Currency c0, Currency c1) = _demoPair(me, 1_000_000 ether);
        _approveAll(c0);
        _approveAll(c1);
        PoolKey memory key = PoolKey(c0, c1, 3000, 60, IHooks(address(hook)));
        poolManager.initialize(key, Constants.SQRT_PRICE_1_1);
        int24 lo = TickMath.minUsableTick(60);
        int24 hi = TickMath.maxUsableTick(60);
        uint128 liq = 100e18;
        (uint256 a0, uint256 a1) = LiquidityAmounts.getAmountsForLiquidity(
            Constants.SQRT_PRICE_1_1, TickMath.getSqrtPriceAtTick(lo), TickMath.getSqrtPriceAtTick(hi), liq
        );
        _mint(key, lo, hi, liq, a0 + 1, a1 + 1, me);
        vm.stopBroadcast();

        require(hook.additions(key.toId()) == 1, "hook not invoked");
        console2.log("chainId", block.chainid);
        console2.log("PoolManager", address(poolManager));
        console2.log("FirstHook", address(hook));
        console2.log("token0", Currency.unwrap(c0));
        console2.log("token1", Currency.unwrap(c1));
        console2.logBytes32(PoolId.unwrap(key.toId()));
    }
}
