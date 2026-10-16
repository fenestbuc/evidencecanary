// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IVaultNAV} from "./interfaces/IVaultNAV.sol";
import {IVaultCapGate} from "./interfaces/IVaultCapGate.sol";
import {IValuationOracle} from "./interfaces/IValuationOracle.sol";
import {IManagerStrategy} from "./interfaces/IManagerStrategy.sol";
import {EvidenceController} from "./EvidenceController.sol";
import {EvidenceMath} from "./libraries/EvidenceMath.sol";
import {SleeveMath} from "./libraries/SleeveMath.sol";

interface IERC20Exact {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

/// @notice Research vault for EvidenceCanary: custody, treatment / production sleeves, matched hold-control,
///         direct PoolManager unlock settlement and fixed-epoch evidence settlement for ONE v4 pool.
/// @dev Not audited. No depositor shares (owner-seeded demo funds only), no native ETH, no swap leg:
///      inventory a new range cannot absorb stays as idle sleeve cash. Valuation is an explicit external oracle;
///      positions are decomposed at the oracle-implied price so pool-spot manipulation cannot move measured NAV.
contract EvidenceVault is IVaultNAV, IVaultCapGate, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;
    using BalanceDeltaLibrary for BalanceDelta;

    uint8 public constant TREATMENT = 0;
    uint8 public constant PRODUCTION = 1;
    uint8 private constant OP_REMOVE_ALL = 0;
    uint8 private constant OP_POKE = 1;
    uint8 private constant OP_ADD_FROM_CASH = 2;
    uint8 private constant OP_ADD_FROM_RESERVE = 3;
    uint8 private constant OP_SWAP_TO_RANGE = 4;

    uint64 public constant MIN_EPOCH_LENGTH = 60;
    uint256 public constant MAX_ENROLLED = 16;
    uint256 private constant WAD = 1e18;

    address public immutable owner;
    IPoolManager public immutable manager;
    EvidenceController public immutable controller;
    IValuationOracle public immutable oracle;
    Currency public immutable currency0;
    Currency public immutable currency1;
    uint64 public immutable epochLength;
    uint64 public immutable maxOracleAge;
    int24 public immutable maxDeviationTicks;

    address public hook;
    PoolKey internal poolKey;
    bool public poolSet;

    struct Position {
        int24 low;
        int24 high;
        uint128 liquidity;
    }

    struct Sleeve {
        Position pos;
        uint256 cash0;
        uint256 cash1;
        uint256 bookWad;
    }

    struct Experiment {
        Sleeve[2] sleeves;
        uint256 control0;
        uint256 control1;
        uint256 startNavWad;
        bytes32 openValuationId;
        uint64 epochId;
        uint64 end;
        uint16 actions;
        bool active;
        bool stopped;
    }

    struct Op {
        uint8 kind;
        uint8 sleeve;
        int24 low;
        int24 high;
        uint128 liquidity;
        int24 refTick;
    }

    mapping(bytes32 => Experiment) private experiments;
    bytes32[] public enrolledIds;
    uint256 public activeCount;
    /// @dev Tokens held by the vault that belong to sleeve cash or matched controls (not free reserve).
    uint256 public earmarked0;
    uint256 public earmarked1;

    bytes32 private activeGrant;
    bool private locked;

    error Unauthorized();
    error BadInput();
    error PoolNotSet();
    error EpochNotEnded();
    error EpochEnded();
    error AlreadyActive();
    error NotActive();
    error InsufficientReserves();
    error InvalidCallback();
    error AccountingMismatch();
    error NonStandardToken();
    error StaleOracle();
    error PriceDeviation();
    error EnvelopeMismatch();
    error RangeOutsideEnvelope();
    error TooManyActions();
    error NothingToDo();
    error NotRequired();

    event Funded(uint256 amount0, uint256 amount1);
    event CanaryActivated(
        bytes32 indexed id, int24 low, int24 high, uint256 bookWad, uint256 control0, uint256 control1
    );
    event EpochOpened(bytes32 indexed id, uint64 epochId, uint64 end, uint256 startNavWad, bytes32 valuationId);
    event EpochSettled(
        bytes32 indexed id,
        uint64 epochId,
        bytes32 valuationId,
        uint256 treatmentNavWad,
        uint256 controlNavWad,
        int256 rawAlphaWad,
        int256 xWad
    );
    event StrategyExecuted(bytes32 indexed id, uint64 epochId, int24 low, int24 high);
    event ProductionAllocated(bytes32 indexed id, uint128 liquidity, uint256 bookWad);
    event ProductionDeallocated(bytes32 indexed id, uint256 amount0, uint256 amount1);
    event ExperimentStopped(bytes32 indexed id);
    event Unwound(bytes32 indexed id);

    constructor(
        IPoolManager m,
        EvidenceController c,
        IValuationOracle o,
        Currency a,
        Currency b,
        uint64 duration,
        uint64 oracleAge,
        int24 deviationTicks
    ) {
        if (
            address(m) == address(0) || address(c) == address(0) || address(o) == address(0)
                || Currency.unwrap(a) == address(0) || !(a < b) || duration < MIN_EPOCH_LENGTH || oracleAge == 0
                || deviationTicks <= 0
        ) revert BadInput();
        owner = msg.sender;
        manager = m;
        controller = c;
        oracle = o;
        currency0 = a;
        currency1 = b;
        epochLength = duration;
        maxOracleAge = oracleAge;
        maxDeviationTicks = deviationTicks;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    modifier guarded() {
        if (locked) revert Unauthorized();
        locked = true;
        _;
        locked = false;
    }

    // ------------------------------------------------------------------ setup

    function setHook(address h) external onlyOwner {
        if (hook != address(0) || h.code.length == 0) revert BadInput();
        hook = h;
    }

    function setPool(PoolKey calldata key) external onlyOwner {
        if (
            poolSet || hook == address(0) || address(key.hooks) != hook
                || Currency.unwrap(key.currency0) != Currency.unwrap(currency0)
                || Currency.unwrap(key.currency1) != Currency.unwrap(currency1)
        ) revert BadInput();
        poolKey = key;
        poolSet = true;
    }

    /// @notice Demo seed funding. No depositor shares; never deploy with third-party funds.
    function seed(uint256 a0, uint256 a1) external onlyOwner guarded {
        uint256 before0 = currency0.balanceOfSelf();
        uint256 before1 = currency1.balanceOfSelf();
        if (a0 > 0 && !IERC20Exact(Currency.unwrap(currency0)).transferFrom(msg.sender, address(this), a0)) {
            revert NonStandardToken();
        }
        if (a1 > 0 && !IERC20Exact(Currency.unwrap(currency1)).transferFrom(msg.sender, address(this), a1)) {
            revert NonStandardToken();
        }
        if (currency0.balanceOfSelf() != before0 + a0 || currency1.balanceOfSelf() != before1 + a1) {
            revert NonStandardToken();
        }
        emit Funded(a0, a1);
    }

    // ------------------------------------------------------------------ lifecycle

    /// @notice Open the treatment canary at the module's range and physically earmark the matched hold-control.
    function activateCanary(bytes32 id, uint128 liquidity) external onlyOwner guarded {
        if (!poolSet) revert PoolNotSet();
        Experiment storage e = experiments[id];
        if (e.active || liquidity == 0) revert AlreadyActive();
        if (enrolledIds.length >= MAX_ENROLLED) revert BadInput();
        controller.requireAddAuthorizedStrategy(id, _poolId());
        IManagerStrategy module = _module(id);
        IValuationOracle.Snapshot memory snap = _freshLatest();
        int24 oracleTick = _checkedOracleTick(snap);
        IManagerStrategy.Action memory action =
            module.getAction(id, abi.encode(oracleTick, poolKey.tickSpacing, int24(0), int24(0)));
        _validateRange(module, action.tickLower, action.tickUpper);

        e.active = true;
        Op[] memory ops = new Op[](1);
        ops[0] = Op(OP_ADD_FROM_RESERVE, TREATMENT, action.tickLower, action.tickUpper, liquidity, 0);
        (uint256 used0, uint256 used1) = _unlock(id, ops);

        uint256 book = _value(used0, used1, snap);
        e.sleeves[TREATMENT].bookWad = book;
        enrolledIds.push(id);
        ++activeCount;
        _openEpoch(id, e, snap, uint64(block.timestamp) + epochLength, 1);
        controller.reserveTreatment(id, book);
        emit CanaryActivated(id, action.tickLower, action.tickUpper, book, e.control0, e.control1);
    }

    /// @notice Manager-triggered action. The registered module decides the range; both sleeves are mirrored.
    function executeStrategy(bytes32 id) external guarded {
        Experiment storage e = experiments[id];
        if (!e.active || e.stopped) revert NotActive();
        EvidenceController.Strategy memory s = controller.getStrategy(id);
        if (msg.sender != s.manager) revert Unauthorized();
        if (block.timestamp >= e.end) revert EpochEnded(); // frozen until settle-and-roll
        controller.requireAddAuthorizedStrategy(id, _poolId());
        IManagerStrategy module = IManagerStrategy(s.module);
        if (e.actions >= module.riskEnvelope().maxActionsPerEpoch) revert TooManyActions();

        int24 oracleTick = _checkedOracleTick(_freshLatest());
        Sleeve storage t = e.sleeves[TREATMENT];
        IManagerStrategy.Action memory action =
            module.getAction(id, abi.encode(oracleTick, poolKey.tickSpacing, t.pos.low, t.pos.high));
        if (!action.rebalance) revert NothingToDo();
        _validateRange(module, action.tickLower, action.tickUpper);

        // Identical instruction for both sleeves: exit, swap inventory to the new range ratio, re-enter.
        uint8 sleeveCount = e.sleeves[PRODUCTION].pos.liquidity > 0 ? 2 : 1;
        Op[] memory ops = new Op[](3 * sleeveCount);
        for (uint8 k; k < sleeveCount; ++k) {
            ops[3 * k] = Op(OP_REMOVE_ALL, k, 0, 0, 0, 0);
            ops[3 * k + 1] = Op(OP_SWAP_TO_RANGE, k, action.tickLower, action.tickUpper, 0, oracleTick);
            ops[3 * k + 2] = Op(OP_ADD_FROM_CASH, k, action.tickLower, action.tickUpper, 0, 0);
        }
        _unlock(id, ops);
        ++e.actions;
        emit StrategyExecuted(id, e.epochId, action.tickLower, action.tickUpper);
    }

    /// @notice Permissionless, non-selective settlement: exactly one evidence atom per fixed epoch.
    function settleAndRoll(bytes32 id) external guarded {
        Experiment storage e = experiments[id];
        if (!e.active || e.stopped) revert NotActive();
        if (block.timestamp < e.end) revert EpochNotEnded();
        IValuationOracle.Snapshot memory close = oracle.at(e.end);
        if (close.timestamp != e.end || close.id == bytes32(0)) revert StaleOracle();

        _pokeAll(id);
        uint160 sqrtClose = SleeveMath.oracleSqrtPrice(close.price0Wad, close.price1Wad);
        (uint256 t0, uint256 t1) = _sleeveInventory(e.sleeves[TREATMENT], sqrtClose);
        uint256 navT = _value(t0, t1, close);
        uint256 navC = _value(e.control0, e.control1, close);
        int256 rawAlpha =
            (SafeCast.toInt256(navT) - SafeCast.toInt256(navC)) * int256(WAD) / SafeCast.toInt256(e.startNavWad);
        int256 x = EvidenceMath.normalizeAlpha(rawAlpha);
        uint64 epochId = e.epochId;
        controller.recordEpoch(id, epochId, x);
        emit EpochSettled(id, epochId, close.id, navT, navC, rawAlpha, x);

        // Roll: the next epoch's control is the treatment's end inventory, valued at the same snapshot.
        _releaseControl(e);
        EvidenceController.Strategy memory s = controller.getStrategy(id);
        if (s.retired || s.paused || navT == 0) {
            _stop(id, e);
            return;
        }
        if (currency0.balanceOfSelf() < earmarked0 + t0 || currency1.balanceOfSelf() < earmarked1 + t1) {
            _stop(id, e); // cannot fund a matched control: stop experimenting, never fake the benchmark
            return;
        }
        e.control0 = t0;
        e.control1 = t1;
        earmarked0 += t0;
        earmarked1 += t1;
        e.startNavWad = navT;
        e.openValuationId = close.id;
        e.epochId = epochId + 1;
        e.end += epochLength;
        e.actions = 0;
        emit EpochOpened(id, e.epochId, e.end, navT, close.id);
    }

    /// @notice Allocator adds production liquidity at the strategy's current range, within the evidence ceiling.
    function allocateProduction(bytes32 id, uint128 liquidity) external onlyOwner guarded {
        Experiment storage e = experiments[id];
        if (!e.active || e.stopped || liquidity == 0) revert NotActive();
        if (block.timestamp >= e.end) revert EpochEnded();
        IValuationOracle.Snapshot memory snap = _freshLatest();
        _checkedOracleTick(snap);
        Position memory t = e.sleeves[TREATMENT].pos;
        Op[] memory ops = new Op[](1);
        ops[0] = Op(OP_ADD_FROM_RESERVE, PRODUCTION, t.low, t.high, liquidity, 0);
        (uint256 used0, uint256 used1) = _unlock(id, ops);
        uint256 book = _value(used0, used1, snap);
        e.sleeves[PRODUCTION].bookWad += book;
        controller.reserveProduction(id, book); // reverts above the evidence ceiling
        emit ProductionAllocated(id, liquidity, book);
    }

    /// @notice Permissionless risk reduction: after a step-down / pause / retirement anyone can unwind production.
    function forceDeallocate(bytes32 id) external guarded {
        Experiment storage e = experiments[id];
        EvidenceController.Strategy memory s = controller.getStrategy(id);
        if (!(s.needsSync || s.paused || s.retired)) revert NotRequired();
        Sleeve storage p = e.sleeves[PRODUCTION];
        if (p.pos.liquidity == 0 && p.bookWad == 0 && p.cash0 == 0 && p.cash1 == 0) revert NothingToDo();
        _deallocateProduction(id, e);
    }

    /// @notice Full exit back to reserve. The owner may always exit; anyone may once the experiment is
    ///         stopped, paused or retired. No evidence state can block this path.
    function unwind(bytes32 id) external guarded {
        Experiment storage e = experiments[id];
        if (!e.active) revert NotActive();
        if (msg.sender != owner && !e.stopped) {
            EvidenceController.Strategy memory s = controller.getStrategy(id);
            if (!s.paused && !s.retired) revert Unauthorized();
        }
        _deallocateProduction(id, e);
        Sleeve storage t = e.sleeves[TREATMENT];
        if (t.pos.liquidity > 0) {
            Op[] memory ops = new Op[](1);
            ops[0] = Op(OP_REMOVE_ALL, TREATMENT, 0, 0, 0, 0);
            _unlock(id, ops);
        }
        _releaseControl(e);
        earmarked0 -= t.cash0;
        earmarked1 -= t.cash1;
        t.cash0 = 0;
        t.cash1 = 0;
        uint256 book = t.bookWad;
        t.bookWad = 0;
        e.active = false;
        e.stopped = true;
        --activeCount;
        if (book > 0) controller.releaseTreatment(id, book);
        emit Unwound(id);
    }

    // ------------------------------------------------------------------ v4 plumbing

    /// @inheritdoc IUnlockCallback
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(manager) || !locked) revert InvalidCallback();
        (bytes32 id, Op[] memory ops) = abi.decode(data, (bytes32, Op[]));
        Experiment storage e = experiments[id];
        PoolKey memory key = poolKey;
        int256[4] memory acc; // net0, net1, used0, used1
        for (uint256 i; i < ops.length; ++i) {
            _accumulate(acc, id, e.sleeves[ops[i].sleeve], ops[i], key);
        }
        _settle(key.currency0, acc[0]);
        _settle(key.currency1, acc[1]);
        if (currency0.balanceOfSelf() < earmarked0 || currency1.balanceOfSelf() < earmarked1) {
            revert InsufficientReserves();
        }
        return abi.encode(uint256(acc[2]), uint256(acc[3]));
    }

    function _accumulate(int256[4] memory acc, bytes32 id, Sleeve storage sl, Op memory op, PoolKey memory key)
        internal
    {
        (BalanceDelta d, uint256 u0, uint256 u1) = _applyOp(id, sl, op, key);
        acc[0] += d.amount0();
        acc[1] += d.amount1();
        acc[2] += SafeCast.toInt256(u0);
        acc[3] += SafeCast.toInt256(u1);
    }

    function _applyOp(bytes32 id, Sleeve storage sl, Op memory op, PoolKey memory key)
        internal
        returns (BalanceDelta d, uint256 used0, uint256 used1)
    {
        if (op.kind == OP_SWAP_TO_RANGE) return (_swapToRange(sl, op, key), 0, 0);
        bytes32 salt = controller.expectedSalt(id, op.sleeve);
        if (op.kind == OP_REMOVE_ALL || op.kind == OP_POKE) {
            if (sl.pos.liquidity == 0) return (d, 0, 0);
            int256 liqDelta = op.kind == OP_REMOVE_ALL ? -int256(uint256(sl.pos.liquidity)) : int256(0);
            (d,) = manager.modifyLiquidity(key, ModifyLiquidityParams(sl.pos.low, sl.pos.high, liqDelta, salt), "");
            if (op.kind == OP_REMOVE_ALL) sl.pos.liquidity = 0;
            _credit(sl, d);
            return (d, 0, 0);
        }
        uint128 liq = op.liquidity;
        if (op.kind == OP_ADD_FROM_CASH) {
            liq = _liquidityFromCash(key, op.low, op.high, sl.cash0, sl.cash1);
            if (liq == 0) {
                sl.pos = Position(op.low, op.high, 0);
                return (d, 0, 0);
            }
        }
        if (sl.pos.liquidity != 0 && (sl.pos.low != op.low || sl.pos.high != op.high)) revert BadInput();
        d = _grantedAdd(id, op, liq, salt, key);
        sl.pos = Position(op.low, op.high, sl.pos.liquidity + liq);
        uint256 owed0 = d.amount0() < 0 ? uint256(-int256(d.amount0())) : 0;
        uint256 owed1 = d.amount1() < 0 ? uint256(-int256(d.amount1())) : 0;
        if (op.kind == OP_ADD_FROM_RESERVE) return (d, owed0, owed1);
        if (owed0 > sl.cash0 || owed1 > sl.cash1) revert AccountingMismatch();
        sl.cash0 -= owed0;
        sl.cash1 -= owed1;
        earmarked0 -= owed0;
        earmarked1 -= owed1;
    }

    /// @dev Swap sleeve cash toward the token ratio of [op.low, op.high) at spot. Execution is bounded to
    ///      maxDeviationTicks around the oracle tick; fees and price impact are real costs borne by the sleeve.
    function _swapToRange(Sleeve storage sl, Op memory op, PoolKey memory key) internal returns (BalanceDelta d) {
        (uint160 spot,,,) = manager.getSlot0(key.toId());
        uint256 priceX96 = FullMath.mulDiv(spot, spot, 1 << 96);
        (uint256 u0, uint256 u1) = SleeveMath.principal(op.low, op.high, 1e18, spot);
        uint256 value1 = FullMath.mulDiv(sl.cash0, priceX96, 1 << 96) + sl.cash1;
        uint256 target0 = FullMath.mulDiv(value1, u0, FullMath.mulDiv(u0, priceX96, 1 << 96) + u1);
        bool zeroForOne = sl.cash0 > target0;
        uint256 amountIn = zeroForOne ? sl.cash0 - target0 : FullMath.mulDiv(target0 - sl.cash0, priceX96, 1 << 96);
        if (amountIn == 0 || amountIn * 1000 < value1) return d; // < 0.1% of sleeve value: not worth the cost
        if (!zeroForOne && amountIn > sl.cash1) amountIn = sl.cash1;
        uint160 limit =
            TickMath.getSqrtPriceAtTick(zeroForOne ? op.refTick - maxDeviationTicks : op.refTick + maxDeviationTicks);
        d = manager.swap(key, SwapParams(zeroForOne, -SafeCast.toInt256(amountIn), limit), "");
        int256 n0 = int256(sl.cash0) + d.amount0();
        int256 n1 = int256(sl.cash1) + d.amount1();
        if (n0 < 0 || n1 < 0) revert AccountingMismatch();
        earmarked0 = earmarked0 + uint256(n0) - sl.cash0;
        earmarked1 = earmarked1 + uint256(n1) - sl.cash1;
        sl.cash0 = uint256(n0);
        sl.cash1 = uint256(n1);
    }

    /// @dev One-shot grant: the hook only accepts this exact (strategy, sleeve, delta, salt) during this call.
    function _grantedAdd(bytes32 id, Op memory op, uint128 liq, bytes32 salt, PoolKey memory key)
        internal
        returns (BalanceDelta d)
    {
        int256 delta = int256(uint256(liq));
        activeGrant = keccak256(abi.encode(id, op.sleeve, delta, salt));
        (d,) = manager.modifyLiquidity(
            key, ModifyLiquidityParams(op.low, op.high, delta, salt), abi.encode(id, op.sleeve)
        );
        activeGrant = bytes32(0);
    }

    /// @inheritdoc IVaultCapGate
    function canAddLiquidity(bytes32 id, uint8 sleeve, int256 delta, bytes32 salt) external view returns (bool) {
        return
            msg.sender == hook && locked && delta > 0 && activeGrant == keccak256(abi.encode(id, sleeve, delta, salt));
    }

    // ------------------------------------------------------------------ views

    /// @notice Reserves + sleeve cash + controls + all vault-owned position principal at the latest oracle price.
    ///         Uncollected fees are excluded until realised.
    function vaultNavWad() external view returns (uint256 total) {
        IValuationOracle.Snapshot memory s = oracle.latest();
        uint160 sqrtP = SleeveMath.oracleSqrtPrice(s.price0Wad, s.price1Wad);
        uint256 a0 = currency0.balanceOfSelf();
        uint256 a1 = currency1.balanceOfSelf();
        for (uint256 i; i < enrolledIds.length; ++i) {
            Experiment storage e = experiments[enrolledIds[i]];
            if (!e.active) continue;
            for (uint8 k; k < 2; ++k) {
                (uint256 p0, uint256 p1) =
                    SleeveMath.principal(e.sleeves[k].pos.low, e.sleeves[k].pos.high, e.sleeves[k].pos.liquidity, sqrtP);
                a0 += p0;
                a1 += p1;
            }
        }
        total = _value(a0, a1, s);
    }

    function getExperiment(bytes32 id) external view returns (Experiment memory) {
        return experiments[id];
    }

    function getPoolKey() external view returns (PoolKey memory) {
        return poolKey;
    }

    /// @notice Treatment inventory (cash + principal) at the latest oracle price.
    function getTreatmentInventory(bytes32 id) external view returns (uint256 amount0, uint256 amount1) {
        IValuationOracle.Snapshot memory s = oracle.latest();
        return
            _sleeveInventory(experiments[id].sleeves[TREATMENT], SleeveMath.oracleSqrtPrice(s.price0Wad, s.price1Wad));
    }

    // ------------------------------------------------------------------ internals

    function _openEpoch(
        bytes32 id,
        Experiment storage e,
        IValuationOracle.Snapshot memory snap,
        uint64 end,
        uint64 epochId
    ) internal {
        uint160 sqrtP = SleeveMath.oracleSqrtPrice(snap.price0Wad, snap.price1Wad);
        (uint256 t0, uint256 t1) = _sleeveInventory(e.sleeves[TREATMENT], sqrtP);
        if (currency0.balanceOfSelf() < earmarked0 + t0 || currency1.balanceOfSelf() < earmarked1 + t1) {
            revert InsufficientReserves(); // the control basket must physically exist beside the LP principal
        }
        uint256 nav = _value(t0, t1, snap);
        if (nav == 0) revert BadInput();
        e.control0 = t0;
        e.control1 = t1;
        earmarked0 += t0;
        earmarked1 += t1;
        e.startNavWad = nav;
        e.openValuationId = snap.id;
        e.epochId = epochId;
        e.end = end;
        e.actions = 0;
        emit EpochOpened(id, epochId, end, nav, snap.id);
    }

    function _pokeAll(bytes32 id) internal {
        Op[] memory ops = new Op[](2);
        ops[0] = Op(OP_POKE, TREATMENT, 0, 0, 0, 0);
        ops[1] = Op(OP_POKE, PRODUCTION, 0, 0, 0, 0);
        _unlock(id, ops);
    }

    function _deallocateProduction(bytes32 id, Experiment storage e) internal {
        Sleeve storage p = e.sleeves[PRODUCTION];
        if (p.pos.liquidity > 0) {
            Op[] memory ops = new Op[](1);
            ops[0] = Op(OP_REMOVE_ALL, PRODUCTION, 0, 0, 0, 0);
            _unlock(id, ops);
        }
        uint256 c0 = p.cash0;
        uint256 c1 = p.cash1;
        earmarked0 -= c0;
        earmarked1 -= c1;
        p.cash0 = 0;
        p.cash1 = 0;
        uint256 book = p.bookWad;
        p.bookWad = 0;
        if (book > 0) controller.releaseProduction(id, book);
        emit ProductionDeallocated(id, c0, c1);
    }

    function _releaseControl(Experiment storage e) internal {
        earmarked0 -= e.control0;
        earmarked1 -= e.control1;
        e.control0 = 0;
        e.control1 = 0;
    }

    function _stop(bytes32 id, Experiment storage e) internal {
        e.stopped = true;
        emit ExperimentStopped(id);
    }

    function _unlock(bytes32 id, Op[] memory ops) internal returns (uint256 used0, uint256 used1) {
        (used0, used1) = abi.decode(manager.unlock(abi.encode(id, ops)), (uint256, uint256));
    }

    /// @dev Removal / poke proceeds (principal + fees) are credited to the sleeve's earmarked cash.
    function _credit(Sleeve storage sl, BalanceDelta d) internal {
        if (d.amount0() < 0 || d.amount1() < 0) revert AccountingMismatch();
        uint256 a0 = uint256(int256(d.amount0()));
        uint256 a1 = uint256(int256(d.amount1()));
        sl.cash0 += a0;
        sl.cash1 += a1;
        earmarked0 += a0;
        earmarked1 += a1;
    }

    function _settle(Currency token, int256 delta) internal {
        if (delta < 0) {
            uint256 amount = uint256(-delta);
            manager.sync(token);
            token.transfer(address(manager), amount);
            if (manager.settle() != amount) revert AccountingMismatch();
        } else if (delta > 0) {
            manager.take(token, address(this), uint256(delta));
        }
    }

    function _liquidityFromCash(PoolKey memory key, int24 low, int24 high, uint256 c0, uint256 c1)
        internal
        view
        returns (uint128)
    {
        (uint160 spot,,,) = manager.getSlot0(key.toId());
        // Two-wei haircut keeps PoolManager's round-up within the sleeve's own cash.
        return LiquidityAmounts.getLiquidityForAmounts(
            spot,
            TickMath.getSqrtPriceAtTick(low),
            TickMath.getSqrtPriceAtTick(high),
            c0 > 2 ? c0 - 2 : 0,
            c1 > 2 ? c1 - 2 : 0
        );
    }

    function _sleeveInventory(Sleeve storage sl, uint160 sqrtP) internal view returns (uint256 a0, uint256 a1) {
        (a0, a1) = SleeveMath.principal(sl.pos.low, sl.pos.high, sl.pos.liquidity, sqrtP);
        a0 += sl.cash0;
        a1 += sl.cash1;
    }

    function _freshLatest() internal view returns (IValuationOracle.Snapshot memory s) {
        s = oracle.latest();
        if (s.id == bytes32(0) || s.timestamp > block.timestamp || block.timestamp - s.timestamp > maxOracleAge) {
            revert StaleOracle();
        }
    }

    /// @dev Additions only happen when pool spot agrees with the external valuation (anti-sandwich guard).
    function _checkedOracleTick(IValuationOracle.Snapshot memory s) internal view returns (int24 oracleTick) {
        oracleTick = TickMath.getTickAtSqrtPrice(SleeveMath.oracleSqrtPrice(s.price0Wad, s.price1Wad));
        (, int24 spotTick,,) = manager.getSlot0(poolKey.toId());
        int24 diff = spotTick > oracleTick ? spotTick - oracleTick : oracleTick - spotTick;
        if (diff > maxDeviationTicks) revert PriceDeviation();
    }

    function _module(bytes32 id) internal view returns (IManagerStrategy module) {
        EvidenceController.Strategy memory s = controller.getStrategy(id);
        module = IManagerStrategy(s.module);
        if (keccak256(abi.encode(module.riskEnvelope())) != s.riskEnvelopeHash) revert EnvelopeMismatch();
    }

    function _validateRange(IManagerStrategy module, int24 low, int24 high) internal view {
        IManagerStrategy.RiskEnvelope memory env = module.riskEnvelope();
        int24 spacing = poolKey.tickSpacing;
        int24 width = high - low;
        if (
            low >= high || low % spacing != 0 || high % spacing != 0 || low < TickMath.minUsableTick(spacing)
                || high > TickMath.maxUsableTick(spacing) || width < env.minWidth * spacing
                || width > env.maxWidth * spacing
        ) revert RangeOutsideEnvelope();
    }

    function _poolId() internal view returns (bytes32) {
        return PoolId.unwrap(poolKey.toId());
    }

    function _value(uint256 a0, uint256 a1, IValuationOracle.Snapshot memory s) internal pure returns (uint256) {
        return FullMath.mulDiv(a0, s.price0Wad, WAD) + FullMath.mulDiv(a1, s.price1Wad, WAD);
    }
}
