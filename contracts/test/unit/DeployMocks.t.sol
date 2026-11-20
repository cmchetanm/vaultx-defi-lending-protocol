// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployMocks} from "script/DeployMocks.s.sol";

contract DeployMocksTest is Test {
    function test_DeploysAssetsAndFeedsWithPresetPrices() public {
        address admin = makeAddr("oracleAdmin");
        DeployMocks.Mocks memory m = new DeployMocks().deployMocks(admin);
        assertEq(m.usdc.decimals(), 6);
        assertEq(m.wbtc.decimals(), 8);
        assertEq(m.weth.decimals(), 18);
        (, int256 p,,,) = m.wethFeed.latestRoundData();
        assertEq(p, 2000e8);
        (, p,,,) = m.wbtcFeed.latestRoundData();
        assertEq(p, 60_000e8);
        (, p,,,) = m.usdcFeed.latestRoundData();
        assertEq(p, 1e8);
        assertEq(m.wethFeed.owner(), admin);
    }
}
