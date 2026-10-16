// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/console2.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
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
import {EvidenceController} from "../src/EvidenceController.sol";
import {EvidenceVault} from "../src/EvidenceVault.sol";
import {EvidenceHook} from "../src/EvidenceHook.sol";
import {MockValuationOracle} from "../src/oracles/MockValuationOracle.sol";
import {IVaultCapGate} from "../src/interfaces/IVaultCapGate.sol";
import {IManagerStrategy} from "../src/interfaces/IManagerStrategy.sol";
import {NarrowStrategy, PatientStrategy} from "../src/strategies/RangeStrategy.sol";

/// @notice Testnet / local deployment of the full EvidenceCanary MVP with demo tokens and a MOCK oracle.
/// @dev Demo configuration: EPOCH_SECONDS (default 600) and CHALLENGE_SECONDS (default 1800) env vars.
///      The deployer is owner, guardian and both demo managers. Never deploy with real funds.
///      forge script script/DeployEvidenceCanary.s.sol --rpc-url <rpc> --broadcast
contract DeployEvidenceCanaryScript is EvidenceScriptBase {
    using PoolIdLibrary for PoolKey;

    int24 constant SPACING = 200;

    function run() external {
        _artifacts();
        uint64 epoch = uint64(vm.envOr("EPOCH_SECONDS", uint256(600)));
        uint64 challenge = uint64(vm.envOr("CHALLENGE_SECONDS", uint256(1800)));

        vm.startBroadcast();
        address me = msg.sender;
        (Currency c0, Currency c1) = _demoPair(me, 10_000_000 ether);
        _approveAll(c0);
        _approveAll(c1);
        MockValuationOracle oracle = new MockValuationOracle();
        EvidenceController controller = new EvidenceController(me, challenge);
        EvidenceVault vault = new EvidenceVault(poolManager, controller, oracle, c0, c1, epoch, epoch, 100);
        controller.setVault(address(vault));
        vm.stopBroadcast();

        bytes memory args = abi.encode(poolManager, controller, IVaultCapGate(address(vault)));
        (address mined, bytes32 salt) = HookMiner.find(
            CREATE2_FACTORY, uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG), type(EvidenceHook).creationCode, args
        );

        vm.startBroadcast();
        EvidenceHook hook = new EvidenceHook{salt: salt}(poolManager, controller, IVaultCapGate(address(vault)));
        require(address(hook) == mined, "hook address mismatch");
        vault.setHook(address(hook));
        PoolKey memory key = PoolKey(c0, c1, 10_000, SPACING, IHooks(address(hook)));
        poolManager.initialize(key, Constants.SQRT_PRICE_1_1);
        vault.setPool(key);
        oracle.set(uint64(block.timestamp), 1e18, 1e18);

        // Ordinary external LP (not gated by EvidenceCanary).
        {
            int24 lo = TickMath.minUsableTick(SPACING);
            int24 hi = TickMath.maxUsableTick(SPACING);
            (uint256 a0, uint256 a1) = LiquidityAmounts.getAmountsForLiquidity(
                Constants.SQRT_PRICE_1_1, TickMath.getSqrtPriceAtTick(lo), TickMath.getSqrtPriceAtTick(hi), 10_000e18
            );
            _mint(key, lo, hi, 10_000e18, a0 + 1, a1 + 1, me);
        }

        MockERC20(Currency.unwrap(c0)).approve(address(vault), 10_000 ether);
        MockERC20(Currency.unwrap(c1)).approve(address(vault), 10_000 ether);
        vault.seed(10_000 ether, 10_000 ether);

        NarrowStrategy narrow = new NarrowStrategy();
        PatientStrategy patient = new PatientStrategy();
        bytes32 poolId = PoolId.unwrap(key.toId());
        controller.setPoolAllowed(poolId, true);
        controller.setModuleAllowed(address(narrow), true);
        controller.setModuleAllowed(address(patient), true);
        bytes32 idA = controller.registerStrategy(_params(me, address(narrow), poolId));
        bytes32 idB = controller.registerStrategy(_params(me, address(patient), poolId));
        vault.activateCanary(idA, 2_000e18);
        vault.activateCanary(idB, 200e18);
        vm.stopBroadcast();

        console2.log("chainId", block.chainid);
        console2.log("PoolManager", address(poolManager));
        console2.log("EvidenceController", address(controller));
        console2.log("EvidenceVault", address(vault));
        console2.log("EvidenceHook", address(hook));
        console2.log("MockValuationOracle", address(oracle));
        console2.log("token0", Currency.unwrap(c0));
        console2.log("token1", Currency.unwrap(c1));
        console2.log("NarrowStrategy", address(narrow));
        console2.log("PatientStrategy", address(patient));
        console2.logBytes32(poolId);
        console2.logBytes32(idA);
        console2.logBytes32(idB);
    }

    function _params(address mgr, address module, bytes32 poolId)
        internal
        view
        returns (EvidenceController.RegisterParams memory)
    {
        return EvidenceController.RegisterParams({
            manager: mgr,
            module: module,
            poolId: poolId,
            benchmarkPolicyId: keccak256("matched-hold-control-v1"),
            riskEnvelopeHash: keccak256(abi.encode(IManagerStrategy(module).riskEnvelope())),
            version: 1
        });
    }
}
