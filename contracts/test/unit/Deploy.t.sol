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

    /// Testnet governance: admin and risk changes wait out the delay; pausing and treasury moves do not.
    function test_TestnetGovernanceDelays() public {
        Deploy d = new Deploy();
        DeployMocks.Mocks memory m = d.deployMocks(address(this));
        Deploy.Core memory c = d.deployCore(address(d), m, false, 1 days);

        (bool isAdmin, uint32 adminDelay) = c.gov.hasRole(Roles.ADMIN, address(d));
        (bool isRisk, uint32 riskDelay) = c.gov.hasRole(Roles.RISK_MANAGER, address(d));
        (bool isGuardian, uint32 guardianDelay) = c.gov.hasRole(Roles.GUARDIAN, address(d));
        (bool isTreasurer, uint32 treasurerDelay) = c.gov.hasRole(Roles.TREASURER, address(d));
        assertTrue(isAdmin && isRisk && isGuardian && isTreasurer);
        assertEq(adminDelay, 1 days);
        assertEq(riskDelay, 1 days);
        assertEq(guardianDelay, 0);
        assertEq(treasurerDelay, 0);
        assertEq(c.risk.listedAssets().length, 3); // setup ran before the delay applied

        // a risk change cannot run directly...
        vm.prank(address(d));
        vm.expectRevert();
        c.risk.setCloseFactor(6000);
        // ...it is scheduled, and executes only after the delay
        bytes memory call = abi.encodeCall(c.risk.setCloseFactor, (6000));
        vm.prank(address(d));
        c.gov.schedule(address(c.risk), call, 0);
        vm.prank(address(d));
        vm.expectRevert();
        c.gov.execute(address(c.risk), call);
        vm.warp(block.timestamp + 1 days);
        vm.prank(address(d));
        c.gov.execute(address(c.risk), call);
        assertEq(c.risk.closeFactorBps(), 6000);

        // the guardian pauses at once; unpausing is an admin action, so it waits too
        vm.prank(address(d));
        c.risk.pause();
        assertTrue(c.risk.paused());
        vm.prank(address(d));
        vm.expectRevert();
        c.risk.unpause();
    }

    /// ORACLE_ADMIN in .env is for testnets: ignored locally, and a zero placeholder is refused elsewhere.
    function test_OracleAdminFromEnvironmentOnlyOffLocalChain() public {
        Deploy d = new Deploy();
        address deployer = makeAddr("deployer");
        vm.setEnv("ORACLE_ADMIN", vm.toString(makeAddr("testnet oracle")));
        assertEq(d.oracleAdminFor(deployer), deployer); // chain 31337
        vm.chainId(11_155_111);
        assertEq(d.oracleAdminFor(deployer), makeAddr("testnet oracle"));
        vm.setEnv("ORACLE_ADMIN", vm.toString(address(0)));
        vm.expectRevert(bytes("ORACLE_ADMIN is the zero address: set a real address or remove it from .env"));
        d.oracleAdminFor(deployer);
    }
}
