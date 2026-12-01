// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {PoolFixture} from "../utils/PoolFixture.sol";
import {LendingPool} from "src/LendingPool.sol";
import {HealthLib} from "src/libraries/HealthLib.sol";
import {Market} from "src/libraries/InterestLib.sol";
import {LiquidationLib} from "src/libraries/LiquidationLib.sol";
import {MockAggregatorV3} from "src/mocks/MockAggregatorV3.sol";
import {MockERC20} from "src/mocks/MockERC20.sol";

/// @notice End-to-end differential test. research/reference-model generates a deterministic 400-step,
///         three-actor sequence (supply, withdraw, collateral, borrow, repay, liquidation, reserve sweeps, bad-debt
///         cover, time, prices) together with the
///         expected outcome and the complete post-state of every step. This test replays the sequence against
///         the contracts and requires an identical outcome (success or the same custom error) and identical
///         market totals, positions, account health and treasury balances after every step.
contract ScenarioReplayTest is PoolFixture {
    address[3] internal actors;
    MockERC20[3] internal tokens;
    MockAggregatorV3[3] internal feeds;

    function setUp() public override {
        super.setUp();
        actors = [alice, bob, carol];
        tokens = [usdc, weth, wbtc];
        feeds = [usdcFeed, wethFeed, wbtcFeed];
    }

    function test_ReplayReferenceScenario() public {
        // Each step runs in its own call frame and parses only its own line, so EVM memory stays flat. Gas is
        // not what this test measures, so metering is paused for the ~400 frames of JSON parsing.
        vm.pauseGasMetering();
        string memory path = string.concat(vm.projectRoot(), "/test/vectors/scenario.jsonl");
        uint256 n;
        for (string memory line = vm.readLine(path); bytes(line).length != 0; line = vm.readLine(path)) {
            this.replayStep(line, n);
            ++n;
        }
        vm.closeFile(path);
        assertEq(n, 400, "step count");
    }

    /// @dev External so that each step gets a fresh call frame (and fresh memory). Only callable by this test.
    function replayStep(string calldata line, uint256 i) external {
        require(msg.sender == address(this), "self only");
        _step(line, i);
    }

    // ---------------------------------------------------------------- execution

    function _step(string memory json, uint256 i) internal {
        string memory op = vm.parseJsonString(json, (".op"));
        address actor = _actor(vm.parseJsonString(json, (".actor")));
        address onBehalf = _actor(vm.parseJsonString(json, (".onBehalf")));
        uint256 k = _asset(vm.parseJsonString(json, (".asset")));
        uint256 amount = vm.parseUint(vm.parseJsonString(json, (".amount")));
        address asset = address(tokens[k]);

        bytes memory call;
        bytes32 h = keccak256(bytes(op));
        if (h == keccak256("warp")) {
            vm.warp(vm.getBlockTimestamp() + amount);
            _refreshFeeds();
        } else if (h == keccak256("price")) {
            feeds[k].setPrice(int256(amount / 1e10)); // WAD -> 8-decimal feed answer
        } else if (h == keccak256("supply")) {
            _fund(k, actor, amount);
            call = abi.encodeCall(LendingPool.supply, (asset, amount));
        } else if (h == keccak256("withdraw")) {
            call = abi.encodeCall(LendingPool.withdraw, (asset, amount));
        } else if (h == keccak256("deposit")) {
            _fund(k, actor, amount);
            call = abi.encodeCall(LendingPool.depositCollateral, (asset, amount, onBehalf));
        } else if (h == keccak256("withdrawCollateral")) {
            call = abi.encodeCall(LendingPool.withdrawCollateral, (asset, amount));
        } else if (h == keccak256("borrow")) {
            call = abi.encodeCall(LendingPool.borrow, (asset, amount));
        } else if (h == keccak256("repay")) {
            uint256 debt = pool.debtBalanceOf(onBehalf, asset);
            _fund(k, actor, amount < debt ? amount : debt);
            call = abi.encodeCall(LendingPool.repay, (asset, amount, onBehalf));
        } else if (h == keccak256("liquidate")) {
            address coll = address(tokens[_asset(vm.parseJsonString(json, (".collateral")))]);
            uint256 debt = pool.debtBalanceOf(onBehalf, asset);
            _fund(k, actor, amount < debt ? amount : debt);
            call = abi.encodeCall(LendingPool.liquidate, (onBehalf, asset, coll, amount));
        } else if (h == keccak256("sweep")) {
            actor = treasurer;
            call = abi.encodeCall(LendingPool.sweepReserves, (asset, amount));
        } else if (h == keccak256("cover")) {
            actor = treasurer;
            call = abi.encodeCall(LendingPool.coverBadDebt, (asset, onBehalf));
        } else {
            revert(string.concat("unknown op ", op));
        }

        string memory expect = vm.parseJsonString(json, (".expect"));
        if (call.length != 0) {
            vm.prank(actor);
            (bool ok, bytes memory ret) = address(pool).call(call);
            string memory ctx = string.concat("step ", vm.toString(i), " ", op);
            if (keccak256(bytes(expect)) == keccak256("ok")) {
                assertTrue(ok, string.concat(ctx, ": expected success"));
            } else {
                assertFalse(ok, string.concat(ctx, ": expected ", expect));
                assertEq(
                    bytes4(ret), _selector(expect), string.concat(ctx, ": wrong error, expected ", expect)
                );
            }
        }
        _checkState(json, i);
    }

    function _checkState(string memory json, uint256 i) internal view {
        string memory ctx = string.concat("step ", vm.toString(i));
        for (uint256 a; a < 3; ++a) {
            string[] memory e =
                vm.parseJsonStringArray(json, (string.concat(".post.markets[", vm.toString(a), "]")));
            Market memory m = pool.previewMarket(address(tokens[a]));
            assertEq(m.totalSupplyShares, vm.parseUint(e[0]), string.concat(ctx, " totalSupplyShares"));
            assertEq(m.supplyIndex, vm.parseUint(e[1]), string.concat(ctx, " supplyIndex"));
            assertEq(m.totalDebtShares, vm.parseUint(e[2]), string.concat(ctx, " totalDebtShares"));
            assertEq(m.borrowIndex, vm.parseUint(e[3]), string.concat(ctx, " borrowIndex"));
            assertEq(m.cash, vm.parseUint(e[4]), string.concat(ctx, " cash"));
            assertEq(m.reserves, vm.parseUint(e[5]), string.concat(ctx, " reserves"));
            assertEq(m.totalCollateral, vm.parseUint(e[6]), string.concat(ctx, " totalCollateral"));
        }
        for (uint256 u; u < 3; ++u) {
            for (uint256 a; a < 3; ++a) {
                string[] memory e = vm.parseJsonStringArray(
                    json, (string.concat(".post.positions[", vm.toString(u), "][", vm.toString(a), "]"))
                );
                LendingPool.Position memory p = pool.getPosition(actors[u], address(tokens[a]));
                assertEq(p.supplyShares, vm.parseUint(e[0]), string.concat(ctx, " supplyShares"));
                assertEq(p.debtShares, vm.parseUint(e[1]), string.concat(ctx, " debtShares"));
                assertEq(p.collateral, vm.parseUint(e[2]), string.concat(ctx, " collateral"));
            }
            string[] memory hExp =
                vm.parseJsonStringArray(json, (string.concat(".post.health[", vm.toString(u), "]")));
            HealthLib.AccountHealth memory h = pool.accountHealth(actors[u]);
            assertEq(h.collateralValue, vm.parseUint(hExp[0]), string.concat(ctx, " collateralValue"));
            assertEq(h.borrowLimit, vm.parseUint(hExp[1]), string.concat(ctx, " borrowLimit"));
            assertEq(h.liqAdjustedCollateral, vm.parseUint(hExp[2]), string.concat(ctx, " liqAdjusted"));
            assertEq(h.debtValue, vm.parseUint(hExp[3]), string.concat(ctx, " debtValue"));
        }
        string[] memory t = vm.parseJsonStringArray(json, (".post.treasury"));
        for (uint256 a; a < 3; ++a) {
            assertEq(tokens[a].balanceOf(treasury), vm.parseUint(t[a]), string.concat(ctx, " treasury"));
        }
    }

    // ---------------------------------------------------------------- helpers

    function _fund(uint256 k, address who, uint256 amount) internal {
        fund(tokens[k], who, amount);
    }

    function _refreshFeeds() internal {
        for (uint256 k; k < 3; ++k) {
            (, int256 answer,,,) = feeds[k].latestRoundData();
            feeds[k].setPrice(answer);
        }
    }

    function _actor(string memory id) internal view returns (address) {
        bytes32 h = keccak256(bytes(id));
        if (h == keccak256("a")) return actors[0];
        if (h == keccak256("b")) return actors[1];
        if (h == keccak256("c")) return actors[2];
        revert(string.concat("unknown actor ", id));
    }

    function _asset(string memory sym) internal pure returns (uint256) {
        bytes32 h = keccak256(bytes(sym));
        if (h == keccak256("USDC")) return 0;
        if (h == keccak256("WETH")) return 1;
        if (h == keccak256("WBTC")) return 2;
        revert(string.concat("unknown asset ", sym));
    }

    /// @dev Reference-model error names -> LendingPool custom-error selectors.
    function _selector(string memory name) internal pure returns (bytes4) {
        bytes32 h = keccak256(bytes(name));
        if (h == keccak256("ZeroAmount")) return LendingPool.ZeroAmount.selector;
        if (h == keccak256("ZeroShares")) return LendingPool.ZeroShares.selector;
        if (h == keccak256("InsufficientBalance")) return LendingPool.InsufficientBalance.selector;
        if (h == keccak256("InsufficientLiquidity")) return LendingPool.InsufficientLiquidity.selector;
        if (h == keccak256("InsufficientCollateral")) return LendingPool.InsufficientCollateral.selector;
        if (h == keccak256("InsufficientCollateralValue")) {
            return LendingPool.InsufficientCollateralValue.selector;
        }
        if (h == keccak256("NoDebt")) return LendingPool.NoDebt.selector;
        if (h == keccak256("SupplyCapExceeded")) return LendingPool.SupplyCapExceeded.selector;
        if (h == keccak256("BorrowCapExceeded")) return LendingPool.BorrowCapExceeded.selector;
        if (h == keccak256("CollateralCapExceeded")) return LendingPool.CollateralCapExceeded.selector;
        if (h == keccak256("PositionHealthy")) return LendingPool.PositionHealthy.selector;
        if (h == keccak256("LiquidationPaused")) return LendingPool.LiquidationPaused.selector;
        if (h == keccak256("BorrowerHasCollateral")) return LendingPool.BorrowerHasCollateral.selector;
        if (h == keccak256("InsufficientReserves")) return LendingPool.InsufficientReserves.selector;
        if (h == keccak256("NoCollateral")) return LiquidationLib.NoCollateral.selector;
        if (h == keccak256("ZeroSeize")) return LiquidationLib.ZeroSeize.selector;
        revert(string.concat("unmapped model error ", name));
    }
}
