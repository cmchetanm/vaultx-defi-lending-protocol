// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ConfigFixture} from "./ConfigFixture.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {LendingPool} from "src/LendingPool.sol";
import {MockERC20} from "src/mocks/MockERC20.sol";

/// @notice ConfigFixture + a LendingPool wired to it with the preset USDC/WETH/WBTC markets listed.
abstract contract PoolFixture is ConfigFixture {
    LendingPool internal pool;
    address internal treasury = makeAddr("treasury");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    function setUp() public virtual override {
        super.setUp();
        pool = new LendingPool(address(gov), risk, oracle, treasury);
        risk.setPool(address(pool));
        listPresetAssets();
    }

    function fund(MockERC20 token, address who, uint256 amount) internal {
        token.mint(who, amount);
        vm.prank(who);
        token.approve(address(pool), type(uint256).max);
    }

    function supplyAs(address who, MockERC20 token, uint256 amount) internal returns (uint256 shares) {
        fund(token, who, amount);
        vm.prank(who);
        shares = pool.supply(address(token), amount);
    }

    function poolBalance(address token) internal view returns (uint256) {
        return IERC20(token).balanceOf(address(pool));
    }
}
