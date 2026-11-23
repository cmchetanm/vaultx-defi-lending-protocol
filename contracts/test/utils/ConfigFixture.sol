// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {RoleConfig} from "script/lib/RoleConfig.sol";
import {InterestRateModel} from "src/InterestRateModel.sol";
import {OracleAdapter} from "src/OracleAdapter.sol";
import {RiskManager} from "src/RiskManager.sol";
import {VaultXGovernor} from "src/VaultXGovernor.sol";
import {IRiskManager} from "src/interfaces/IRiskManager.sol";
import {MathLib} from "src/libraries/MathLib.sol";
import {Roles} from "src/libraries/Roles.sol";
import {MockAggregatorV3} from "src/mocks/MockAggregatorV3.sol";
import {MockERC20} from "src/mocks/MockERC20.sol";

/// @notice Governance + configuration layer wired exactly as RoleConfig prescribes. The test contract is ADMIN.
///         Parameters mirror research/reference-model/vaultx_model/presets.py.
abstract contract ConfigFixture is Test {
    uint256 internal constant RAY = MathLib.RAY;
    uint256 internal constant YEAR = MathLib.SECONDS_PER_YEAR;
    uint128 internal constant NO_CAP = type(uint128).max;

    address internal riskAdmin = makeAddr("riskManager");
    address internal guardian = makeAddr("guardian");
    address internal stranger = makeAddr("stranger");

    VaultXGovernor internal gov;
    RiskManager internal risk;
    OracleAdapter internal oracle;

    MockERC20 internal usdc;
    MockERC20 internal wbtc;
    MockERC20 internal weth;
    MockAggregatorV3 internal usdcFeed;
    MockAggregatorV3 internal wbtcFeed;
    MockAggregatorV3 internal wethFeed;
    InterestRateModel internal usdcIrm;
    InterestRateModel internal wethIrm;
    InterestRateModel internal wbtcIrm;

    function setUp() public virtual {
        vm.warp(1_700_000_000);
        gov = new VaultXGovernor(address(this));
        risk = new RiskManager(address(gov), 5000, 10e18);
        oracle = new OracleAdapter(address(gov));
        RoleConfig.configure(gov, address(risk));
        gov.grantRole(Roles.RISK_MANAGER, riskAdmin, 0);
        gov.grantRole(Roles.GUARDIAN, guardian, 0);

        usdc = new MockERC20("Mock USD Coin", "USDC", 6, type(uint256).max);
        wbtc = new MockERC20("Mock Wrapped BTC", "WBTC", 8, type(uint256).max);
        weth = new MockERC20("Mock Wrapped Ether", "WETH", 18, type(uint256).max);
        usdcFeed = new MockAggregatorV3(8, "USDC / USD", 1e8, address(this));
        wbtcFeed = new MockAggregatorV3(8, "WBTC / USD", 60_000e8, address(this));
        wethFeed = new MockAggregatorV3(8, "ETH / USD", 2000e8, address(this));

        usdcIrm = irmFromApr(0, 400, 7500, 8000, 10_000);
        wethIrm = irmFromApr(100, 350, 8000, 8000, 20_000);
        wbtcIrm = irmFromApr(0, 400, 10_000, 6500, 20_000);
    }

    /// @dev APRs and optimal utilization in bps, converted exactly like presets.KinkRateModel.from_annual.
    function irmFromApr(uint256 baseBps, uint256 s1Bps, uint256 s2Bps, uint256 optBps, uint256 maxBps)
        internal
        returns (InterestRateModel)
    {
        return new InterestRateModel(
            baseBps * RAY / 10_000 / YEAR,
            s1Bps * RAY / 10_000 / YEAR,
            s2Bps * RAY / 10_000 / YEAR,
            optBps * RAY / 10_000,
            maxBps * RAY / 10_000 / YEAR
        );
    }

    function params(uint16 ltv, uint16 lt, uint16 bonus, uint16 rf, address irm)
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
            supplyCap: NO_CAP,
            borrowCap: NO_CAP,
            collateralCap: NO_CAP
        });
    }

    function listPresetAssets() internal {
        risk.listAsset(address(usdc), params(8000, 8500, 400, 1000, address(usdcIrm)));
        risk.listAsset(address(weth), params(7500, 8000, 500, 1500, address(wethIrm)));
        risk.listAsset(address(wbtc), params(7000, 7500, 750, 2000, address(wbtcIrm)));
        oracle.setFeed(address(usdc), usdcFeed, 1 days);
        oracle.setFeed(address(weth), wethFeed, 1 hours);
        oracle.setFeed(address(wbtc), wbtcFeed, 1 hours);
    }
}
