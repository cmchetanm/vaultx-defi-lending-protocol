// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {DeployMocks} from "./DeployMocks.s.sol";
import {RoleConfig} from "./lib/RoleConfig.sol";
import {console2} from "forge-std/Script.sol";
import {InterestRateModel} from "src/InterestRateModel.sol";
import {LendingPool} from "src/LendingPool.sol";
import {OracleAdapter} from "src/OracleAdapter.sol";
import {ProtocolTreasury} from "src/ProtocolTreasury.sol";
import {RiskManager} from "src/RiskManager.sol";
import {VaultXGovernor} from "src/VaultXGovernor.sol";
import {IRiskManager} from "src/interfaces/IRiskManager.sol";
import {MathLib} from "src/libraries/MathLib.sol";
import {Roles} from "src/libraries/Roles.sol";

/// @notice Deploys the full protocol (mocks, governance, configuration layer, pool, treasury) and lists the
///         preset USDC/WETH/WBTC markets (research/reference-model/vaultx_model/presets.py). Writes
///         deployments/<chainId>.json, which the indexer reads.
/// @dev Local usage (no key in the repo): `make deploy-local`. With LOCAL_ROLES=true (the default on chain 31337)
///      the deployer also receives RISK_MANAGER, GUARDIAN and TREASURER with no delay, for demos and tests only.
///      The Sepolia configuration (delays, separate role holders, verification) is milestone M10.
contract Deploy is DeployMocks {
    struct Core {
        VaultXGovernor gov;
        RiskManager risk;
        OracleAdapter oracle;
        ProtocolTreasury treasury;
        LendingPool pool;
        InterestRateModel usdcIrm;
        InterestRateModel wethIrm;
        InterestRateModel wbtcIrm;
    }

    function deployCore(address admin, Mocks memory m, bool localRoles) public returns (Core memory c) {
        c.gov = new VaultXGovernor(admin);
        c.risk = new RiskManager(address(c.gov), 5000, 10e18);
        c.oracle = new OracleAdapter(address(c.gov));
        c.treasury = new ProtocolTreasury(address(c.gov));
        c.pool = new LendingPool(address(c.gov), c.risk, c.oracle, address(c.treasury));
        RoleConfig.configure(c.gov, address(c.risk));
        RoleConfig.configurePool(c.gov, address(c.pool), address(c.treasury));
        c.risk.setPool(address(c.pool));

        c.usdcIrm = _irm(0, 400, 7500, 8000, 10_000);
        c.wethIrm = _irm(100, 350, 8000, 8000, 20_000);
        c.wbtcIrm = _irm(0, 400, 10_000, 6500, 20_000);
        c.risk.listAsset(address(m.usdc), _params(8000, 8500, 400, 1000, address(c.usdcIrm)));
        c.risk.listAsset(address(m.weth), _params(7500, 8000, 500, 1500, address(c.wethIrm)));
        c.risk.listAsset(address(m.wbtc), _params(7000, 7500, 750, 2000, address(c.wbtcIrm)));
        c.oracle.setFeed(address(m.usdc), m.usdcFeed, 1 days);
        c.oracle.setFeed(address(m.weth), m.wethFeed, 1 hours);
        c.oracle.setFeed(address(m.wbtc), m.wbtcFeed, 1 hours);

        if (localRoles) {
            c.gov.grantRole(Roles.RISK_MANAGER, admin, 0);
            c.gov.grantRole(Roles.GUARDIAN, admin, 0);
            c.gov.grantRole(Roles.TREASURER, admin, 0);
        }
    }

    function run() external override returns (Mocks memory m) {
        address admin = msg.sender;
        address oracleAdmin = vm.envOr("ORACLE_ADMIN", admin);
        bool localRoles = vm.envOr("LOCAL_ROLES", block.chainid == 31_337);
        uint256 startBlock = block.number;

        vm.startBroadcast();
        m = deployMocks(oracleAdmin);
        Core memory c = deployCore(admin, m, localRoles);
        vm.stopBroadcast();

        _writeManifest(m, c, startBlock, admin);
    }

    function _writeManifest(Mocks memory m, Core memory c, uint256 startBlock, address admin) internal {
        string memory k = "deployment";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeUint(k, "startBlock", startBlock);
        vm.serializeAddress(k, "admin", admin);
        vm.serializeAddress(k, "governor", address(c.gov));
        vm.serializeAddress(k, "riskManager", address(c.risk));
        vm.serializeAddress(k, "oracleAdapter", address(c.oracle));
        vm.serializeAddress(k, "treasury", address(c.treasury));
        vm.serializeAddress(k, "lendingPool", address(c.pool));
        vm.serializeString(k, "assets", _assets(m));
        string memory json = vm.serializeString(k, "abiVersion", "1");
        // DEPLOYMENT_FILE lets tests write somewhere other than the developer's local manifest
        string memory file = vm.envOr("DEPLOYMENT_FILE", string.concat(vm.toString(block.chainid), ".json"));
        string memory path = string.concat(vm.projectRoot(), "/deployments/", file);
        vm.writeJson(json, path);
        console2.log("deployment manifest written to", path);
    }

    function _assets(Mocks memory m) internal returns (string memory) {
        string memory k = "assets";
        vm.serializeString(k, "USDC", _asset("usdc", address(m.usdc), address(m.usdcFeed), 6));
        vm.serializeString(k, "WETH", _asset("weth", address(m.weth), address(m.wethFeed), 18));
        return vm.serializeString(k, "WBTC", _asset("wbtc", address(m.wbtc), address(m.wbtcFeed), 8));
    }

    function _asset(string memory k, address token, address feed, uint256 decimals)
        internal
        returns (string memory)
    {
        vm.serializeAddress(k, "token", token);
        vm.serializeAddress(k, "feed", feed);
        return vm.serializeUint(k, "decimals", decimals);
    }

    function _irm(uint256 baseBps, uint256 s1Bps, uint256 s2Bps, uint256 optBps, uint256 maxBps)
        internal
        returns (InterestRateModel)
    {
        uint256 ray = MathLib.RAY;
        uint256 year = MathLib.SECONDS_PER_YEAR;
        return new InterestRateModel(
            baseBps * ray / 10_000 / year,
            s1Bps * ray / 10_000 / year,
            s2Bps * ray / 10_000 / year,
            optBps * ray / 10_000,
            maxBps * ray / 10_000 / year
        );
    }

    function _params(uint16 ltv, uint16 lt, uint16 bonus, uint16 rf, address irm)
        internal
        pure
        returns (IRiskManager.ListingParams memory)
    {
        return IRiskManager.ListingParams({
            borrowable: true,
            collateralEnabled: true,
            ltvBps: ltv,
            liqThresholdBps: lt,
            liqBonusBps: bonus,
            reserveFactorBps: rf,
            liqProtocolFeeBps: 1000,
            interestRateModel: irm,
            supplyCap: type(uint128).max,
            borrowCap: type(uint128).max,
            collateralCap: type(uint128).max
        });
    }
}
