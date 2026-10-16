// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";

import {IVaultNAV} from "./interfaces/IVaultNAV.sol";
import {IVaultCapGate} from "./interfaces/IVaultCapGate.sol";
import {IValuationOracle} from "./interfaces/IValuationOracle.sol";
import {EvidenceController} from "./EvidenceController.sol";

interface IERC20Exact {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address who) external view returns (uint256);
}

/// @notice Research-only direct-PoolManager vault, one canary position per strategy.
/// @dev No native ETH, production sleeves, strategy rebalances, arbitrary callbacks or real oracle.
///      Not audited. Implements true PoolManager unlock/settle, physical hold-control and one-use grant.
contract EvidenceVault is IVaultNAV, IVaultCapGate {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;
    using BalanceDeltaLibrary for BalanceDelta;

    uint64 public immutable epochLength;
    uint64 public constant MIN_EPOCH_LENGTH = 60;
    uint256 private constant WAD = 1e18;
    uint256 private constant MAX_STRATEGIES = 4;

    address public immutable owner;
    IPoolManager public immutable manager;
    EvidenceController public immutable controller;
    IValuationOracle public immutable oracle;
    Currency public immutable currency0;
    Currency public immutable currency1;
    address public hook;

    struct Sleeve {
        bytes32 strategyId;
        PoolKey key;
        int24 low;
        int24 high;
        uint128 liquidity;
        uint256 fees0;
        uint256 fees1;
        uint256 bookWad;
        uint64 epochId;
        uint64 opened;
        uint64 end;
        uint256 control0;
        uint256 control1;
        uint256 startNavWad;
        bool active;
    }
    mapping(bytes32 => Sleeve) private sleeves;
    bytes32[] public enrolledIds;
    uint256 public lockedControl0;
    uint256 public lockedControl1;
    bytes32 private activeGrant;
    bool private locked;

    error Unauthorized();
    error BadInput();
    error EpochNotEnded();
    error StrategyAlreadyActive();
    error InsufficientReserves();
    error InvalidCallback();
    error AccountingMismatch();
    error NonStandardToken();

    event Funded(uint256 amount0, uint256 amount1);
    event TreatmentOpened(bytes32 indexed id, uint64 epochId, uint256 control0, uint256 control1, uint256 bookWad);
    event EpochSettled(bytes32 indexed id, uint64 epochId, bytes32 valuationId, int256 xWad);
    event TreatmentUnwound(bytes32 indexed id, uint256 amount0, uint256 amount1);

    constructor(IPoolManager m, EvidenceController c, IValuationOracle o, Currency a, Currency b, uint64 duration) {
        if (
            address(m) == address(0) || address(c) == address(0) || address(o) == address(0)
                || Currency.unwrap(a) == address(0) || !(a < b) || duration < MIN_EPOCH_LENGTH
        ) revert BadInput();
        owner = msg.sender;
        manager = m;
        controller = c;
        oracle = o;
        currency0 = a;
        currency1 = b;
        epochLength = duration;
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

    function setHook(address h) external onlyOwner {
        if (hook != address(0) || h.code.length == 0) revert BadInput();
        hook = h;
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

    /// @notice Vault NAV includes held reserves plus active liquidity principal, excludes pending fees until collected.
    function vaultNavWad() external view returns (uint256 total) {
        IValuationOracle.Snapshot memory s = oracle.latest();
        total = _value(currency0.balanceOfSelf(), currency1.balanceOfSelf(), s);
        for (uint256 i; i < enrolledIds.length; ++i) {
            Sleeve storage sl = sleeves[enrolledIds[i]];
            if (!sl.active) continue;
            (uint256 a0, uint256 a1) = _positionAmounts(sl);
            total += _value(a0, a1, s);
        }
    }

    function getSleeve(bytes32 id) external view returns (Sleeve memory) {
        return sleeves[id];
    }

    /// @notice Called by the hook only *during* a vault-originating manager unlock.
    function canAddLiquidity(bytes32 id, uint8 sleeve, int256 delta, bytes32 salt) external view returns (bool) {
        return msg.sender == hook && locked && sleeve == 0 && delta > 0
            && activeGrant == keccak256(abi.encode(id, sleeve, delta, salt));
    }

    /// @notice First fixed epoch starts with matched control physically held outside the LP position.
    function activateCanary(bytes32 id, PoolKey calldata key, int24 low, int24 high, uint128 liq)
        external
        onlyOwner
        guarded
    {
        if (
            hook == address(0) || address(key.hooks) != hook
                || Currency.unwrap(key.currency0) != Currency.unwrap(currency0)
                || Currency.unwrap(key.currency1) != Currency.unwrap(currency1) || liq == 0 || low >= high
        ) revert BadInput();
        if (enrolledIds.length >= MAX_STRATEGIES || sleeves[id].active) revert StrategyAlreadyActive();
        controller.requireAddAuthorizedStrategy(id, PoolId.unwrap(key.toId()));
        IValuationOracle.Snapshot memory open = oracle.latest();
        if (open.id == bytes32(0) || block.timestamp - open.timestamp > epochLength) revert BadInput();
        bytes32 salt = controller.expectedSalt(id, 0);
        activeGrant = keccak256(abi.encode(id, uint8(0), int256(uint256(liq)), salt));
        ModifyLiquidityParams memory p = ModifyLiquidityParams(low, high, int256(uint256(liq)), salt);
        bytes memory answer = manager.unlock(abi.encode(key, p, id));
        (uint256 consumed0, uint256 consumed1) = abi.decode(answer, (uint256, uint256));
        activeGrant = bytes32(0);
        if (consumed0 == 0 && consumed1 == 0) revert BadInput();
        uint256 book = _value(consumed0, consumed1, open);
        if (
            book == 0 || currency0.balanceOfSelf() < lockedControl0 + consumed0
                || currency1.balanceOfSelf() < lockedControl1 + consumed1
        ) {
            revert InsufficientReserves(); // the equal control basket must exist independently of LP principal
        }
        Sleeve storage sl = sleeves[id];
        sl.strategyId = id;
        sl.key = key;
        sl.low = low;
        sl.high = high;
        sl.liquidity = liq;
        sl.bookWad = book;
        sl.control0 = consumed0;
        sl.control1 = consumed1;
        sl.startNavWad = book;
        sl.epochId = 1;
        sl.opened = uint64(block.timestamp);
        sl.end = uint64(block.timestamp) + epochLength;
        sl.active = true;
        lockedControl0 += consumed0;
        lockedControl1 += consumed1;
        enrolledIds.push(id);
        controller.reserveTreatment(id, book);
        emit TreatmentOpened(id, sl.epochId, consumed0, consumed1, book);
    }

    /// @notice Unlock callback from the actual v4 singleton; all deltas net to zero.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(manager) || !locked) revert InvalidCallback();
        (PoolKey memory key, ModifyLiquidityParams memory p, bytes32 id) =
            abi.decode(data, (PoolKey, ModifyLiquidityParams, bytes32));
        bool adding = p.liquidityDelta > 0;
        if (adding) {
            if (activeGrant != keccak256(abi.encode(id, uint8(0), p.liquidityDelta, p.salt))) revert InvalidCallback();
        } else {
            Sleeve storage sl = sleeves[id];
            if (
                !sl.active || p.salt != controller.expectedSalt(id, 0) || p.tickLower != sl.low
                    || p.tickUpper != sl.high || PoolId.unwrap(key.toId()) != PoolId.unwrap(sl.key.toId())
            ) {
                revert InvalidCallback();
            }
        }
        (BalanceDelta delta,) = manager.modifyLiquidity(key, p, adding ? abi.encode(id, uint8(0)) : bytes(""));
        int128 a = delta.amount0();
        int128 b = delta.amount1();
        _settle(key.currency0, a);
        _settle(key.currency1, b);
        return
            abi.encode(
                a < 0 ? uint256(-int256(a)) : uint256(int256(a)), b < 0 ? uint256(-int256(b)) : uint256(int256(b))
            );
    }

    function _settle(Currency token, int128 delta) internal {
        if (delta < 0) {
            uint256 amount = uint256(-int256(delta));
            manager.sync(token);
            token.transfer(address(manager), amount);
            if (manager.settle() != amount) revert AccountingMismatch();
        } else if (delta > 0) {
            manager.take(token, address(this), uint256(int256(delta)));
        }
    }

    /// @notice Anyone can close a finished period; one atomic evidence update per epoch.
    /// No manager-chosen evidence value, terminal snapshot, or skipped epoch.
    function settleAndRoll(bytes32 id) external guarded {
        Sleeve storage sl = sleeves[id];
        if (!sl.active || block.timestamp < sl.end) revert EpochNotEnded();
        IValuationOracle.Snapshot memory close = oracle.at(sl.end);
        if (close.timestamp != sl.end || close.id == bytes32(0)) revert BadInput();
        // Poke the position to crystallize fees into actual ERC20 balances before scoring.
        bytes memory output = manager.unlock(
            abi.encode(sl.key, ModifyLiquidityParams(sl.low, sl.high, 0, controller.expectedSalt(id, 0)), id)
        );
        (uint256 fees0, uint256 fees1) = abi.decode(output, (uint256, uint256));
        sl.fees0 += fees0;
        sl.fees1 += fees1;
        (uint256 p0, uint256 p1) = _positionAmounts(sl);
        uint256 treatmentNav = _value(p0 + sl.fees0, p1 + sl.fees1, close);
        uint256 controlNav = _value(sl.control0, sl.control1, close);
        if (sl.startNavWad == 0) revert BadInput();
        int256 alpha = (int256(treatmentNav) - int256(controlNav)) * int256(WAD) / int256(sl.startNavWad);
        if (alpha > int256(3e17)) alpha = int256(3e17);
        if (alpha < -int256(3e17)) alpha = -int256(3e17);
        int256 xWad = alpha * int256(WAD) / int256(3e17);
        controller.recordEpoch(id, sl.epochId, xWad);
        emit EpochSettled(id, sl.epochId, close.id, xWad);
        // Do NOT automatically roll: that would need to re-match principal + fees and re-reserve
        // the control inventory. This is a one-epoch testnet implementation by design.
        sl.end = type(uint64).max;
    }

    /// @notice Exit remains possible regardless of score; fees/principal return to vault reserves.
    function unwindTreatment(bytes32 id) external guarded {
        Sleeve storage sl = sleeves[id];
        if (!sl.active) revert BadInput();
        EvidenceController.Strategy memory cs = controller.getStrategy(id);
        if (sl.end != type(uint64).max && !cs.retired && !cs.paused) revert EpochNotEnded();
        bytes memory output = manager.unlock(
            abi.encode(
                sl.key,
                ModifyLiquidityParams(sl.low, sl.high, -int256(uint256(sl.liquidity)), controller.expectedSalt(id, 0)),
                id
            )
        );
        (uint256 a0, uint256 a1) = abi.decode(output, (uint256, uint256));
        sl.active = false;
        lockedControl0 -= sl.control0;
        lockedControl1 -= sl.control1;
        controller.releaseTreatment(id, sl.bookWad);
        emit TreatmentUnwound(id, a0, a1);
    }

    function _positionAmounts(Sleeve storage sl) internal view returns (uint256 amount0, uint256 amount1) {
        (uint128 liq,,) = manager.getPositionInfo(
            sl.key.toId(), address(this), sl.low, sl.high, controller.expectedSalt(sl.strategyId, 0)
        );
        (uint160 sqrtPrice,,,) = manager.getSlot0(sl.key.toId());
        uint160 lower = TickMath.getSqrtPriceAtTick(sl.low);
        uint160 upper = TickMath.getSqrtPriceAtTick(sl.high);
        if (sqrtPrice <= lower) {
            amount0 = SqrtPriceMath.getAmount0Delta(lower, upper, liq, false);
        } else if (sqrtPrice < upper) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtPrice, upper, liq, false);
            amount1 = SqrtPriceMath.getAmount1Delta(lower, sqrtPrice, liq, false);
        } else {
            amount1 = SqrtPriceMath.getAmount1Delta(lower, upper, liq, false);
        }
    }

    function _value(uint256 a0, uint256 a1, IValuationOracle.Snapshot memory s) internal pure returns (uint256) {
        return FullMath.mulDiv(a0, s.price0Wad, WAD) + FullMath.mulDiv(a1, s.price1Wad, WAD);
    }
}
