// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {MockAggregatorV3} from "src/mocks/MockAggregatorV3.sol";
import {MockERC20} from "src/mocks/MockERC20.sol";
import {MockWETH} from "src/mocks/MockWETH.sol";

/// @notice Deploys the mock assets and Chainlink-compatible mock feeds used locally and on Sepolia.
/// @dev Prices match research/reference-model/vaultx_model/presets.py. Feeds use 8 decimals, like Chainlink USD feeds.
///      Usage (Anvil, no key in the repo):
///        forge script script/DeployMocks.s.sol --rpc-url http://127.0.0.1:8545 --broadcast \
///          --unlocked --sender 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
contract DeployMocks is Script {
    struct Mocks {
        MockERC20 usdc;
        MockERC20 wbtc;
        MockWETH weth;
        MockAggregatorV3 usdcFeed;
        MockAggregatorV3 wbtcFeed;
        MockAggregatorV3 wethFeed;
    }

    function deployMocks(address oracleAdmin) public returns (Mocks memory m) {
        m.usdc = new MockERC20("Mock USD Coin", "USDC", 6, 1_000_000e6);
        m.wbtc = new MockERC20("Mock Wrapped BTC", "WBTC", 8, 100e8);
        m.weth = new MockWETH();
        m.usdcFeed = new MockAggregatorV3(8, "USDC / USD (mock)", 1e8, oracleAdmin);
        m.wbtcFeed = new MockAggregatorV3(8, "WBTC / USD (mock)", 60_000e8, oracleAdmin);
        m.wethFeed = new MockAggregatorV3(8, "ETH / USD (mock)", 2000e8, oracleAdmin);
    }

    /// @notice Owner of the mock price feeds. Locally (31337) always `deployer` (Anvil account 0): ORACLE_ADMIN in
    ///         .env is meant for testnets and is ignored here. Elsewhere ORACLE_ADMIN, defaulting to `deployer`.
    function oracleAdminFor(address deployer) public view returns (address a) {
        if (block.chainid == 31_337) return deployer;
        a = vm.envOr("ORACLE_ADMIN", deployer);
        require(
            a != address(0), "ORACLE_ADMIN is the zero address: set a real address or remove it from .env"
        );
    }

    function run() external virtual returns (Mocks memory m) {
        address oracleAdmin = oracleAdminFor(msg.sender);
        vm.startBroadcast();
        m = deployMocks(oracleAdmin);
        vm.stopBroadcast();

        string memory k = "mocks";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "oracleAdmin", oracleAdmin);
        vm.serializeAddress(k, "USDC", address(m.usdc));
        vm.serializeAddress(k, "WBTC", address(m.wbtc));
        vm.serializeAddress(k, "WETH", address(m.weth));
        vm.serializeAddress(k, "USDC_FEED", address(m.usdcFeed));
        vm.serializeAddress(k, "WBTC_FEED", address(m.wbtcFeed));
        string memory json = vm.serializeAddress(k, "WETH_FEED", address(m.wethFeed));
        string memory path =
            string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), "-mocks.json");
        vm.writeJson(json, path);
        console2.log("mocks written to", path);
    }
}
