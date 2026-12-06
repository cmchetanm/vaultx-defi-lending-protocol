// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "script/Deploy.s.sol";
import {DeployMocks} from "script/DeployMocks.s.sol";
import {Roles} from "src/libraries/Roles.sol";

contract DeployTest is Test {
    /// The script wires the protocol exactly like the test fixtures: three preset markets, roles mapped,
    /// and a working pool (a supply and a borrow go through).
    function test_DeploysAWorkingProtocol() public {
        Deploy d = new Deploy();
        DeployMocks.Mocks memory m = d.deployMocks(address(this));
        // the script contract is the deployer, so it is ADMIN (as the broadcaster is on a real chain)
        Deploy.Core memory c = d.deployCore(address(d), m, true);

        assertEq(c.risk.listedAssets().length, 3);
        assertEq(address(c.pool.RISK_MANAGER()), address(c.risk));
        assertEq(c.pool.TREASURY(), address(c.treasury));
        (bool isTreasurer,) = c.gov.hasRole(Roles.TREASURER, address(d));
        assertTrue(isTreasurer);
        assertEq(c.oracle.getPrice(address(m.weth)), 2000e18);

        address user = makeAddr("user");
        m.usdc.mint(user, 1000e6);
        vm.deal(user, 1 ether);
        vm.startPrank(user);
        m.usdc.approve(address(c.pool), type(uint256).max);
        c.pool.supply(address(m.usdc), 1000e6);
        m.weth.deposit{value: 1 ether}();
        m.weth.approve(address(c.pool), type(uint256).max);
        c.pool.depositCollateral(address(m.weth), 1 ether, user);
        c.pool.borrow(address(m.usdc), 500e6);
        vm.stopPrank();
        assertEq(c.pool.debtBalanceOf(user, address(m.usdc)), 500e6);
    }
}
