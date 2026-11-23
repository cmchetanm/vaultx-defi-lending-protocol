// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ConfigFixture} from "../utils/ConfigFixture.sol";
import {IAccessManaged} from "@openzeppelin/contracts/access/manager/IAccessManaged.sol";
import {OracleAdapter} from "src/OracleAdapter.sol";
import {AggregatorV3Interface} from "src/interfaces/AggregatorV3Interface.sol";
import {MockAggregatorV3} from "src/mocks/MockAggregatorV3.sol";

contract OracleAdapterTest is ConfigFixture {
    address internal asset = makeAddr("asset");
    MockAggregatorV3 internal feed;
    uint256 internal constant HEARTBEAT = 1 hours;

    function setUp() public override {
        super.setUp();
        feed = new MockAggregatorV3(8, "X / USD", 2000e8, address(this));
        oracle.setFeed(asset, feed, HEARTBEAT);
    }

    // ---------------------------------------------------------------- happy path and normalisation

    function test_NormalisesFeedDecimalsToWad() public {
        assertEq(oracle.getPrice(asset), 2000e18);
        uint8[4] memory decs = [uint8(0), 6, 8, 18];
        for (uint256 i; i < decs.length; ++i) {
            address a = address(uint160(0x1000 + i));
            MockAggregatorV3 f = new MockAggregatorV3(decs[i], "f", int256(3 * 10 ** decs[i]), address(this));
            oracle.setFeed(a, f, HEARTBEAT);
            assertEq(oracle.getPrice(a), 3e18);
        }
    }

    function testFuzz_Normalisation(uint8 dec, uint256 answer) public {
        dec = uint8(bound(dec, 0, 18));
        uint256 scale = 10 ** (18 - dec);
        answer = bound(answer, 1, type(uint128).max / scale);
        MockAggregatorV3 f = new MockAggregatorV3(dec, "f", int256(answer), address(this));
        oracle.setFeed(asset, f, HEARTBEAT);
        assertEq(oracle.getPrice(asset), answer * scale);
    }

    // ---------------------------------------------------------------- rejection branches

    function test_RevertsWhenFeedNotSet() public {
        vm.expectRevert(abi.encodeWithSelector(OracleAdapter.FeedNotSet.selector, stranger));
        oracle.getPrice(stranger);
    }

    function test_RevertsOnZeroOrNegativeAnswer() public {
        feed.setPrice(0);
        vm.expectRevert(abi.encodeWithSelector(OracleAdapter.InvalidPrice.selector, asset, int256(0)));
        oracle.getPrice(asset);
        feed.setPrice(-1);
        vm.expectRevert(abi.encodeWithSelector(OracleAdapter.InvalidPrice.selector, asset, int256(-1)));
        oracle.getPrice(asset);
    }

    function test_RevertsOnPriceAboveSupportedRange() public {
        MockAggregatorV3 f =
            new MockAggregatorV3(18, "f", int256(uint256(type(uint128).max)) + 1, address(this));
        vm.expectRevert(); // setFeed sanity check rejects it
        oracle.setFeed(asset, f, HEARTBEAT);
    }

    function test_RevertsOnIncompleteRound() public {
        feed.setRoundData(2000e8, block.timestamp, 0, 1); // updatedAt == 0
        vm.expectRevert(abi.encodeWithSelector(OracleAdapter.IncompleteRound.selector, asset));
        oracle.getPrice(asset);
        feed.setPrice(2000e8); // round 2
        feed.setRoundData(2000e8, block.timestamp, block.timestamp, 1); // answeredInRound < roundId
        vm.expectRevert(abi.encodeWithSelector(OracleAdapter.IncompleteRound.selector, asset));
        oracle.getPrice(asset);
    }

    function test_RevertsOnFutureTimestamp() public {
        uint256 future = block.timestamp + 1;
        feed.setPriceAt(2000e8, future);
        vm.expectRevert(abi.encodeWithSelector(OracleAdapter.FuturePrice.selector, asset, future));
        oracle.getPrice(asset);
    }

    function test_StalenessBoundary() public {
        uint256 t0 = vm.getBlockTimestamp();
        vm.warp(t0 + HEARTBEAT); // age == heartbeat: accepted
        assertEq(oracle.getPrice(asset), 2000e18);
        vm.warp(t0 + HEARTBEAT + 1); // one second older: stale
        vm.expectRevert(abi.encodeWithSelector(OracleAdapter.StalePrice.selector, asset, t0));
        oracle.getPrice(asset);
    }

    function test_RevertsWhenFeedReverts() public {
        feed.setShouldRevert(true);
        vm.expectRevert(abi.encodeWithSelector(OracleAdapter.OracleUnavailable.selector, asset));
        oracle.getPrice(asset);
    }

    // ---------------------------------------------------------------- configuration

    function test_SetFeedValidation() public {
        vm.expectRevert(OracleAdapter.ZeroAddress.selector);
        oracle.setFeed(address(0), feed, HEARTBEAT);
        vm.expectRevert(OracleAdapter.ZeroAddress.selector);
        oracle.setFeed(asset, AggregatorV3Interface(address(0)), HEARTBEAT);
        vm.expectRevert(OracleAdapter.InvalidHeartbeat.selector);
        oracle.setFeed(asset, feed, 0);
        vm.expectRevert(OracleAdapter.InvalidHeartbeat.selector);
        oracle.setFeed(asset, feed, 7 days + 1);

        MockAggregatorV3 f19 = new MockAggregatorV3(19, "f", 1, address(this));
        vm.expectRevert(abi.encodeWithSelector(OracleAdapter.UnsupportedFeedDecimals.selector, uint8(19)));
        oracle.setFeed(asset, f19, HEARTBEAT);

        MockAggregatorV3 stale = new MockAggregatorV3(8, "f", 1e8, address(this));
        stale.setPriceAt(1e8, block.timestamp - 2 hours);
        vm.expectRevert(); // never configure an already-invalid feed
        oracle.setFeed(asset, stale, HEARTBEAT);
    }

    function test_OnlyAdminConfigures() public {
        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, stranger));
        oracle.setFeed(asset, feed, HEARTBEAT);
        vm.expectRevert(abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, stranger));
        oracle.setSequencerUptimeFeed(feed, 1 hours);
        vm.stopPrank();
        // risk manager and guardian are not oracle admins either
        vm.prank(riskAdmin);
        vm.expectRevert(abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, riskAdmin));
        oracle.setFeed(asset, feed, HEARTBEAT);
    }

    // ---------------------------------------------------------------- L2 sequencer

    function test_SequencerChecks() public {
        uint256 t0 = vm.getBlockTimestamp();
        MockAggregatorV3 seq = new MockAggregatorV3(0, "sequencer", 0, address(this));
        oracle.setSequencerUptimeFeed(seq, 1 hours);

        // up, but restarted less than the grace period ago
        vm.expectRevert(OracleAdapter.SequencerGracePeriod.selector);
        oracle.getPrice(asset);

        vm.warp(t0 + 1 hours + 1);
        feed.setPrice(2000e8);
        assertEq(oracle.getPrice(asset), 2000e18);

        seq.setRoundData(1, t0, t0, 1); // reports down
        vm.expectRevert(OracleAdapter.SequencerDown.selector);
        oracle.getPrice(asset);

        seq.setRoundData(0, 0, t0, 1); // invalid round
        vm.expectRevert(OracleAdapter.SequencerDown.selector);
        oracle.getPrice(asset);

        seq.setRoundData(0, t0, t0, 1);
        seq.setShouldRevert(true); // sequencer feed unavailable
        vm.expectRevert(OracleAdapter.SequencerDown.selector);
        oracle.getPrice(asset);

        oracle.setSequencerUptimeFeed(AggregatorV3Interface(address(0)), 0); // disabled (L1)
        assertEq(oracle.getPrice(asset), 2000e18);
    }

    function test_SequencerGracePeriodBounded() public {
        vm.expectRevert(OracleAdapter.InvalidGracePeriod.selector);
        oracle.setSequencerUptimeFeed(feed, 1 days + 1);
    }
}
