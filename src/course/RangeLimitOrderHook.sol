// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title RangeLimitOrderHook (UHI11 Week-2 course exercise, Gate E)
/// @notice Educational "range order" / limit-order hook. A user sells ONE token by depositing it as
///         single-sided liquidity in a one-tick-spacing range strictly on the far side of the current
///         price. When a swap pushes the price fully through that range, the position holds only the
///         other token; the hook then removes the liquidity in `afterSwap` (filling the order) and makes
///         the proceeds (other token + any accrued fees) claimable pro-rata by the order owners.
/// @dev Smaller, educational re-implementation of the idea in OpenZeppelin's
///      `lib/uniswap-hooks/src/general/LimitOrderHook.sol` (used as reference only; code is our own).
///      Differences: ERC20 currencies only, one position per epoch (salt = epoch id), no hook-data
///      plumbing, simple pro-rata accounting. NOT audited; deliberately separate from EvidenceCanary.
///      Known limitation: `afterSwap` walks every tick-spacing between the previous and new tick, so a
///      very large price move while orders are open costs gas linear in ticks crossed.
contract RangeLimitOrderHook is BaseHook, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using SafeERC20 for IERC20;

    /// @notice A batch of orders sharing one hook-owned position (same pool, range and direction).
    struct Epoch {
        bool filled;
        PoolKey key;
        int24 tickLower;
        bool zeroForOne;
        uint128 liquidityTotal; // liquidity still attributed to owners (decreases on cancel/withdraw)
        uint256 token0Total; // token0 held by the hook for this epoch (fees, then fill proceeds)
        uint256 token1Total; // token1 held by the hook for this epoch
        mapping(address => uint128) liquidity;
    }

    enum Action {
        Place,
        Cancel
    }

    error WrongSide();
    error ZeroLiquidity();
    error MisalignedTick();
    error AlreadyFilled();
    error NotFilled();
    error NothingToClaim();

    event Placed(address indexed owner, uint256 indexed epoch, int24 tickLower, bool zeroForOne, uint128 liquidity);
    event Filled(uint256 indexed epoch, uint256 amount0, uint256 amount1);
    event Canceled(address indexed owner, uint256 indexed epoch, uint256 amount0, uint256 amount1);
    event Withdrawn(address indexed owner, uint256 indexed epoch, uint256 amount0, uint256 amount1);

    /// @notice Tick observed after initialisation / the last swap, per pool.
    mapping(PoolId => int24) public lastTick;
    /// @notice Number of open (unfilled, non-empty) epochs per pool; lets afterSwap skip the tick walk.
    mapping(PoolId => uint256) public openEpochs;
    /// @notice Open epoch id for (pool, tickLower, zeroForOne); 0 = none.
    mapping(bytes32 => uint256) public currentEpoch;
    mapping(uint256 => Epoch) internal epochs;
    uint256 public nextEpoch = 1;

    constructor(IPoolManager manager) BaseHook(manager) {}

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.afterInitialize = true;
        p.afterSwap = true;
    }

    // ------------------------------------------------------------------ views

    function orderKey(PoolId id, int24 tickLower, bool zeroForOne) public pure returns (bytes32) {
        return keccak256(abi.encode(id, tickLower, zeroForOne));
    }

    function epochInfo(uint256 epoch)
        external
        view
        returns (bool filled, int24 tickLower, bool zeroForOne, uint128 liquidityTotal, uint256 t0, uint256 t1)
    {
        Epoch storage e = epochs[epoch];
        return (e.filled, e.tickLower, e.zeroForOne, e.liquidityTotal, e.token0Total, e.token1Total);
    }

    function liquidityOf(uint256 epoch, address owner) external view returns (uint128) {
        return epochs[epoch].liquidity[owner];
    }

    // ------------------------------------------------------------------ user actions

    /// @notice Place a limit order. zeroForOne=true sells token0 (range must be above the current tick);
    ///         zeroForOne=false sells token1 (range must be at/below the current tick).
    /// @return epoch The epoch id the order joined.
    function place(PoolKey calldata key, int24 tickLower, bool zeroForOne, uint128 liquidity)
        external
        returns (uint256 epoch)
    {
        if (liquidity == 0) revert ZeroLiquidity();
        if (tickLower % key.tickSpacing != 0) revert MisalignedTick();
        PoolId id = key.toId();
        (, int24 tick,,) = poolManager.getSlot0(id);
        // Single-sided iff the pool's tick is strictly below (token0 only) or at/above upper (token1 only).
        if (zeroForOne ? tick >= tickLower : tick < tickLower + key.tickSpacing) revert WrongSide();

        bytes32 k = orderKey(id, tickLower, zeroForOne);
        epoch = currentEpoch[k];
        if (epoch == 0) {
            epoch = nextEpoch++;
            currentEpoch[k] = epoch;
            openEpochs[id]++;
            Epoch storage fresh = epochs[epoch];
            fresh.key = key;
            fresh.tickLower = tickLower;
            fresh.zeroForOne = zeroForOne;
        }

        (uint256 fee0, uint256 fee1) = abi.decode(
            poolManager.unlock(abi.encode(Action.Place, epoch, msg.sender, int256(uint256(liquidity)))),
            (uint256, uint256)
        );
        Epoch storage e = epochs[epoch];
        // Fees credited when topping up an existing position belong to the epoch's earlier owners.
        e.token0Total += fee0;
        e.token1Total += fee1;
        e.liquidityTotal += liquidity;
        e.liquidity[msg.sender] += liquidity;
        emit Placed(msg.sender, epoch, tickLower, zeroForOne, liquidity);
    }

    /// @notice Cancel an unfilled order: removes the caller's liquidity and returns principal (which may be
    ///         partly converted if price sits inside the range) plus a pro-rata share of accrued fees.
    function cancel(uint256 epoch) external returns (uint256 amount0, uint256 amount1) {
        Epoch storage e = epochs[epoch];
        if (e.filled) revert AlreadyFilled();
        uint128 liq = e.liquidity[msg.sender];
        if (liq == 0) revert NothingToClaim();

        (uint256 p0, uint256 p1, uint256 f0, uint256 f1) = abi.decode(
            poolManager.unlock(abi.encode(Action.Cancel, epoch, msg.sender, -int256(uint256(liq)))),
            (uint256, uint256, uint256, uint256)
        );
        e.token0Total += f0;
        e.token1Total += f1;
        uint256 s0 = e.token0Total * liq / e.liquidityTotal;
        uint256 s1 = e.token1Total * liq / e.liquidityTotal;
        e.token0Total -= s0;
        e.token1Total -= s1;
        e.liquidityTotal -= liq;
        e.liquidity[msg.sender] = 0;
        if (e.liquidityTotal == 0) _closeEpoch(e);

        amount0 = p0 + s0;
        amount1 = p1 + s1;
        _pay(e.key.currency0, msg.sender, amount0);
        _pay(e.key.currency1, msg.sender, amount1);
        emit Canceled(msg.sender, epoch, amount0, amount1);
    }

    /// @notice Claim the caller's pro-rata share of a filled epoch's proceeds.
    function withdraw(uint256 epoch) external returns (uint256 amount0, uint256 amount1) {
        Epoch storage e = epochs[epoch];
        if (!e.filled) revert NotFilled();
        uint128 liq = e.liquidity[msg.sender];
        if (liq == 0) revert NothingToClaim();

        amount0 = e.token0Total * liq / e.liquidityTotal;
        amount1 = e.token1Total * liq / e.liquidityTotal;
        e.token0Total -= amount0;
        e.token1Total -= amount1;
        e.liquidityTotal -= liq;
        e.liquidity[msg.sender] = 0;

        _pay(e.key.currency0, msg.sender, amount0);
        _pay(e.key.currency1, msg.sender, amount1);
        emit Withdrawn(msg.sender, epoch, amount0, amount1);
    }

    // ------------------------------------------------------------------ PoolManager callbacks

    function unlockCallback(bytes calldata data) external onlyPoolManager returns (bytes memory) {
        (Action action, uint256 epoch, address user, int256 liquidityDelta) =
            abi.decode(data, (Action, uint256, address, int256));
        Epoch storage e = epochs[epoch];

        (BalanceDelta callerDelta, BalanceDelta fees) = _modify(e, epoch, liquidityDelta);
        // principal = callerDelta - fees (v4 folds accrued fees into the caller delta).
        int128 p0 = callerDelta.amount0() - fees.amount0();
        int128 p1 = callerDelta.amount1() - fees.amount1();

        if (action == Action.Place) {
            // Pull the single-sided principal from the user into the hook, then settle the net delta.
            if (p0 < 0) IERC20(Currency.unwrap(e.key.currency0)).safeTransferFrom(user, address(this), _abs(p0));
            if (p1 < 0) IERC20(Currency.unwrap(e.key.currency1)).safeTransferFrom(user, address(this), _abs(p1));
            _settleOrTake(e.key.currency0, callerDelta.amount0());
            _settleOrTake(e.key.currency1, callerDelta.amount1());
            return abi.encode(uint256(uint128(fees.amount0())), uint256(uint128(fees.amount1())));
        }
        _settleOrTake(e.key.currency0, callerDelta.amount0());
        _settleOrTake(e.key.currency1, callerDelta.amount1());
        return abi.encode(_abs(p0), _abs(p1), uint256(uint128(fees.amount0())), uint256(uint128(fees.amount1())));
    }

    function _afterInitialize(address, PoolKey calldata key, uint160, int24 tick) internal override returns (bytes4) {
        lastTick[key.toId()] = tick;
        return this.afterInitialize.selector;
    }

    function _afterSwap(address, PoolKey calldata key, SwapParams calldata, BalanceDelta, bytes calldata)
        internal
        override
        returns (bytes4, int128)
    {
        PoolId id = key.toId();
        (, int24 tickNow,,) = poolManager.getSlot0(id);
        int24 tickLast = lastTick[id];
        lastTick[id] = tickNow;
        if (openEpochs[id] == 0 || tickNow == tickLast) return (this.afterSwap.selector, 0);

        int24 s = key.tickSpacing;
        if (tickNow > tickLast) {
            // Price rose: sell-token0 orders whose whole range is now <= tickNow are filled.
            // Invariant: any such order still open has tickLower >= floor(tickLast).
            for (int24 tl = _floor(tickLast, s); tl + s <= tickNow; tl += s) {
                _tryFill(id, tl, true);
            }
        } else {
            // Price fell: sell-token1 orders with tickLower > tickNow are filled (tickLower <= tickLast).
            for (int24 tl = _floor(tickLast, s); tl > tickNow; tl -= s) {
                _tryFill(id, tl, false);
            }
        }
        return (this.afterSwap.selector, 0);
    }

    // ------------------------------------------------------------------ internals

    function _tryFill(PoolId id, int24 tickLower, bool zeroForOne) internal {
        bytes32 k = orderKey(id, tickLower, zeroForOne);
        uint256 epoch = currentEpoch[k];
        if (epoch == 0) return;
        Epoch storage e = epochs[epoch];
        // We are inside the swapper's unlock, so the hook can modify liquidity and take directly.
        (BalanceDelta callerDelta,) = _modify(e, epoch, -int256(uint256(e.liquidityTotal)));
        _settleOrTake(e.key.currency0, callerDelta.amount0());
        _settleOrTake(e.key.currency1, callerDelta.amount1());
        e.token0Total += uint128(callerDelta.amount0());
        e.token1Total += uint128(callerDelta.amount1());
        e.filled = true;
        _closeEpoch(e);
        emit Filled(epoch, e.token0Total, e.token1Total);
    }

    /// @dev Hook-owned position keyed by (hook, tickLower, tickUpper, salt = epoch id).
    function _modify(Epoch storage e, uint256 epoch, int256 liquidityDelta)
        internal
        returns (BalanceDelta callerDelta, BalanceDelta fees)
    {
        (callerDelta, fees) = poolManager.modifyLiquidity(
            e.key,
            ModifyLiquidityParams({
                tickLower: e.tickLower,
                tickUpper: e.tickLower + e.key.tickSpacing,
                liquidityDelta: liquidityDelta,
                salt: bytes32(epoch)
            }),
            ""
        );
    }

    function _closeEpoch(Epoch storage e) internal {
        PoolId id = e.key.toId();
        delete currentEpoch[orderKey(id, e.tickLower, e.zeroForOne)];
        openEpochs[id]--;
    }

    function _settleOrTake(Currency c, int128 delta) internal {
        if (delta < 0) {
            poolManager.sync(c);
            IERC20(Currency.unwrap(c)).safeTransfer(address(poolManager), _abs(delta));
            poolManager.settle();
        } else if (delta > 0) {
            poolManager.take(c, address(this), uint128(delta));
        }
    }

    function _pay(Currency c, address to, uint256 amount) internal {
        if (amount > 0) IERC20(Currency.unwrap(c)).safeTransfer(to, amount);
    }

    function _abs(int128 x) internal pure returns (uint256) {
        return x < 0 ? uint256(uint128(-x)) : uint256(uint128(x));
    }

    function _floor(int24 tick, int24 s) internal pure returns (int24 f) {
        f = tick / s;
        if (tick < 0 && tick % s != 0) f--;
        f *= s;
    }
}
