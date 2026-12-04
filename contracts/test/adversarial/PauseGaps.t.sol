// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AdversarialBase} from "./AdversarialBase.sol";
import {LendingPool} from "src/LendingPool.sol";
import {HealthLib} from "src/libraries/HealthLib.sol";

/// @notice T10 (pause gaps, ADR-0006). A pause must never trap a borrower: while paused, interest keeps
///         accruing, so repaying, adding collateral and liquidation must all stay open.
contract PauseGapsTest is AdversarialBase {
    function test_PausedBorrowerCanDefendAndLiquidatorsCanAct() public {
        aliceAtLimit();
        deposit(carol, weth, 10e18);
        vm.prank(carol);
        pool.borrow(address(usdc), 15_000e6);

        vm.prank(guardian);
        risk.pause();
        vm.warp(vm.getBlockTimestamp() + 30 days);
        refreshFeeds();
        wethFeed.setPrice(1850e8); // 10 * 1,850 * 0.80 = 14,800 < debt: both borrowers are now liquidatable
        uint256 debt = pool.debtBalanceOf(alice, address(usdc));
        assertGt(debt, 15_000e6, "interest accrues while paused");
        assertTrue(HealthLib.isLiquidatable(pool.accountHealth(alice)));

        // blocked: everything that adds risk or removes liquidity
        vm.startPrank(alice);
        vm.expectRevert(LendingPool.ProtocolPaused.selector);
        pool.borrow(address(usdc), 1);
        vm.expectRevert(LendingPool.ProtocolPaused.selector);
        pool.withdrawCollateral(address(weth), 1);
        vm.expectRevert(LendingPool.ProtocolPaused.selector);
        pool.supply(address(usdc), 1);
        vm.expectRevert(LendingPool.ProtocolPaused.selector);
        pool.withdraw(address(usdc), 1);
        vm.stopPrank();

        // open: alice defends herself
        fund(usdc, alice, 1000e6);
        vm.prank(alice);
        pool.repay(address(usdc), 1000e6, alice);
        deposit(alice, weth, 1e18);
        assertFalse(HealthLib.isLiquidatable(pool.accountHealth(alice)), "alice restored her position");

        // open: carol, who did not, can be liquidated
        fund(usdc, liquidator, 15_000e6);
        vm.prank(liquidator);
        pool.liquidate(carol, address(usdc), address(weth), type(uint256).max);
        assertSound(address(usdc));
        assertSound(address(weth));
    }

    function test_LiquidationPauseStillAllowsRepayAndDeposit() public {
        aliceAtLimit();
        vm.prank(guardian);
        risk.pauseLiquidations();
        fund(usdc, alice, 1000e6);
        vm.prank(alice);
        pool.repay(address(usdc), 1000e6, alice);
        deposit(alice, weth, 1e18);
        vm.prank(alice);
        pool.borrow(address(usdc), 1e6); // normal operation continues
    }

    function test_PerAssetPausesAreScoped() public {
        aliceAtLimit();
        vm.startPrank(guardian);
        risk.pauseBorrow(address(usdc));
        risk.pauseSupply(address(usdc));
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.BorrowPaused.selector, address(usdc)));
        pool.borrow(address(usdc), 1);
        supplyAs(carol, weth, 10e18); // other markets unaffected
        deposit(bob, wbtc, 1e8);
        vm.prank(bob);
        pool.borrow(address(weth), 1e18);
        vm.prank(bob);
        pool.withdraw(address(usdc), 1000e6); // supply pause never blocks exits
    }

    function test_OnlyAdminUnpauses() public {
        vm.prank(guardian);
        risk.pause();
        vm.prank(guardian);
        vm.expectRevert();
        risk.unpause();
        risk.unpause(); // the test contract is ADMIN
        assertFalse(risk.paused());
    }
}
