// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {PoolFixture} from "../utils/PoolFixture.sol";
import {IAccessManaged} from "@openzeppelin/contracts/access/manager/IAccessManaged.sol";
import {LendingPool} from "src/LendingPool.sol";
import {OracleAdapter} from "src/OracleAdapter.sol";
import {ProtocolTreasury} from "src/ProtocolTreasury.sol";
import {ILendingPool} from "src/interfaces/ILendingPool.sol";
import {Market} from "src/libraries/InterestLib.sol";
import {LiquidationLib} from "src/libraries/LiquidationLib.sol";
import {SharesLib} from "src/libraries/SharesLib.sol";
import {MockERC20} from "src/mocks/MockERC20.sol";

/// @notice Liquidation, reserves and bad debt (Scenarios 4-6). Expected numbers come from the Python reference
///         model (research/reference-model/tests/test_scenarios.py, docs/financial-model-examples.md).
contract LendingPoolLiquidationTest is PoolFixture {
    using SharesLib for uint256;

    address internal liquidator = makeAddr("liquidator");

    function _deposit(address who, MockERC20 token, uint256 amount) internal {
        fund(token, who, amount);
        vm.prank(who);
        pool.depositCollateral(address(token), amount, who);
    }

    /// Bob supplies 100,000 USDC; Alice deposits 10 WETH ($20,000) and borrows her full 75% LTV: 15,000 USDC.
    function _aliceAtLimit() internal {
        supplyAs(bob, usdc, 100_000e6);
        _deposit(alice, weth, 10e18);
        vm.prank(alice);
        pool.borrow(address(usdc), 15_000e6);
    }

    function _liquidate(address who, address debtAsset, address collAsset, uint256 amount)
        internal
        returns (uint256 repaid, uint256 seized)
    {
        vm.prank(who);
        return pool.liquidate(alice, debtAsset, collAsset, amount);
    }

    function _refreshFeeds() internal {
        (, int256 u,,,) = usdcFeed.latestRoundData();
        (, int256 e,,,) = wethFeed.latestRoundData();
        usdcFeed.setPrice(u);
        wethFeed.setPrice(e);
    }

    /// Custody and solvency (INV-1, INV-5) for one asset.
    function _assertSound(MockERC20 token) internal view {
        Market memory m = pool.previewMarket(address(token));
        assertEq(token.balanceOf(address(pool)), m.cash + m.totalCollateral, "INV-1 custody");
        assertGe(
            m.cash + m.totalDebtShares.toDebtAssetsUp(m.borrowIndex),
            m.totalSupplyShares.toSupplyAssetsDown(m.supplyIndex) + m.reserves,
            "INV-5 solvency"
        );
    }

    // ---------------------------------------------------------------- Scenario 4 boundary

    function test_S4_HealthFactorExactlyOneIsNotLiquidatable() public {
        _aliceAtLimit();
        fund(usdc, liquidator, 15_000e6);
        wethFeed.setPrice(1875e8); // 10 * 1875 * 0.80 = 15,000 = debt
        assertEq(pool.healthFactor(alice), 1e18);
        vm.expectRevert(LendingPool.PositionHealthy.selector);
        _liquidate(liquidator, address(usdc), address(weth), 1e6);
    }

    // ---------------------------------------------------------------- Scenario 5

    function test_S5_LiquidationMatchesWorkedExample() public {
        _aliceAtLimit();
        fund(usdc, liquidator, 15_000e6);
        wethFeed.setPrice(1800e8);
        assertEq(pool.healthFactor(alice), 0.96e18);

        uint256 fee = 20_833_333_333_333_333; // 10% of the 5% bonus portion
        vm.expectEmit(address(pool));
        emit ILendingPool.Liquidation(
            liquidator, alice, address(usdc), address(weth), 7500e6, 7500e6, 4.375e18, fee
        );
        (uint256 repaid, uint256 seized) =
            _liquidate(liquidator, address(usdc), address(weth), type(uint256).max);

        assertEq(repaid, 7500e6, "close factor 50%");
        assertEq(seized, 4.375e18, "7500 / 1800 * 1.05 WETH");
        assertEq(usdc.balanceOf(liquidator), 7500e6);
        assertEq(weth.balanceOf(liquidator), seized - fee);
        assertEq(weth.balanceOf(treasury), fee);
        assertEq(pool.getPosition(alice, address(weth)).collateral, 10e18 - seized);
        assertEq(pool.debtBalanceOf(alice, address(usdc)), 7500e6);
        assertEq(pool.healthFactor(alice), 1.08e18);
        assertEq(pool.getMarket(address(usdc)).cash, 92_500e6);
        assertEq(pool.getMarket(address(weth)).totalCollateral, 10e18 - seized);
        _assertSound(usdc);
        _assertSound(weth);

        // INV-13: healthy again, so a second liquidation is refused
        vm.expectRevert(LendingPool.PositionHealthy.selector);
        _liquidate(liquidator, address(usdc), address(weth), type(uint256).max);
    }

    function test_PartialRepayBelowCloseFactor() public {
        _aliceAtLimit();
        fund(usdc, liquidator, 1000e6);
        wethFeed.setPrice(1800e8);
        (uint256 repaid, uint256 seized) = _liquidate(liquidator, address(usdc), address(weth), 1000e6);
        assertEq(repaid, 1000e6);
        assertEq(seized, 583_333_333_333_333_333); // 1000 / 1800 * 1.05, rounded down
        assertEq(pool.debtBalanceOf(alice, address(usdc)), 14_000e6);
    }

    function test_DustPositionClosedInFull() public {
        supplyAs(bob, usdc, 1000e6);
        _deposit(alice, weth, 0.0075e18); // $15
        vm.prank(alice);
        pool.borrow(address(usdc), 10e6); // $10 = dust threshold
        wethFeed.setPrice(1600e8); // liquidation-adjusted 9.6 < 10
        fund(usdc, liquidator, 10e6);
        (uint256 repaid, uint256 seized) =
            _liquidate(liquidator, address(usdc), address(weth), type(uint256).max);
        assertEq(repaid, 10e6, "full close despite the 50% close factor");
        assertEq(seized, 6_562_500_000_000_000); // 10.5 / 1600 WETH
        assertEq(pool.getPosition(alice, address(usdc)).debtShares, 0);
        assertEq(pool.healthFactor(alice), type(uint256).max);
    }

    function test_SelfLiquidationIsAllowedAndUnprofitable() public {
        _aliceAtLimit();
        wethFeed.setPrice(1800e8);
        fund(usdc, alice, 0); // approval only; she repays with the USDC she borrowed
        (uint256 repaid, uint256 seized) = _liquidate(alice, address(usdc), address(weth), type(uint256).max);
        uint256 fee = weth.balanceOf(treasury);
        assertEq(weth.balanceOf(alice), seized - fee);
        assertEq(usdc.balanceOf(alice), 15_000e6 - repaid);
        assertGt(fee, 0, "the protocol fee is the cost of self-liquidation");
    }

    // ---------------------------------------------------------------- bad debt

    function test_CollateralCapAndBadDebtCover() public {
        _aliceAtLimit();
        wethFeed.setPrice(100e8); // collateral worth $1,000 against $15,000 of debt
        fund(usdc, liquidator, 15_000e6);

        vm.prank(treasurer);
        vm.expectRevert(LendingPool.BorrowerHasCollateral.selector);
        pool.coverBadDebt(address(usdc), alice);

        vm.expectEmit(address(pool));
        emit ILendingPool.UnbackedDebt(alice);
        (uint256 repaid, uint256 seized) =
            _liquidate(liquidator, address(usdc), address(weth), type(uint256).max);
        assertEq(seized, 10e18, "seize capped at the collateral balance");
        assertEq(repaid, 952_380_953, "repay recomputed (rounded up): 1000 / 1.05");
        uint256 bad = pool.debtBalanceOf(alice, address(usdc));
        assertEq(bad, 15_000e6 - 952_380_953);

        vm.prank(treasurer);
        vm.expectRevert(LendingPool.InsufficientReserves.selector); // nothing has accrued yet
        pool.coverBadDebt(address(usdc), alice);

        vm.warp(vm.getBlockTimestamp() + 365 days);
        Market memory before = pool.previewMarket(address(usdc));
        assertGt(before.reserves, 0);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, stranger));
        pool.coverBadDebt(address(usdc), alice);

        uint256 debtBefore = pool.debtBalanceOf(alice, address(usdc));
        vm.prank(treasurer);
        uint256 covered = pool.coverBadDebt(address(usdc), alice);
        assertEq(covered, before.reserves, "reserves smaller than the debt: all of them are used");
        Market memory afterM = pool.getMarket(address(usdc));
        assertEq(afterM.reserves, 0);
        assertEq(afterM.cash, before.cash, "no tokens move");
        assertApproxEqAbs(pool.debtBalanceOf(alice, address(usdc)), debtBefore - covered, 1);
        _assertSound(usdc);
    }

    // ---------------------------------------------------------------- availability and rejections

    function test_LiquidationStaysOpenWhilePausedAndStopsOnLiquidationPause() public {
        _aliceAtLimit();
        wethFeed.setPrice(1800e8);
        fund(usdc, liquidator, 15_000e6);

        vm.prank(guardian);
        risk.pauseLiquidations();
        vm.expectRevert(LendingPool.LiquidationPaused.selector);
        _liquidate(liquidator, address(usdc), address(weth), 1e6);
        risk.unpauseLiquidations(); // ADMIN only

        vm.prank(guardian);
        risk.pause(); // ADR-0006: the global pause must not trap underwater positions
        _liquidate(liquidator, address(usdc), address(weth), 1e6);
    }

    function test_OracleOutageFailsClosed() public {
        _aliceAtLimit();
        wethFeed.setPrice(1800e8);
        fund(usdc, liquidator, 15_000e6);
        vm.warp(vm.getBlockTimestamp() + 1 hours + 1); // WETH heartbeat is 1 hour
        usdcFeed.setPrice(1e8);
        (,,, uint256 updatedAt,) = wethFeed.latestRoundData();
        vm.expectRevert(abi.encodeWithSelector(OracleAdapter.StalePrice.selector, address(weth), updatedAt));
        _liquidate(liquidator, address(usdc), address(weth), 1e6);
    }

    function test_Rejections() public {
        _aliceAtLimit();
        wethFeed.setPrice(1800e8);
        fund(usdc, liquidator, 15_000e6);
        fund(weth, liquidator, 1e18);

        vm.expectRevert(LendingPool.ZeroAmount.selector);
        _liquidate(liquidator, address(usdc), address(weth), 0);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.AssetNotListed.selector, stranger));
        _liquidate(liquidator, stranger, address(weth), 1);
        vm.expectRevert(LendingPool.NoDebt.selector); // liquidatable, but owes no WETH
        _liquidate(liquidator, address(weth), address(weth), 1e18);
        vm.expectRevert(LiquidationLib.NoCollateral.selector); // holds no WBTC
        _liquidate(liquidator, address(usdc), address(wbtc), 1e6);
        vm.prank(liquidator);
        vm.expectRevert(LendingPool.PositionHealthy.selector);
        pool.liquidate(bob, address(usdc), address(weth), 1e6);
    }

    // ---------------------------------------------------------------- reserves and treasury

    function test_SweepReservesAndTreasuryWithdrawal() public {
        _aliceAtLimit();
        vm.warp(vm.getBlockTimestamp() + 365 days);
        uint256 reserves = pool.previewMarket(address(usdc)).reserves;
        assertGt(reserves, 0);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, stranger));
        pool.sweepReserves(address(usdc), 1);
        vm.startPrank(treasurer);
        vm.expectRevert(LendingPool.ZeroAmount.selector);
        pool.sweepReserves(address(usdc), 0);
        vm.expectRevert(LendingPool.InsufficientReserves.selector);
        pool.sweepReserves(address(usdc), reserves + 1);

        vm.expectEmit(address(pool));
        emit ILendingPool.ReservesSwept(address(usdc), reserves);
        pool.sweepReserves(address(usdc), reserves);
        vm.stopPrank();
        assertEq(usdc.balanceOf(treasury), reserves);
        assertEq(pool.getMarket(address(usdc)).reserves, 0);
        _assertSound(usdc);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, stranger));
        treasuryContract.withdraw(address(usdc), stranger, 1);

        vm.prank(treasurer);
        vm.expectEmit(treasury);
        emit ProtocolTreasury.TreasuryWithdrawal(address(usdc), carol, reserves);
        treasuryContract.withdraw(address(usdc), carol, reserves);
        assertEq(usdc.balanceOf(carol), reserves);
    }

    /// Reserves are claimable only out of idle cash: an illiquid market cannot be drained by the treasurer.
    function test_SweepCannotExceedCash() public {
        supplyAs(bob, usdc, 10_000e6);
        _deposit(alice, weth, 100e18);
        vm.prank(alice);
        pool.borrow(address(usdc), 10_000e6); // 100% utilization: cash is zero
        vm.warp(vm.getBlockTimestamp() + 30 days);
        uint256 reserves = pool.previewMarket(address(usdc)).reserves;
        vm.prank(treasurer);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.InsufficientLiquidity.selector, address(usdc)));
        pool.sweepReserves(address(usdc), reserves);
    }

    // ---------------------------------------------------------------- properties

    function testFuzz_LiquidationBounds(uint256 price, uint256 amount) public {
        _aliceAtLimit();
        price = bound(price, 100, 1874); // whole dollars, all below the HF = 1 price of $1,875
        amount = bound(amount, 1, 20_000e6);
        wethFeed.setPrice(int256(price * 1e8));
        fund(usdc, liquidator, amount);
        uint256 hfBefore = pool.healthFactor(alice);

        (uint256 repaid, uint256 seized) = _liquidate(liquidator, address(usdc), address(weth), amount);
        uint256 fee = weth.balanceOf(treasury);

        assertLe(repaid, 7500e6, "INV-10 close factor");
        assertLe(repaid, amount);
        assertLe(seized, 10e18, "INV-9 seize <= collateral");
        assertEq(weth.balanceOf(liquidator) + fee, seized);
        // INV-11 in USD: seized value <= repaid value * 1.05 (USDC at $1)
        assertLe(seized * price * 10_000, repaid * 1e12 * 10_500);
        // above HF = LT * (1 + bonus) = 0.84 a liquidation always improves health
        if (hfBefore >= 0.84e18) assertGe(pool.healthFactor(alice), hfBefore, "HF must not fall");
        _assertSound(usdc);
        _assertSound(weth);
    }
}
