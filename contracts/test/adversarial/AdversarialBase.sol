// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {PoolFixture} from "../utils/PoolFixture.sol";
import {Market} from "src/libraries/InterestLib.sol";
import {SharesLib} from "src/libraries/SharesLib.sol";
import {MockERC20} from "src/mocks/MockERC20.sol";

/// @notice Shared helpers for the adversarial suite (threat model T1-T20, docs/threat-model.md).
abstract contract AdversarialBase is PoolFixture {
    using SharesLib for uint256;

    address internal liquidator = makeAddr("liquidator");

    function deposit(address who, MockERC20 token, uint256 amount) internal {
        fund(token, who, amount);
        vm.prank(who);
        pool.depositCollateral(address(token), amount, who);
    }

    /// Bob supplies 100,000 USDC; Alice deposits 10 WETH and borrows her full 75% LTV (15,000 USDC).
    function aliceAtLimit() internal {
        supplyAs(bob, usdc, 100_000e6);
        deposit(alice, weth, 10e18);
        vm.prank(alice);
        pool.borrow(address(usdc), 15_000e6);
    }

    function refreshFeeds() internal {
        (, int256 u,,,) = usdcFeed.latestRoundData();
        (, int256 e,,,) = wethFeed.latestRoundData();
        (, int256 b,,,) = wbtcFeed.latestRoundData();
        usdcFeed.setPrice(u);
        wethFeed.setPrice(e);
        wbtcFeed.setPrice(b);
    }

    function assertSound(address token) internal view {
        Market memory m = pool.previewMarket(token);
        assertEq(MockERC20(token).balanceOf(address(pool)), m.cash + m.totalCollateral, "INV-1 custody");
        assertGe(
            m.cash + m.totalDebtShares.toDebtAssetsUp(m.borrowIndex),
            m.totalSupplyShares.toSupplyAssetsDown(m.supplyIndex) + m.reserves,
            "INV-5 solvency"
        );
    }
}
