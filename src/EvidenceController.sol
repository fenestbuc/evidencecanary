// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {EvidenceMath} from "./libraries/EvidenceMath.sol";
import {IVaultNAV} from "./interfaces/IVaultNAV.sol";

/// @notice Evidence-backed allocation rights; NOT a custody contract.
/// @dev MVP: trusted vault submits exactly one observation per fixed epoch.
///      v4 settlement and epoch NAV calculation live in a separate vault build gate.
contract EvidenceController {
    uint256 public constant WAD = 1e18;
    uint256 public constant BPS = 10_000;
    uint256 public constant CANARY_TREATMENT_BPS = 50; // 0.5% / strategy
    uint256 public constant MAX_EXPERIMENT_BUDGET_BPS = 500; // includes 1:1 held control
    uint256 public constant MAX_ACTIVE_STRATEGIES = 4;

    enum Tier {
        CANARY,
        TIER_25,
        TIER_50,
        TIER_75,
        TIER_100
    }
    enum Sleeve {
        TREATMENT,
        PRODUCTION
    }

    struct RegisterParams {
        address manager;
        address module;
        bytes32 poolId;
        bytes32 benchmarkPolicyId;
        bytes32 riskEnvelopeHash;
        uint64 version;
    }

    struct Strategy {
        address manager;
        address module;
        bytes32 poolId;
        bytes32 benchmarkPolicyId;
        bytes32 riskEnvelopeHash;
        uint64 version;
        bool retired;
        bool paused;
        bool needsSync;
        Tier activeTier;
        Tier pendingTier;
        uint64 pendingActivation;
        uint64 epochsSettled;
        uint128[3] wealthPlus;
        uint128[3] wealthMinus;
        uint256 capWad;
        uint256 treatmentBookWad;
        uint256 productionBookWad;
    }

    address public immutable owner;
    address public immutable guardian;
    address public vault;
    uint64 public immutable challengeDelay;
    uint256 public activeStrategies;
    uint256 public aggregateTreatmentBookWad;
    mapping(bytes32 => Strategy) internal strategies;
    mapping(address => bool) public allowedModules;
    mapping(bytes32 => bool) public allowedPools;

    error Unauthorized();
    error BadInput();
    error StrategyMissing();
    error StrategyInactive();
    error LimitExceeded();
    error EpochOutOfOrder();
    error NoPendingIncrease();
    error ChallengeActive();
    error EvidenceInsufficient();
    error WrongSalt();
    error WrongPool();

    event StrategyRegistered(bytes32 indexed strategyId, address indexed manager, bytes32 poolId);
    event EvidenceRecorded(bytes32 indexed strategyId, uint64 epochId, int256 xWad, uint256 ePlus, uint256 eMinus);
    event TierQueued(bytes32 indexed strategyId, Tier tier, uint64 unlockAt);
    event TierActivated(bytes32 indexed strategyId, Tier tier, uint256 capWad);
    event TierReduced(bytes32 indexed strategyId, Tier tier, bool needsSync);
    event CapitalBooked(bytes32 indexed strategyId, Sleeve sleeve, uint256 amount);
    event CapitalReleased(bytes32 indexed strategyId, Sleeve sleeve, uint256 amount);

    constructor(address initialGuardian, uint64 initialChallengeDelay) {
        if (initialGuardian == address(0) || initialChallengeDelay == 0) revert BadInput();
        owner = msg.sender;
        guardian = initialGuardian;
        challengeDelay = initialChallengeDelay;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }
    modifier onlyVault() {
        if (msg.sender != vault) revert Unauthorized();
        _;
    }
    modifier onlyGuardianOrOwner() {
        if (msg.sender != owner && msg.sender != guardian) revert Unauthorized();
        _;
    }

    function setVault(address v) external onlyOwner {
        if (v == address(0) || vault != address(0) || v.code.length == 0) revert BadInput();
        vault = v;
    }

    function setModuleAllowed(address module, bool allowed) external onlyOwner {
        if (module.code.length == 0) revert BadInput();
        allowedModules[module] = allowed;
    }

    function setPoolAllowed(bytes32 poolId, bool allowed) external onlyOwner {
        allowedPools[poolId] = allowed;
    }

    function computeStrategyId(RegisterParams memory p) public view returns (bytes32) {
        return keccak256(
            abi.encode(
                block.chainid,
                p.manager,
                p.poolId,
                p.module.codehash,
                p.benchmarkPolicyId,
                p.riskEnvelopeHash,
                p.version
            )
        );
    }

    function registerStrategy(RegisterParams calldata p) external onlyOwner returns (bytes32 id) {
        if (
            vault == address(0) || p.manager == address(0) || p.module.code.length == 0 || !allowedModules[p.module]
                || !allowedPools[p.poolId] || p.riskEnvelopeHash == bytes32(0)
                || activeStrategies >= MAX_ACTIVE_STRATEGIES
        ) revert BadInput();
        id = computeStrategyId(p);
        if (strategies[id].manager != address(0)) revert BadInput();
        Strategy storage s = strategies[id];
        s.manager = p.manager;
        s.module = p.module;
        s.poolId = p.poolId;
        s.benchmarkPolicyId = p.benchmarkPolicyId;
        s.riskEnvelopeHash = p.riskEnvelopeHash;
        s.version = p.version;
        s.wealthPlus = EvidenceMath.initialWealth();
        s.wealthMinus = EvidenceMath.initialWealth();
        s.capWad = IVaultNAV(vault).vaultNavWad() * CANARY_TREATMENT_BPS / BPS;
        ++activeStrategies;
        emit StrategyRegistered(id, p.manager, p.poolId);
    }

    function requireLiveStrategy(bytes32 id, bytes32 poolId) external view {
        Strategy storage s = _live(id);
        if (s.poolId != poolId) revert WrongPool();
    }

    /// @dev Stronger check specifically for additions; stepdown must not add fresh liquidity.
    function requireAddAuthorizedStrategy(bytes32 id, bytes32 poolId) external view {
        Strategy storage s = _allocatable(id);
        if (s.poolId != poolId) revert WrongPool();
    }

    function requireExpectedSalt(bytes32 id, uint8 sleeve, bytes32 salt) external view {
        _live(id);
        if (sleeve > uint8(Sleeve.PRODUCTION) || expectedSalt(id, sleeve) != salt) revert WrongSalt();
    }

    function expectedSalt(bytes32 id, uint8 sleeve) public pure returns (bytes32) {
        if (sleeve > uint8(Sleeve.PRODUCTION)) revert BadInput();
        return keccak256(abi.encode(id, sleeve));
    }

    function reserveTreatment(bytes32 id, uint256 amountWad) external onlyVault {
        Strategy storage s = _allocatable(id);
        uint256 nav = IVaultNAV(vault).vaultNavWad();
        if (
            amountWad == 0 || s.treatmentBookWad + s.productionBookWad + amountWad > s.capWad
                || s.treatmentBookWad + amountWad > nav * CANARY_TREATMENT_BPS / BPS
                || 2 * (aggregateTreatmentBookWad + amountWad) > nav * MAX_EXPERIMENT_BUDGET_BPS / BPS
        ) {
            revert LimitExceeded();
        }
        s.treatmentBookWad += amountWad;
        aggregateTreatmentBookWad += amountWad;
        emit CapitalBooked(id, Sleeve.TREATMENT, amountWad);
    }

    function releaseTreatment(bytes32 id, uint256 amountWad) external onlyVault {
        Strategy storage s = _exists(id);
        if (amountWad == 0 || amountWad > s.treatmentBookWad) revert BadInput();
        s.treatmentBookWad -= amountWad;
        aggregateTreatmentBookWad -= amountWad;
        if (s.productionBookWad == 0 && s.treatmentBookWad <= s.capWad) s.needsSync = false;
        emit CapitalReleased(id, Sleeve.TREATMENT, amountWad);
    }

    function reserveProduction(bytes32 id, uint256 amountWad) external onlyVault {
        Strategy storage s = _allocatable(id);
        if (
            s.activeTier == Tier.CANARY || amountWad == 0
                || s.treatmentBookWad + s.productionBookWad + amountWad > s.capWad
        ) {
            revert LimitExceeded();
        }
        s.productionBookWad += amountWad;
        emit CapitalBooked(id, Sleeve.PRODUCTION, amountWad);
    }

    function releaseProduction(bytes32 id, uint256 amountWad) external onlyVault {
        Strategy storage s = _exists(id);
        if (amountWad == 0 || amountWad > s.productionBookWad) revert BadInput();
        s.productionBookWad -= amountWad;
        if (s.productionBookWad == 0 && s.treatmentBookWad <= s.capWad) s.needsSync = false;
        emit CapitalReleased(id, Sleeve.PRODUCTION, amountWad);
    }

    /// @dev Vault MUST prove fixed epoch boundaries and a single valid oracle snapshot.
    ///      This contract also rejects duplicate/out-of-order epoch indices.
    function recordEpoch(bytes32 id, uint64 epochId, int256 xWad) external onlyVault {
        Strategy storage s = _live(id);
        if (epochId != s.epochsSettled + 1) revert EpochOutOfOrder();
        (uint128[3] memory plus, uint128[3] memory minus) = EvidenceMath.update(s.wealthPlus, s.wealthMinus, xWad);
        s.wealthPlus = plus;
        s.wealthMinus = minus;
        s.epochsSettled = epochId;
        uint256 ePlus = EvidenceMath.mixture(plus);
        uint256 eMinus = EvidenceMath.mixture(minus);
        emit EvidenceRecorded(id, epochId, xWad, ePlus, eMinus);

        // Risk reductions always win before positive queueing in the same epoch.
        if (eMinus >= 100 * WAD) {
            _reduceTier(s, id, Tier.CANARY);
            s.wealthMinus = EvidenceMath.initialWealth();
            return;
        }
        if (eMinus >= 20 * WAD) {
            Tier lower = s.activeTier == Tier.CANARY ? Tier.CANARY : Tier(uint8(s.activeTier) - 1);
            _reduceTier(s, id, lower);
            s.wealthMinus = EvidenceMath.initialWealth();
            return;
        }
        if (s.pendingActivation != 0 || s.needsSync) return;
        if (s.activeTier == Tier.TIER_100) return;
        Tier nextTier = Tier(uint8(s.activeTier) + 1);
        if (ePlus >= threshold(nextTier)) {
            s.pendingTier = nextTier;
            s.pendingActivation = uint64(block.timestamp) + challengeDelay;
            emit TierQueued(id, nextTier, s.pendingActivation);
        }
    }

    function finalizeTierIncrease(bytes32 id) external {
        Strategy storage s = _live(id);
        if (s.pendingActivation == 0) revert NoPendingIncrease();
        if (block.timestamp < s.pendingActivation) revert ChallengeActive();
        if (
            s.needsSync || s.pendingTier != Tier(uint8(s.activeTier) + 1)
                || EvidenceMath.mixture(s.wealthPlus) < threshold(s.pendingTier)
        ) revert EvidenceInsufficient();
        s.activeTier = s.pendingTier;
        s.pendingTier = Tier.CANARY;
        s.pendingActivation = 0;
        // A promotion never lowers the absolute ceiling below an earlier checkpoint (and hence below capital
        // already entrusted); drawdowns are handled by the negative-evidence path, which flags needsSync.
        uint256 checkpoint = IVaultNAV(vault).vaultNavWad() * tierBps(s.activeTier) / BPS;
        if (checkpoint > s.capWad) s.capWad = checkpoint;
        s.wealthMinus = EvidenceMath.initialWealth();
        emit TierActivated(id, s.activeTier, s.capWad);
    }

    function cancelPendingIncrease(bytes32 id) external onlyGuardianOrOwner {
        Strategy storage s = _exists(id);
        _cancelPending(s);
    }

    function pauseStrategy(bytes32 id) external onlyGuardianOrOwner {
        Strategy storage s = _exists(id);
        s.paused = true;
        s.needsSync = s.productionBookWad > 0;
        _cancelPending(s);
    }

    function retireStrategy(bytes32 id) external onlyOwner {
        Strategy storage s = _exists(id);
        if (s.retired) revert StrategyInactive();
        s.retired = true;
        s.paused = true;
        s.needsSync = s.productionBookWad > 0 || s.treatmentBookWad > 0;
        s.capWad = 0;
        _cancelPending(s);
        --activeStrategies;
    }

    function getEvidence(bytes32 id) external view returns (uint256 ePlus, uint256 eMinus) {
        Strategy storage s = _exists(id);
        ePlus = EvidenceMath.mixture(s.wealthPlus);
        eMinus = EvidenceMath.mixture(s.wealthMinus);
    }

    function getStrategy(bytes32 id) external view returns (Strategy memory) {
        Strategy storage s = _exists(id);
        return s;
    }

    function getCapWad(bytes32 id) external view returns (uint256) {
        return _exists(id).capWad;
    }

    function tierBps(Tier tier) public pure returns (uint256) {
        if (tier == Tier.CANARY) return CANARY_TREATMENT_BPS;
        if (tier == Tier.TIER_25) return 2500;
        if (tier == Tier.TIER_50) return 5000;
        if (tier == Tier.TIER_75) return 7500;
        return BPS;
    }

    function threshold(Tier tier) public pure returns (uint256) {
        if (tier == Tier.TIER_25) return 20 * WAD;
        if (tier == Tier.TIER_50) return 100 * WAD;
        if (tier == Tier.TIER_75) return 500 * WAD;
        if (tier == Tier.TIER_100) return 2500 * WAD;
        return 0;
    }

    function _reduceTier(Strategy storage s, bytes32 id, Tier lower) internal {
        _cancelPending(s);
        if (lower != s.activeTier) {
            s.activeTier = lower;
            uint256 newCap = IVaultNAV(vault).vaultNavWad() * tierBps(lower) / BPS;
            if (newCap < s.capWad) s.capWad = newCap;
        }
        s.needsSync = s.productionBookWad > 0 || s.treatmentBookWad > s.capWad;
        emit TierReduced(id, s.activeTier, s.needsSync);
    }

    function _cancelPending(Strategy storage s) internal {
        s.pendingActivation = 0;
        s.pendingTier = Tier.CANARY;
    }

    function _exists(bytes32 id) internal view returns (Strategy storage s) {
        s = strategies[id];
        if (s.manager == address(0)) revert StrategyMissing();
    }

    function _live(bytes32 id) internal view returns (Strategy storage s) {
        s = _exists(id);
        if (s.retired || s.paused) revert StrategyInactive();
    }

    function _allocatable(bytes32 id) internal view returns (Strategy storage s) {
        s = _live(id);
        if (s.needsSync) revert StrategyInactive();
    }
}
