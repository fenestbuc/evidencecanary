// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Constants} from "@uniswap/v4-core/test/utils/Constants.sol";
import {LiquidityAmounts} from "@uniswap/v4-core/test/utils/LiquidityAmounts.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";

import {BaseTest} from "./BaseTest.sol";
import {EasyPosm} from "./libraries/EasyPosm.sol";
import {EvidenceController} from "../../src/EvidenceController.sol";
import {EvidenceHook} from "../../src/EvidenceHook.sol";
import {EvidenceVault} from "../../src/EvidenceVault.sol";
import {MockValuationOracle} from "../../src/oracles/MockValuationOracle.sol";
import {IVaultCapGate} from "../../src/interfaces/IVaultCapGate.sol";
import {IManagerStrategy} from "../../src/interfaces/IManagerStrategy.sol";
import {NarrowStrategy, PatientStrategy} from "../../src/strategies/RangeStrategy.sol";

/// @notice Real PoolManager + PositionManager fixture with one EvidenceCanary pool.
abstract contract EvidenceFixture is BaseTest {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using EasyPosm for IPositionManager;

    uint64 constant EPOCH = 1 hours;
    uint64 constant CHALLENGE = 1 days;
    uint256 constant SEED = 10_000 ether;
    int24 constant SPACING = 200;

    address constant MANAGER_A = address(0xA11CE);
    address constant MANAGER_B = address(0xB0B);
    address constant GUARDIAN = address(0x6A2D);
    address constant KEEPER = address(0xBEEF);
    address constant LP = address(0x1D);

    Currency c0;
    Currency c1;
    PoolKey key;
    EvidenceController controller;
    EvidenceVault vault;
    EvidenceHook hook;
    MockValuationOracle oracle;
    NarrowStrategy narrow;
    PatientStrategy patient;
    bytes32 idA;
    bytes32 idB;
    uint256 lpTokenId;

    function _deployEvidence() internal {
        deployArtifactsAndLabel();
        (c0, c1) = deployCurrencyPair();
        oracle = new MockValuationOracle();
        controller = new EvidenceController(GUARDIAN, CHALLENGE);
        vault = new EvidenceVault(poolManager, controller, oracle, c0, c1, EPOCH, 30 minutes, 100);
        controller.setVault(address(vault));
        address flags = address(uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG) ^ (0x4456 << 144));
        deployCodeTo("EvidenceHook.sol:EvidenceHook", abi.encode(poolManager, controller, IVaultCapGate(vault)), flags);
        hook = EvidenceHook(flags);
        vault.setHook(address(hook));
        key = PoolKey(c0, c1, 10_000, SPACING, IHooks(hook));
        poolManager.initialize(key, Constants.SQRT_PRICE_1_1);
        vault.setPool(key);
        _syncOracle();

        // An ordinary external LP provides deep full-range liquidity without any EvidenceCanary registration.
        _externalLp(10_000e18);

        MockERC20(Currency.unwrap(c0)).approve(address(vault), SEED);
        MockERC20(Currency.unwrap(c1)).approve(address(vault), SEED);
        vault.seed(SEED, SEED);

        narrow = new NarrowStrategy();
        patient = new PatientStrategy();
        controller.setPoolAllowed(PoolId.unwrap(key.toId()), true);
        controller.setModuleAllowed(address(narrow), true);
        controller.setModuleAllowed(address(patient), true);
        idA = controller.registerStrategy(_params(MANAGER_A, address(narrow), 1));
        idB = controller.registerStrategy(_params(MANAGER_B, address(patient), 1));
    }

    function _params(address mgr, address module, uint64 version)
        internal
        view
        returns (EvidenceController.RegisterParams memory)
    {
        return EvidenceController.RegisterParams({
            manager: mgr,
            module: module,
            poolId: PoolId.unwrap(key.toId()),
            benchmarkPolicyId: keccak256("matched-hold-control-v1"),
            riskEnvelopeHash: keccak256(abi.encode(IManagerStrategy(module).riskEnvelope())),
            version: version
        });
    }

    function _externalLp(uint128 liquidity) internal returns (uint256 tokenId) {
        int24 lo = TickMath.minUsableTick(SPACING);
        int24 hi = TickMath.maxUsableTick(SPACING);
        (uint160 sqrtP,,,) = poolManager.getSlot0(key.toId());
        (uint256 a0, uint256 a1) = LiquidityAmounts.getAmountsForLiquidity(
            sqrtP, TickMath.getSqrtPriceAtTick(lo), TickMath.getSqrtPriceAtTick(hi), liquidity
        );
        (tokenId,) = positionManager.mint(
            key, lo, hi, liquidity, a0 + 1, a1 + 1, address(this), block.timestamp, Constants.ZERO_BYTES
        );
        lpTokenId = tokenId;
    }

    /// @dev Mock valuation that tracks pool spot (token1 numeraire). Test-only.
    function _syncOracle() internal {
        (uint160 sqrtP,,,) = poolManager.getSlot0(key.toId());
        uint256 priceX96 = FullMath.mulDiv(sqrtP, sqrtP, 1 << 96);
        oracle.set(uint64(vm.getBlockTimestamp()), FullMath.mulDiv(priceX96, 1e18, 1 << 96), 1e18);
    }

    function _closeOracle(uint64 at) internal {
        (uint160 sqrtP,,,) = poolManager.getSlot0(key.toId());
        uint256 priceX96 = FullMath.mulDiv(sqrtP, sqrtP, 1 << 96);
        oracle.set(at, FullMath.mulDiv(priceX96, 1e18, 1 << 96), 1e18);
    }

    function _swap(bool zeroForOne, uint256 amountIn) internal {
        swapRouter.swapExactTokensForTokens({
            amountIn: amountIn,
            amountOutMin: 0,
            zeroForOne: zeroForOne,
            poolKey: key,
            hookData: Constants.ZERO_BYTES,
            receiver: address(this),
            deadline: type(uint256).max
        });
    }

    /// @dev Warp to the epoch end, publish the close snapshot there, and settle as an unrelated keeper.
    function _settle(bytes32 id) internal {
        EvidenceVault.Experiment memory e = vault.getExperiment(id);
        if (vm.getBlockTimestamp() < e.end) vm.warp(e.end);
        _closeOracle(e.end);
        vm.prank(KEEPER);
        vault.settleAndRoll(id);
        _syncOracle();
    }

    function _canaryLiquidity() internal pure returns (uint128) {
        return 2_000e18; // ~40 ether per side in the narrow +/-400 tick range at 1:1; inside the 0.5% canary cap
    }

    /// @dev Synthetic two-way flow through the current price: fees accrue, price returns near its start.
    ///      This is scripted demo flow, NOT evidence of organic market alpha.
    function _washRoundTrips(uint256 n, uint256 amount) internal {
        for (uint256 i; i < n; ++i) {
            uint256 b1 = MockERC20(Currency.unwrap(c1)).balanceOf(address(this));
            _swap(true, amount);
            uint256 got = MockERC20(Currency.unwrap(c1)).balanceOf(address(this)) - b1;
            _swap(false, got);
        }
    }

    /// @dev Move pool spot to (approximately) `targetTick` with swaps sized from active liquidity.
    function _moveTo(int24 targetTick) internal {
        uint160 target = TickMath.getSqrtPriceAtTick(targetTick);
        for (uint256 i; i < 12; ++i) {
            (uint160 sqrtP, int24 tick,,) = poolManager.getSlot0(key.toId());
            int24 gap = tick > targetTick ? tick - targetTick : targetTick - tick;
            if (gap < 20) break;
            uint256 liq = poolManager.getLiquidity(key.toId());
            if (sqrtP < target) {
                _swap(false, FullMath.mulDiv(liq, target - sqrtP, 1 << 96)); // buy token0 with token1
            } else {
                _swap(true, FullMath.mulDiv(liq, (uint256(sqrtP) - target) << 96, uint256(sqrtP) * target));
            }
        }
    }

    function _tier(bytes32 id) internal view returns (EvidenceController.Tier) {
        return controller.getStrategy(id).activeTier;
    }
}
