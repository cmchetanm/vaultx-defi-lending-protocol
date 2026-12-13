// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Test} from "forge-std/Test.sol";
import {Demo} from "script/Demo.s.sol";
import {Deploy} from "script/Deploy.s.sol";
import {DeployMocks} from "script/DeployMocks.s.sol";

/// @notice The demo script's phases against a fresh deployment from the deploy script, as `make demo-local` runs
///         them (with a time warp between opening and the crash).
contract DemoTest is Test {
    // The developer's .env (exported by make) may hold testnet keys: each test sets what it relies on.
    Demo internal demo;
    Demo.Deployment internal d;
    Demo.Keys internal k;

    function setUp() public {
        demo = new Demo();
        k = demo.loadKeys(); // chain 31337 and no *_KEY variables: Anvil's development accounts
        Deploy dep = new Deploy();
        DeployMocks.Mocks memory m = dep.deployMocks(vm.addr(k.oracle));
        Deploy.Core memory c = dep.deployCore(address(dep), m, true);
        d = Demo.Deployment({
            pool: c.pool,
            risk: c.risk,
            usdc: address(m.usdc),
            weth: address(m.weth),
            wbtc: address(m.wbtc),
            usdcFeed: m.usdcFeed,
            wethFeed: m.wethFeed,
            wbtcFeed: m.wbtcFeed
        });
    }

    function test_LocalKeysAreAnvilAccounts() public view {
        assertEq(vm.addr(k.oracle), 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266);
        assertEq(vm.addr(k.supplier), 0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC);
        assertEq(vm.addr(k.borrower), 0x90F79bf6EB2c4f870365E785982E1f101E93b906);
        assertEq(vm.addr(k.liquidator), 0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65);
    }

    function test_LocalChainIgnoresKeysInTheEnvironment() public {
        vm.setEnv("ORACLE_KEY", vm.toString(uint256(keccak256("some testnet key"))));
        assertEq(vm.addr(demo.loadKeys().oracle), 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266);
    }

    function test_OtherChainsRequireKeysFromTheEnvironment() public {
        vm.setEnv("ORACLE_KEY", "0"); // unset, whatever the developer's .env holds
        vm.chainId(11_155_111);
        vm.expectRevert(abi.encodeWithSelector(Demo.MissingKey.selector, "ORACLE_KEY"));
        demo.loadKeys();
    }

    function test_PhasesOpenCrashLiquidateRestore() public {
        address borrower = vm.addr(k.borrower);
        address liquidator = vm.addr(k.liquidator);

        demo.runPhase("open", d, k);
        assertEq(d.pool.debtBalanceOf(borrower, d.usdc), 7000e6);
        assertGt(d.pool.healthFactor(borrower), 1e18);

        vm.warp(block.timestamp + 30 days); // interest accrues; every feed is now stale
        demo.runPhase("crash", d, k); // fresh prices, WETH at $1,700
        uint256 debt = d.pool.debtBalanceOf(borrower, d.usdc);
        assertGt(debt, 7000e6);
        assertLt(d.pool.healthFactor(borrower), 1e18);

        demo.runPhase("liquidate", d, k);
        uint256 seized = IERC20(d.weth).balanceOf(liquidator);
        assertGt(seized, 0);
        assertApproxEqAbs(d.pool.debtBalanceOf(borrower, d.usdc), debt - debt / 2, 1);
        assertGt(d.pool.healthFactor(borrower), 1e18); // a 50% repayment restores this position
        assertEq(IERC20(d.usdc).allowance(liquidator, address(d.pool)), 0); // exact approval, fully used

        vm.expectRevert(); // healthy now: nothing to liquidate
        demo.runPhase("liquidate", d, k);

        demo.runPhase("restore", d, k);
        (, int256 weth,,,) = d.wethFeed.latestRoundData();
        assertEq(weth, 2000e8);
    }

    function test_UnknownPhaseReverts() public {
        vm.expectRevert(abi.encodeWithSelector(Demo.UnknownPhase.selector, "explode"));
        demo.runPhase("explode", d, k);
    }

    function test_ReadsTheDeploymentManifest() public {
        string memory file = "test-demo-manifest.json";
        string memory a = "assets";
        vm.serializeString(a, "USDC", _asset("u", d.usdc, address(d.usdcFeed)));
        vm.serializeString(a, "WETH", _asset("w", d.weth, address(d.wethFeed)));
        string memory assets = vm.serializeString(a, "WBTC", _asset("b", d.wbtc, address(d.wbtcFeed)));
        vm.serializeAddress("m", "lendingPool", address(d.pool));
        vm.serializeAddress("m", "riskManager", address(d.risk));
        string memory json = vm.serializeString("m", "assets", assets);
        string memory path = string.concat(vm.projectRoot(), "/deployments/", file);
        vm.writeJson(json, path);
        vm.setEnv("DEPLOYMENT_FILE", file);

        Demo.Deployment memory got = demo.loadDeployment();
        vm.removeFile(path);
        assertEq(address(got.pool), address(d.pool));
        assertEq(address(got.risk), address(d.risk));
        assertEq(got.weth, d.weth);
        assertEq(address(got.wbtcFeed), address(d.wbtcFeed));
    }

    function _asset(string memory key, address token, address feed) internal returns (string memory) {
        vm.serializeAddress(key, "token", token);
        return vm.serializeAddress(key, "feed", feed);
    }
}
