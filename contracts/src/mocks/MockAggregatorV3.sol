// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AggregatorV3Interface} from "../interfaces/AggregatorV3Interface.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title MockAggregatorV3
/// @notice TESTNET/LOCAL ONLY. Chainlink-compatible feed whose answer is set by its owner (the demo
///         "oracle admin"). Also lets tests inject stale, incomplete, negative or reverting rounds.
contract MockAggregatorV3 is AggregatorV3Interface, Ownable {
    struct Round {
        int256 answer;
        uint256 startedAt;
        uint256 updatedAt;
        uint80 answeredInRound;
    }

    uint8 public immutable override decimals;
    string public override description;
    uint80 public latestRound;
    bool public shouldRevert;
    mapping(uint80 => Round) internal _rounds;

    event AnswerUpdated(int256 indexed current, uint256 indexed roundId, uint256 updatedAt);

    error FeedReverted();
    error NoSuchRound();

    constructor(uint8 decimals_, string memory description_, int256 initialAnswer, address owner_)
        Ownable(owner_)
    {
        decimals = decimals_;
        description = description_;
        _push(initialAnswer, block.timestamp);
    }

    function version() external pure override returns (uint256) {
        return 4;
    }

    /// @notice Publish a new answer timestamped now (the normal demo path).
    function setPrice(int256 answer) external onlyOwner {
        _push(answer, block.timestamp);
    }

    /// @notice Publish an answer with an arbitrary timestamp (tests: stale/future data).
    function setPriceAt(int256 answer, uint256 updatedAt) external onlyOwner {
        _push(answer, updatedAt);
    }

    /// @notice Overwrite the latest round completely (tests: incomplete rounds, zero timestamps).
    function setRoundData(int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
        external
        onlyOwner
    {
        _rounds[latestRound] = Round(answer, startedAt, updatedAt, answeredInRound);
    }

    function setShouldRevert(bool value) external onlyOwner {
        shouldRevert = value;
    }

    function latestRoundData() external view override returns (uint80, int256, uint256, uint256, uint80) {
        return _read(latestRound);
    }

    function getRoundData(uint80 roundId)
        external
        view
        override
        returns (uint80, int256, uint256, uint256, uint80)
    {
        if (roundId == 0 || roundId > latestRound) revert NoSuchRound();
        return _read(roundId);
    }

    function _read(uint80 roundId) internal view returns (uint80, int256, uint256, uint256, uint80) {
        if (shouldRevert) revert FeedReverted();
        Round memory r = _rounds[roundId];
        return (roundId, r.answer, r.startedAt, r.updatedAt, r.answeredInRound);
    }

    function _push(int256 answer, uint256 updatedAt) internal {
        uint80 id = ++latestRound;
        _rounds[id] = Round(answer, updatedAt, updatedAt, id);
        emit AnswerUpdated(answer, id, updatedAt);
    }
}
