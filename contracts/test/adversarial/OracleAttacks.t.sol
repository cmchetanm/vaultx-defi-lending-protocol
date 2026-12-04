// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AdversarialBase} from "./AdversarialBase.sol";
import {LendingPool} from "src/LendingPool.sol";
import {OracleAdapter} from "src/OracleAdapter.sol";
import {HealthLib} from "src/libraries/HealthLib.sol";

/// @notice T4 (oracle manipulation and invalid data) and T5 (oracle outage) at the pool level. The adapter's
///         individual validation branches are unit-tested in OracleAdapter.t.sol; here the question is what the
///         pool does with each failure: risk-increasing actions must fail closed, exits must stay open.
contract OracleAttacksTest is AdversarialBase {
    function setUp() public override {
        super.setUp();
        aliceAtLimit();
        deposit(carol, weth, 1e18); // debt-free collateral holder
        fund(usdc, liquidator, 15_000e6);
        fund(usdc, alice, 1000e6);
    }

    /// Every risk-increasing action that needs the broken price reverts with `err`; every exit stays open.
    function _assertFailsClosed(bytes memory err) internal {
        vm.prank(alice);
        vm.expectRevert(err);
        pool.borrow(address(usdc), 1e6);
        vm.prank(alice);
        vm.expectRevert(err);
        pool.withdrawCollateral(address(weth), 1);
        vm.prank(liquidator);
        vm.expectRevert(err);
        pool.liquidate(alice, address(usdc), address(weth), 1e6);

        vm.prank(alice);
        pool.repay(address(usdc), 100e6, alice); // repay needs no price
        deposit(alice, weth, 1e18); // adding collateral needs no price
        vm.prank(bob);
        pool.withdraw(address(usdc), 1000e6); // supplied assets are never collateral (ADR-0005)
        vm.prank(carol);
        pool.withdrawCollateral(address(weth), 1e18); // a debt-free account needs no price
    }

    function test_RevertingFeed() public {
        wethFeed.setShouldRevert(true);
        _assertFailsClosed(abi.encodeWithSelector(OracleAdapter.OracleUnavailable.selector, address(weth)));
    }

    function test_ZeroPrice() public {
        wethFeed.setPrice(0);
        _assertFailsClosed(
            abi.encodeWithSelector(OracleAdapter.InvalidPrice.selector, address(weth), int256(0))
        );
    }

    function test_NegativePrice() public {
        wethFeed.setPrice(-1);
        _assertFailsClosed(
            abi.encodeWithSelector(OracleAdapter.InvalidPrice.selector, address(weth), int256(-1))
        );
    }

    function test_FuturePrice() public {
        uint256 future = block.timestamp + 1;
        wethFeed.setPriceAt(2000e8, future);
        _assertFailsClosed(abi.encodeWithSelector(OracleAdapter.FuturePrice.selector, address(weth), future));
    }

    function test_StalePrice() public {
        vm.warp(vm.getBlockTimestamp() + 1 hours + 1);
        usdcFeed.setPrice(1e8);
        (,,, uint256 updatedAt,) = wethFeed.latestRoundData();
        _assertFailsClosed(
            abi.encodeWithSelector(OracleAdapter.StalePrice.selector, address(weth), updatedAt)
        );
    }

    function test_PriceAboveCeiling() public {
        int256 tooHigh = int256(uint256(type(uint128).max / 1e10) + 1); // WAD value would exceed MAX_PRICE
        wethFeed.setPrice(tooHigh);
        _assertFailsClosed(
            abi.encodeWithSelector(OracleAdapter.InvalidPrice.selector, address(weth), tooHigh)
        );
    }

    /// The largest and smallest accepted prices with very large balances never overflow the health math.
    function test_ExtremeValidPricesDoNotOverflow() public {
        deposit(carol, wbtc, 1e30); // 10^22 WBTC
        wbtcFeed.setPrice(int256(uint256(type(uint128).max / 1e10))); // highest price the adapter accepts
        HealthLib.AccountHealth memory h = pool.accountHealth(carol);
        assertGt(h.collateralValue, 0);
        wbtcFeed.setPrice(1); // $0.00000001
        h = pool.accountHealth(carol);
        assertEq(h.collateralValue, 1e30 * 1e10 / 1e8 + 2000e18, "WBTC at 1e10 WAD plus 1 WETH at $2,000");
    }

    /// T4 residual, documented rather than prevented: VaultX trusts push oracles. A manipulated high price lets
    /// a borrower borrow more; once the price is corrected the position is liquidatable, and the pool stays
    /// solvent as long as the liquidation is profitable (collateral value covers repay + bonus).
    function test_InflatedPriceIsBoundedByLtvAndCorrectedByLiquidation() public {
        deposit(carol, weth, 9e18); // carol now has 10 WETH
        wethFeed.setPrice(3000e8); // manipulated +50%
        vm.prank(carol);
        pool.borrow(address(usdc), 22_500e6); // 75% of $30,000
        wethFeed.setPrice(2000e8); // corrected
        assertTrue(HealthLib.isLiquidatable(pool.accountHealth(carol)));
        vm.prank(liquidator);
        pool.liquidate(carol, address(usdc), address(weth), type(uint256).max);
        assertSound(address(usdc));
        assertSound(address(weth));
    }
}
