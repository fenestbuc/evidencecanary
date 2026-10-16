// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {IValuationOracle} from "../interfaces/IValuationOracle.sol";

/// @notice Testing only: the owner can choose prices; not a live-market proof.
contract MockValuationOracle is IValuationOracle {
    address public immutable owner;
    Snapshot private _latest;
    mapping(uint64 => Snapshot) private closes;
    error Unauthorized();
    error MissingSnapshot();

    constructor() {
        owner = msg.sender;
    }

    function set(uint64 target, uint256 p0, uint256 p1) external {
        if (msg.sender != owner) revert Unauthorized();
        if (target > block.timestamp || p0 == 0 || p1 == 0) revert MissingSnapshot();
        Snapshot memory s = Snapshot(keccak256(abi.encode(block.chainid, target, p0, p1)), target, p0, p1);
        closes[target] = s;
        if (target >= _latest.timestamp) _latest = s;
    }

    function latest() external view returns (Snapshot memory) {
        if (_latest.id == bytes32(0)) revert MissingSnapshot();
        return _latest;
    }

    function at(uint64 targetTimestamp) external view returns (Snapshot memory) {
        Snapshot memory s = closes[targetTimestamp];
        if (s.id == bytes32(0)) revert MissingSnapshot();
        return s;
    }
}
