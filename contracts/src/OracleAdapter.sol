// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AggregatorV3Interface} from "./interfaces/AggregatorV3Interface.sol";
import {IOracleAdapter} from "./interfaces/IOracleAdapter.sol";
import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";

/// @title OracleAdapter
/// @notice Validated, WAD-normalised USD prices from Chainlink AggregatorV3-compatible feeds (ADR-0007).
///         Fails closed: any doubt about a price reverts; there is no fallback or cached price.
///
/// A price is rejected when:
///   - no feed is configured for the asset                     -> FeedNotSet
///   - the L2 sequencer feed (if configured) reports down,
///     has an invalid round, or is within its grace period     -> SequencerDown / SequencerGracePeriod
///   - the feed call reverts                                   -> OracleUnavailable
///   - answer <= 0 or answer exceeds the supported range       -> InvalidPrice
///   - updatedAt == 0 or answeredInRound < roundId             -> IncompleteRound
///   - updatedAt > block.timestamp                             -> FuturePrice
///   - block.timestamp - updatedAt > heartbeat                 -> StalePrice  (age == heartbeat is accepted)
/// @dev A feed returning malformed data (or a feed address without code) makes ABI decoding revert inside
///      `getPrice`; that also fails closed, with the low-level revert instead of a named error.
contract OracleAdapter is IOracleAdapter, AccessManaged {
    struct FeedConfig {
        AggregatorV3Interface feed;
        uint32 heartbeat; // max accepted age, seconds
        uint8 feedDecimals;
    }

    uint256 public constant MAX_HEARTBEAT = 7 days;
    uint256 public constant MAX_GRACE_PERIOD = 1 days;
    /// @dev Normalised prices are bounded by uint128 so that amount * price never overflows (amounts are capped
    ///      at uint128 by RiskManager caps).
    uint256 public constant MAX_PRICE = type(uint128).max;

    mapping(address asset => FeedConfig) internal _feeds;
    AggregatorV3Interface public sequencerUptimeFeed; // zero address: check disabled (L1 deployments)
    uint256 public sequencerGracePeriod;

    event FeedSet(address indexed asset, address indexed feed, uint256 heartbeat, uint8 feedDecimals);
    event SequencerUptimeFeedSet(address indexed feed, uint256 gracePeriod);

    error ZeroAddress();
    error InvalidHeartbeat();
    error InvalidGracePeriod();
    error UnsupportedFeedDecimals(uint8 decimals);
    error FeedNotSet(address asset);
    error OracleUnavailable(address asset);
    error InvalidPrice(address asset, int256 answer);
    error IncompleteRound(address asset);
    error FuturePrice(address asset, uint256 updatedAt);
    error StalePrice(address asset, uint256 updatedAt);
    error SequencerDown();
    error SequencerGracePeriod();

    constructor(address authority) AccessManaged(authority) {}

    // ------------------------------------------------------------------ governance

    // forge-lint: disable-start(reentrancy-events) -- the only external calls before these events are the
    // AccessManager authority check (`restricted`) and the admin-chosen feed being configured; neither can
    // reorder protocol state, and the functions are not reachable by untrusted callers.

    /// @notice Configure (or replace) the feed for `asset`. The feed must currently return a valid price.
    function setFeed(address asset, AggregatorV3Interface feed, uint256 heartbeat) external restricted {
        if (asset == address(0) || address(feed) == address(0)) revert ZeroAddress();
        if (heartbeat == 0 || heartbeat > MAX_HEARTBEAT) revert InvalidHeartbeat();
        uint8 dec = feed.decimals();
        if (dec > 18) revert UnsupportedFeedDecimals(dec);
        // forge-lint: disable-next-line(unsafe-typecast) heartbeat <= MAX_HEARTBEAT fits in uint32
        _feeds[asset] = FeedConfig(feed, uint32(heartbeat), dec);
        getPrice(asset); // sanity: never configure a feed that is already invalid
        emit FeedSet(asset, address(feed), heartbeat, dec);
    }

    /// @notice Enable (non-zero feed) or disable (zero) the L2 sequencer-uptime check.
    function setSequencerUptimeFeed(AggregatorV3Interface feed, uint256 gracePeriod) external restricted {
        if (gracePeriod > MAX_GRACE_PERIOD) revert InvalidGracePeriod();
        sequencerUptimeFeed = feed;
        sequencerGracePeriod = gracePeriod;
        emit SequencerUptimeFeedSet(address(feed), gracePeriod);
    }

    // forge-lint: disable-end(reentrancy-events)

    // ------------------------------------------------------------------ views

    function feedConfig(address asset) external view returns (FeedConfig memory) {
        return _feeds[asset];
    }

    /// @inheritdoc IOracleAdapter
    function getPrice(address asset) public view returns (uint256) {
        FeedConfig memory cfg = _feeds[asset];
        if (address(cfg.feed) == address(0)) revert FeedNotSet(asset);
        _checkSequencer();
        // slither-disable-next-line unused-return -- startedAt is not needed for price validation (F-003)
        try cfg.feed.latestRoundData() returns (
            uint80 roundId, int256 answer, uint256, uint256 updatedAt, uint80 answeredInRound
        ) {
            return _validated(asset, cfg, roundId, answer, updatedAt, answeredInRound);
        } catch {
            revert OracleUnavailable(asset);
        }
    }

    // forge-lint: disable-start(block-timestamp) -- staleness is defined by block time; validator drift of a
    // few seconds is negligible against heartbeats of minutes to hours (threat model T16)
    // slither-disable-next-line timestamp -- staleness is defined by block time (F-004, threat T16)
    function _validated(
        address asset,
        FeedConfig memory cfg,
        uint80 roundId,
        int256 answer,
        uint256 updatedAt,
        uint80 answeredInRound
    ) internal view returns (uint256) {
        if (answer <= 0) revert InvalidPrice(asset, answer);
        if (updatedAt == 0 || answeredInRound < roundId) revert IncompleteRound(asset);
        if (updatedAt > block.timestamp) revert FuturePrice(asset, updatedAt);
        if (block.timestamp - updatedAt > cfg.heartbeat) revert StalePrice(asset, updatedAt);

        uint256 scale = 10 ** (18 - cfg.feedDecimals);
        // forge-lint: disable-next-line(unsafe-typecast) answer > 0 checked above
        uint256 raw = uint256(answer);
        if (raw > MAX_PRICE / scale) revert InvalidPrice(asset, answer); // checked before multiplying
        return raw * scale;
    }

    // slither-disable-next-line timestamp -- grace period is defined by block time (F-004, threat T16)
    function _checkSequencer() internal view {
        AggregatorV3Interface seq = sequencerUptimeFeed;
        if (address(seq) == address(0)) return;
        // slither-disable-next-line unused-return -- only status and startedAt matter for uptime (F-003)
        try seq.latestRoundData() returns (uint80, int256 status, uint256 startedAt, uint256, uint80) {
            // Chainlink convention: 0 = up, 1 = down. startedAt == 0 means an invalid round.
            if (status != 0 || startedAt == 0 || startedAt > block.timestamp) revert SequencerDown();
            if (block.timestamp - startedAt <= sequencerGracePeriod) revert SequencerGracePeriod();
        } catch {
            revert SequencerDown();
        }
    }
    // forge-lint: disable-end(block-timestamp)
}
