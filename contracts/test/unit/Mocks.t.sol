// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {
    FalseReturnToken,
    FeeOnTransferToken,
    NoReturnToken,
    PausableToken,
    ReentrantToken
} from "../mocks/AdversarialTokens.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Test} from "forge-std/Test.sol";
import {MockAggregatorV3} from "src/mocks/MockAggregatorV3.sol";
import {MockERC20} from "src/mocks/MockERC20.sol";
import {MockWETH} from "src/mocks/MockWETH.sol";

/// @dev Thin wrapper so SafeERC20 reverts can be observed with expectRevert.
contract SafeCaller {
    using SafeERC20 for IERC20;

    function pull(IERC20 token, address from, uint256 amount) external {
        token.safeTransferFrom(from, address(this), amount);
    }

    function push(IERC20 token, address to, uint256 amount) external {
        token.safeTransfer(to, amount);
    }
}

contract MocksTest is Test {
    address internal alice = makeAddr("alice");
    SafeCaller internal caller;

    function setUp() public {
        caller = new SafeCaller();
    }

    function test_MockERC20_DecimalsAndFaucet() public {
        MockERC20 usdc = new MockERC20("Mock USD Coin", "USDC", 6, 1_000_000e6);
        MockERC20 wbtc = new MockERC20("Mock Wrapped BTC", "WBTC", 8, 100e8);
        assertEq(usdc.decimals(), 6);
        assertEq(wbtc.decimals(), 8);
        vm.prank(alice);
        usdc.mint(alice, 1_000_000e6);
        assertEq(usdc.balanceOf(alice), 1_000_000e6);
        vm.expectRevert(
            abi.encodeWithSelector(MockERC20.MintCapExceeded.selector, 1_000_000e6 + 1, 1_000_000e6)
        );
        usdc.mint(alice, 1_000_000e6 + 1);
    }

    function test_MockWETH_WrapUnwrap() public {
        MockWETH weth = new MockWETH();
        assertEq(weth.decimals(), 18);
        vm.deal(alice, 2 ether);
        vm.startPrank(alice);
        weth.deposit{value: 2 ether}();
        weth.withdraw(1 ether);
        vm.stopPrank();
        assertEq(weth.balanceOf(alice), 1 ether);
        assertEq(alice.balance, 1 ether);
    }

    function test_Aggregator_PriceUpdatesAndRounds() public {
        MockAggregatorV3 feed = new MockAggregatorV3(8, "ETH / USD", 2000e8, address(this));
        (uint80 id, int256 answer,, uint256 updatedAt, uint80 answeredIn) = feed.latestRoundData();
        assertEq(id, 1);
        assertEq(answer, 2000e8);
        uint256 t0 = vm.getBlockTimestamp();
        assertEq(updatedAt, t0);
        assertEq(answeredIn, 1);

        vm.warp(t0 + 100);
        feed.setPrice(1800e8);
        (id, answer,, updatedAt,) = feed.latestRoundData();
        assertEq(id, 2);
        assertEq(answer, 1800e8);
        assertEq(updatedAt, t0 + 100);
        (, int256 old,,,) = feed.getRoundData(1);
        assertEq(old, 2000e8);
    }

    function test_Aggregator_FaultInjection() public {
        MockAggregatorV3 feed = new MockAggregatorV3(8, "ETH / USD", 2000e8, address(this));
        feed.setRoundData(-1, 0, 0, 0);
        (, int256 answer,, uint256 updatedAt, uint80 answeredIn) = feed.latestRoundData();
        assertEq(answer, -1);
        assertEq(updatedAt, 0);
        assertEq(answeredIn, 0);
        feed.setShouldRevert(true);
        vm.expectRevert(MockAggregatorV3.FeedReverted.selector);
        feed.latestRoundData();
    }

    function test_Aggregator_OnlyOwner() public {
        MockAggregatorV3 feed = new MockAggregatorV3(8, "ETH / USD", 2000e8, address(this));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        feed.setPrice(1);
    }

    function test_SafeERC20_HandlesNoReturnToken() public {
        NoReturnToken t = new NoReturnToken();
        t.mint(alice, 100);
        vm.prank(alice);
        t.approve(address(caller), 100);
        caller.pull(IERC20(address(t)), alice, 60);
        assertEq(t.balanceOf(address(caller)), 60);
        caller.push(IERC20(address(t)), alice, 10);
        assertEq(t.balanceOf(alice), 50);
    }

    function test_SafeERC20_RejectsFalseReturn() public {
        FalseReturnToken t = new FalseReturnToken();
        t.mint(address(caller), 100);
        t.setFail(true);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(t)));
        caller.push(IERC20(address(t)), alice, 1);
    }

    function test_FeeOnTransfer_DeliversLessThanAmount() public {
        FeeOnTransferToken t = new FeeOnTransferToken(100); // 1%
        t.mint(alice, 10_000);
        vm.prank(alice);
        t.transfer(address(caller), 10_000);
        assertEq(t.balanceOf(address(caller)), 9900); // pool must detect this via a balance delta
    }

    function test_ReentrantToken_InvokesHookDuringTransfer() public {
        ReentrantToken t = new ReentrantToken();
        Counter c = new Counter();
        t.mint(alice, 10);
        t.setHook(address(c), abi.encodeCall(Counter.hit, ()));
        vm.prank(alice);
        t.transfer(address(this), 1);
        assertEq(c.hits(), 1);
        assertTrue(t.lastHookSucceeded());
    }

    function test_PausableToken_RevertsWhilePaused() public {
        PausableToken t = new PausableToken();
        t.mint(alice, 10);
        t.setPaused(true);
        vm.prank(alice);
        vm.expectRevert(PausableToken.TokenPaused.selector);
        t.transfer(address(this), 1);
    }
}

contract Counter {
    uint256 public hits;

    function hit() external {
        hits++;
    }
}
