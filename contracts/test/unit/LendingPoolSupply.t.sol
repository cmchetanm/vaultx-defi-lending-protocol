// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {
    FalseReturnToken,
    FeeOnTransferToken,
    NoReturnToken,
    PausableToken,
    ReentrantToken
} from "../mocks/AdversarialTokens.sol";
import {PoolFixture} from "../utils/PoolFixture.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {LendingPool} from "src/LendingPool.sol";
import {ILendingPool} from "src/interfaces/ILendingPool.sol";
import {Market} from "src/libraries/InterestLib.sol";
import {TokenLib} from "src/libraries/TokenLib.sol";

contract LendingPoolSupplyTest is PoolFixture {
    // ---------------------------------------------------------------- supply / withdraw

    function test_S1_SupplyMintsSharesAtIndexOne() public {
        fund(weth, alice, 10e18);
        vm.expectEmit(address(pool));
        emit ILendingPool.Supply(alice, address(weth), 10e18, 10e18);
        vm.prank(alice);
        uint256 shares = pool.supply(address(weth), 10e18);

        assertEq(shares, 10e18);
        assertEq(pool.supplyBalanceOf(alice, address(weth)), 10e18);
        assertEq(pool.getPosition(alice, address(weth)).supplyShares, 10e18);
        Market memory m = pool.getMarket(address(weth));
        assertEq(m.cash, 10e18);
        assertEq(m.totalSupplyShares, 10e18);
        assertEq(m.supplyIndex, RAY);
        assertEq(poolBalance(address(weth)), 10e18);
        assertEq(weth.balanceOf(alice), 0);
    }

    function test_WithdrawPartialAndMax() public {
        supplyAs(alice, usdc, 1000e6);
        vm.startPrank(alice);
        vm.expectEmit(address(pool));
        emit ILendingPool.Withdraw(alice, address(usdc), 400e6, 400e6);
        assertEq(pool.withdraw(address(usdc), 400e6), 400e6);
        assertEq(pool.withdraw(address(usdc), type(uint256).max), 600e6);
        vm.stopPrank();
        assertEq(usdc.balanceOf(alice), 1000e6);
        assertEq(pool.getPosition(alice, address(usdc)).supplyShares, 0);
        Market memory m = pool.getMarket(address(usdc));
        assertEq(m.cash, 0);
        assertEq(m.totalSupplyShares, 0);
    }

    function test_WithdrawRejections() public {
        supplyAs(alice, usdc, 100e6);
        vm.startPrank(alice);
        vm.expectRevert(LendingPool.ZeroAmount.selector);
        pool.withdraw(address(usdc), 0);
        vm.expectRevert(LendingPool.InsufficientBalance.selector);
        pool.withdraw(address(usdc), 100e6 + 1);
        vm.stopPrank();
        vm.prank(bob); // nothing supplied
        vm.expectRevert(LendingPool.ZeroAmount.selector);
        pool.withdraw(address(usdc), type(uint256).max);
        vm.prank(bob);
        vm.expectRevert(LendingPool.InsufficientBalance.selector);
        pool.withdraw(address(usdc), 1);
    }

    function test_SupplyRejections() public {
        fund(usdc, alice, 1e6);
        vm.startPrank(alice);
        vm.expectRevert(LendingPool.ZeroAmount.selector);
        pool.supply(address(usdc), 0);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.AssetNotListed.selector, stranger));
        pool.supply(stranger, 1);
        vm.stopPrank();

        vm.prank(riskAdmin);
        risk.setAssetFlags(address(usdc), false, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.NotBorrowable.selector, address(usdc)));
        pool.supply(address(usdc), 1e6);
    }

    function test_SupplyCap() public {
        vm.prank(riskAdmin);
        risk.setCaps(address(usdc), 1000e6, NO_CAP, NO_CAP);
        supplyAs(alice, usdc, 1000e6);
        fund(usdc, bob, 1);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.SupplyCapExceeded.selector, address(usdc)));
        pool.supply(address(usdc), 1);
    }

    function testFuzz_MultiUserSupplyWithdrawConservesShares(uint96 a, uint96 b, uint96 c, uint96 w) public {
        uint256 amountA = bound(a, 1, 1e30);
        uint256 amountB = bound(b, 1, 1e30);
        uint256 amountC = bound(c, 1, 1e30);
        supplyAs(alice, weth, amountA);
        supplyAs(bob, weth, amountB);
        supplyAs(carol, weth, amountC);
        uint256 out = bound(w, 1, amountB);
        vm.prank(bob);
        pool.withdraw(address(weth), out);

        Market memory m = pool.getMarket(address(weth));
        uint256 sumShares = pool.getPosition(alice, address(weth)).supplyShares
            + pool.getPosition(bob, address(weth)).supplyShares
            + pool.getPosition(carol, address(weth)).supplyShares;
        assertEq(sumShares, m.totalSupplyShares, "share conservation");
        assertEq(poolBalance(address(weth)), m.cash + m.totalCollateral, "custody");
        assertEq(weth.balanceOf(bob), out);
    }

    // ---------------------------------------------------------------- pause semantics (ADR-0006)

    function test_GlobalPauseBlocksSupplyAndWithdraw() public {
        supplyAs(alice, usdc, 100e6);
        fund(usdc, bob, 1e6);
        vm.prank(guardian);
        risk.pause();
        vm.prank(bob);
        vm.expectRevert(LendingPool.ProtocolPaused.selector);
        pool.supply(address(usdc), 1e6);
        vm.prank(alice);
        vm.expectRevert(LendingPool.ProtocolPaused.selector);
        pool.withdraw(address(usdc), 1e6);
        risk.unpause();
        vm.prank(alice);
        pool.withdraw(address(usdc), 1e6);
    }

    function test_SupplyPauseStillAllowsWithdraw() public {
        supplyAs(alice, usdc, 100e6);
        vm.prank(guardian);
        risk.pauseSupply(address(usdc));
        fund(usdc, bob, 1e6);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.SupplyPaused.selector, address(usdc)));
        pool.supply(address(usdc), 1e6);
        vm.prank(alice);
        assertEq(pool.withdraw(address(usdc), type(uint256).max), 100e6);
    }

    // ---------------------------------------------------------------- donation / share inflation (T6)

    function test_DonationDoesNotChangeAccountingOrShares() public {
        supplyAs(alice, usdc, 1e6);
        usdc.mint(address(pool), 1_000_000e6); // direct transfer, bypassing supply()
        Market memory m = pool.getMarket(address(usdc));
        assertEq(m.cash, 1e6, "cash ignores donations");
        assertEq(m.supplyIndex, RAY, "index unaffected");
        assertEq(pool.supplyBalanceOf(alice, address(usdc)), 1e6);
        // a later supplier receives shares at the same, unmanipulated rate
        assertEq(supplyAs(bob, usdc, 5e6), 5e6);
        assertGe(poolBalance(address(usdc)), m.cash + 5e6);
    }

    // ---------------------------------------------------------------- token compatibility (T1, T15)

    function _listToken(address token) internal {
        risk.listAsset(token, params(7500, 8000, 500, 1000, address(usdcIrm)));
    }

    function test_RejectsFeeOnTransferToken() public {
        FeeOnTransferToken fot = new FeeOnTransferToken(100);
        _listToken(address(fot));
        fot.mint(alice, 1000);
        vm.startPrank(alice);
        fot.approve(address(pool), 1000);
        vm.expectRevert(
            abi.encodeWithSelector(TokenLib.FeeOnTransferNotSupported.selector, address(fot), 1000, 990)
        );
        pool.supply(address(fot), 1000);
        vm.stopPrank();
    }

    function test_RejectsFalseReturningToken() public {
        FalseReturnToken t = new FalseReturnToken();
        _listToken(address(t));
        t.mint(alice, 1000);
        t.setFail(true);
        vm.startPrank(alice);
        t.approve(address(pool), 1000);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(t)));
        pool.supply(address(t), 1000);
        vm.stopPrank();
    }

    function test_SupportsNoReturnToken() public {
        NoReturnToken t = new NoReturnToken();
        _listToken(address(t));
        t.mint(alice, 1000);
        vm.startPrank(alice);
        t.approve(address(pool), 1000);
        pool.supply(address(t), 1000);
        assertEq(pool.withdraw(address(t), type(uint256).max), 1000);
        vm.stopPrank();
        assertEq(t.balanceOf(alice), 1000);
    }

    function test_ReentrancyThroughTokenHookIsBlocked() public {
        ReentrantToken t = new ReentrantToken();
        _listToken(address(t));
        t.mint(alice, 1000);
        vm.prank(alice);
        t.approve(address(pool), 1000);
        // during the pull, the token re-enters the pool and tries to withdraw
        t.setHook(address(pool), abi.encodeCall(LendingPool.withdraw, (address(t), 1)));
        vm.prank(alice);
        pool.supply(address(t), 1000);
        assertFalse(t.lastHookSucceeded(), "re-entry must fail");
        assertEq(bytes4(t.lastHookReturn()), ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        assertEq(pool.getMarket(address(t)).cash, 1000);
    }

    function test_PausedTokenRevertsAtomically() public {
        PausableToken t = new PausableToken();
        _listToken(address(t));
        t.mint(alice, 1000);
        vm.startPrank(alice);
        t.approve(address(pool), 1000);
        pool.supply(address(t), 1000);
        t.setPaused(true);
        vm.expectRevert(PausableToken.TokenPaused.selector);
        pool.withdraw(address(t), 500);
        vm.stopPrank();
        assertEq(pool.getPosition(alice, address(t)).supplyShares, 1000, "no partial state change");
    }

    // ---------------------------------------------------------------- accrual entry points

    function test_MarketLazilyInitialisesAndPreviewMatches() public {
        Market memory preview = pool.previewMarket(address(wbtc));
        assertEq(preview.supplyIndex, RAY);
        assertEq(preview.borrowIndex, RAY);
        assertEq(pool.getMarket(address(wbtc)).supplyIndex, 0, "not stored until touched");
        pool.accrue(address(wbtc));
        assertEq(pool.getMarket(address(wbtc)).supplyIndex, RAY);
        assertEq(pool.getMarket(address(wbtc)).lastAccrual, block.timestamp);
    }

    function test_AccrueIsPermissionlessAndRejectsUnlisted() public {
        vm.prank(stranger);
        pool.accrue(address(usdc));
        vm.expectRevert(abi.encodeWithSelector(LendingPool.AssetNotListed.selector, stranger));
        pool.accrue(stranger);
    }

    function test_RiskManagerHookAccruesThePool() public {
        supplyAs(alice, usdc, 100e6);
        uint256 t0 = vm.getBlockTimestamp();
        vm.warp(t0 + 1 days);
        vm.prank(riskAdmin);
        risk.setReserveFactor(address(usdc), 2000);
        assertEq(pool.getMarket(address(usdc)).lastAccrual, t0 + 1 days);
    }
}
