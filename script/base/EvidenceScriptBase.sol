// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script} from "forge-std/Script.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {Deployers} from "test/utils/Deployers.sol";

/// @notice Shared plumbing: canonical v4 artifacts per chain (etched only on local anvil) and demo tokens.
abstract contract EvidenceScriptBase is Script, Deployers {
    function _etch(address target, bytes memory bytecode) internal override {
        if (block.chainid == 31337) {
            vm.rpc("anvil_setCode", string.concat('["', vm.toString(target), '","', vm.toString(bytecode), '"]'));
            vm.etch(target, bytecode); // keep the script's simulation fork consistent with the node
        } else {
            revert("Unsupported etch on this network");
        }
    }

    /// @dev Local anvil: broadcast real v4 deployments. Testnets: resolve canonical Uniswap v4 addresses.
    function _artifacts() internal {
        if (block.chainid == 31337) {
            vm.startBroadcast();
            deployArtifacts();
            vm.stopBroadcast();
        } else {
            deployArtifacts();
        }
    }

    /// @dev Demo-only test tokens minted to the broadcaster. Never represent real assets.
    function _demoPair(address to, uint256 amount) internal returns (Currency a, Currency b) {
        MockERC20 t0 = new MockERC20("EvidenceCanary Demo A", "ECDA", 18);
        MockERC20 t1 = new MockERC20("EvidenceCanary Demo B", "ECDB", 18);
        t0.mint(to, amount);
        t1.mint(to, amount);
        if (address(t0) > address(t1)) (t0, t1) = (t1, t0);
        a = Currency.wrap(address(t0));
        b = Currency.wrap(address(t1));
    }

    function _approveAll(Currency c) internal {
        MockERC20 t = MockERC20(Currency.unwrap(c));
        t.approve(address(permit2), type(uint256).max);
        t.approve(address(swapRouter), type(uint256).max);
        permit2.approve(address(t), address(positionManager), type(uint160).max, type(uint48).max);
    }

    /// @dev Script-safe PositionManager mint (no reliance on the ephemeral script address).
    function _mint(PoolKey memory key, int24 lo, int24 hi, uint256 liq, uint256 max0, uint256 max1, address to)
        internal
    {
        bytes memory actions = abi.encodePacked(
            uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP), uint8(Actions.SWEEP)
        );
        bytes[] memory params = new bytes[](4);
        params[0] = abi.encode(key, lo, hi, liq, max0, max1, to, bytes(""));
        params[1] = abi.encode(key.currency0, key.currency1);
        params[2] = abi.encode(key.currency0, to);
        params[3] = abi.encode(key.currency1, to);
        positionManager.modifyLiquidities(abi.encode(actions, params), block.timestamp + 3600);
    }
}
