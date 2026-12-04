// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AdversarialBase} from "./AdversarialBase.sol";
import {Market} from "src/libraries/InterestLib.sol";
import {MathLib} from "src/libraries/MathLib.sol";

/// @notice T9 (extreme timestamps and long dormancy). See F-018 for the index-overflow horizon.
contract TimeAttacksTest is AdversarialBase {
    /// WETH market at 100% utilization: the preset curve's highest rate (1% + 3.5% + 80% = 84.5% APR).
    function _fullUtilization() internal {
        supplyAs(bob, weth, 100e18);
        deposit(alice, wbtc, 100e8);
        vm.prank(alice);
        pool.borrow(address(weth), 100e18);
    }

    /// Fifty untouched years settle in one linear step: index = 1 + rate * dt, solvency holds.
    function test_LongDormancyAccruesInOneStep() public {
        _fullUtilization();
        uint256 rate = wethIrm.borrowRate(MathLib.RAY);
        uint256 dt = 50 * 365 days;
        vm.warp(vm.getBlockTimestamp() + dt);
        pool.accrue(address(weth));
        assertEq(pool.getMarket(address(weth)).borrowIndex, MathLib.RAY + rate * dt);
        assertSound(address(weth));
    }

    /// With monthly accrual at full utilization the preset curve keeps working for a century
    /// (it overflows only after ~141 years; F-018).
    function test_PresetCurveSurvivesACenturyOfMonthlyAccrual() public {
        _fullUtilization();
        for (uint256 i; i < 100 * 12; ++i) {
            vm.warp(vm.getBlockTimestamp() + 30 days);
            pool.accrue(address(weth));
        }
        Market memory m = pool.getMarket(address(weth));
        assertGt(m.borrowIndex, 1e50, "debt compounded by more than 10^23x");
        assertSound(address(weth));
    }

    /// Several actions in the same block accrue exactly once; no interest and no event for dt = 0.
    function test_SameBlockActionsAccrueOnce() public {
        _fullUtilization();
        vm.warp(vm.getBlockTimestamp() + 1 days);
        pool.accrue(address(weth));
        Market memory before = pool.getMarket(address(weth));
        vm.recordLogs();
        pool.accrue(address(weth));
        assertEq(vm.getRecordedLogs().length, 0, "no Accrued event for zero elapsed time");
        Market memory afterM = pool.getMarket(address(weth));
        assertEq(afterM.borrowIndex, before.borrowIndex);
        assertEq(afterM.supplyIndex, before.supplyIndex);
        assertEq(afterM.reserves, before.reserves);
    }

    /// Accrual of an untouched market is lazy: the first touch after listing does not charge interest for
    /// the time between listing and first use.
    function test_FirstTouchStartsTheClock() public {
        vm.warp(vm.getBlockTimestamp() + 10 * 365 days);
        refreshFeeds();
        uint256 shares = supplyAs(bob, usdc, 1000e6);
        assertEq(shares, 1000e6);
        Market memory m = pool.getMarket(address(usdc));
        assertEq(m.supplyIndex, MathLib.RAY);
        assertEq(m.lastAccrual, block.timestamp);
    }
}
