// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ReentrantToken} from "../mocks/AdversarialTokens.sol";
import {AdversarialBase} from "./AdversarialBase.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {LendingPool} from "src/LendingPool.sol";
import {MockAggregatorV3} from "src/mocks/MockAggregatorV3.sol";

/// @notice T3 (reentrancy). A token with ERC-777-style transfer hooks is listed as a full market; every pool
///         entry point that moves it gets a hook that tries to re-enter the pool mid-call.
contract ReentrancyAttacksTest is AdversarialBase {
    ReentrantToken internal rt;
    MockAggregatorV3 internal rtFeed;

    function setUp() public override {
        super.setUp();
        rt = new ReentrantToken();
        rtFeed = new MockAggregatorV3(8, "RT / USD", 1e8, address(this));
        risk.listAsset(address(rt), params(7000, 7500, 500, 1000, address(wethIrm)));
        oracle.setFeed(address(rt), rtFeed, 1 hours);
    }

    function _mintApprove(address who, uint256 amount) internal {
        rt.mint(who, amount);
        vm.prank(who);
        rt.approve(address(pool), type(uint256).max);
    }

    function _assertHookBlocked() internal view {
        assertFalse(rt.lastHookSucceeded(), "re-entry must fail");
        assertEq(
            bytes4(rt.lastHookReturn()),
            ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector,
            "blocked by the reentrancy guard"
        );
    }

    /// Repay pulls the token; the hook tries to borrow again inside the same call.
    function test_RepayHookCannotReenter() public {
        _mintApprove(bob, 1000e18);
        vm.prank(bob);
        pool.supply(address(rt), 1000e18);
        deposit(alice, weth, 10e18);
        vm.prank(alice);
        pool.borrow(address(rt), 100e18);

        rt.setHook(address(pool), abi.encodeCall(LendingPool.borrow, (address(rt), 1e18)));
        vm.prank(alice);
        rt.approve(address(pool), type(uint256).max);
        vm.prank(alice);
        pool.repay(address(rt), 50e18, alice);
        _assertHookBlocked();
        assertEq(pool.debtBalanceOf(alice, address(rt)), 50e18);
        assertSound(address(rt));
    }

    /// withdrawCollateral pushes the token; the hook tries to withdraw again (double withdrawal).
    function test_WithdrawCollateralHookCannotReenter() public {
        _mintApprove(alice, 10e18);
        vm.prank(alice);
        pool.depositCollateral(address(rt), 10e18, alice);

        rt.setHook(address(pool), abi.encodeCall(LendingPool.withdrawCollateral, (address(rt), 5e18)));
        vm.prank(alice);
        pool.withdrawCollateral(address(rt), 5e18);
        _assertHookBlocked();
        assertEq(pool.getPosition(alice, address(rt)).collateral, 5e18);
        assertEq(rt.balanceOf(address(pool)), 5e18);
    }

    /// Liquidation pushes seized collateral to the liquidator; the hook tries to liquidate again.
    function test_LiquidationHookCannotReenter() public {
        supplyAs(bob, usdc, 100_000e6);
        _mintApprove(alice, 10_000e18);
        vm.prank(alice);
        pool.depositCollateral(address(rt), 10_000e18, alice);
        vm.prank(alice);
        pool.borrow(address(usdc), 7000e6); // 70% LTV at $1
        rtFeed.setPrice(0.9e8); // 9,000 * 0.75 = 6,750 < 7,000

        fund(usdc, liquidator, 10_000e6);
        rt.setHook(
            address(pool), abi.encodeCall(LendingPool.liquidate, (alice, address(usdc), address(rt), 1000e6))
        );
        vm.prank(liquidator);
        (uint256 repaid,) = pool.liquidate(alice, address(usdc), address(rt), 1000e6);
        _assertHookBlocked();
        assertEq(repaid, 1000e6);
        assertEq(pool.debtBalanceOf(alice, address(usdc)), 6000e6, "only the outer liquidation happened");
        assertSound(address(rt));
        assertSound(address(usdc));
    }

    /// Read-only reentrancy: views are not guarded, but checks-effects-interactions means a hook running
    /// during the token transfer already sees the settled state, never a half-updated one.
    function test_ViewsDuringHookSeeSettledState() public {
        _mintApprove(bob, 1000e18);
        vm.prank(bob);
        pool.supply(address(rt), 1000e18);
        deposit(alice, weth, 10e18);
        vm.prank(alice);
        pool.borrow(address(rt), 100e18);

        rt.setHook(address(pool), abi.encodeCall(LendingPool.debtBalanceOf, (alice, address(rt))));
        vm.prank(alice);
        rt.approve(address(pool), type(uint256).max);
        vm.prank(alice);
        pool.repay(address(rt), 40e18, alice);
        assertTrue(rt.lastHookSucceeded());
        assertEq(abi.decode(rt.lastHookReturn(), (uint256)), 60e18, "the hook observed the post-repay debt");
    }
}
