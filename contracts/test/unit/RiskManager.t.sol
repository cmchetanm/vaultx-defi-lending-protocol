// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ConfigFixture} from "../utils/ConfigFixture.sol";
import {IAccessManaged} from "@openzeppelin/contracts/access/manager/IAccessManaged.sol";
import {IAccessManager} from "@openzeppelin/contracts/access/manager/IAccessManager.sol";
import {RiskManager} from "src/RiskManager.sol";
import {IAccrualHook, IRiskManager} from "src/interfaces/IRiskManager.sol";
import {Roles} from "src/libraries/Roles.sol";
import {MockERC20} from "src/mocks/MockERC20.sol";

/// @dev Stand-in for LendingPool: records the configuration visible at the moment `accrue` is called.
contract RecordingPool is IAccrualHook {
    RiskManager internal immutable RISK;
    uint256 public calls;
    uint16 public reserveFactorSeen;
    address public irmSeen;

    constructor(RiskManager risk_) {
        RISK = risk_;
    }

    function accrue(address asset) external {
        IRiskManager.AssetConfig memory c = RISK.getAssetConfig(asset);
        reserveFactorSeen = c.reserveFactorBps;
        irmSeen = c.interestRateModel;
        ++calls;
    }
}

contract RiskManagerTest is ConfigFixture {
    function _unauthorized(address who) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, who);
    }

    // ---------------------------------------------------------------- listing

    function test_ListAssetStoresConfigAndReadsDecimals() public {
        listPresetAssets();
        IRiskManager.AssetConfig memory c = risk.getAssetConfig(address(weth));
        assertTrue(c.listed && c.borrowable && c.collateralEnabled);
        assertEq(c.decimals, 18);
        assertEq(c.ltvBps, 7500);
        assertEq(c.liqThresholdBps, 8000);
        assertEq(c.liqBonusBps, 500);
        assertEq(c.reserveFactorBps, 1500);
        assertEq(c.interestRateModel, address(wethIrm));
        assertEq(risk.getAssetConfig(address(usdc)).decimals, 6);
        assertEq(risk.getAssetConfig(address(wbtc)).decimals, 8);
        assertEq(risk.listedAssets().length, 3);
        assertEq(risk.closeFactorBps(), 5000);
        assertEq(risk.liquidationDustUsd(), 10e18);
    }

    function test_ListingRejections() public {
        IRiskManager.ListingParams memory ok = params(7500, 8000, 500, 1000, address(usdcIrm));
        vm.expectRevert(RiskManager.ZeroAddress.selector);
        risk.listAsset(address(0), ok);

        risk.listAsset(address(usdc), ok);
        vm.expectRevert(abi.encodeWithSelector(RiskManager.AssetAlreadyListed.selector, address(usdc)));
        risk.listAsset(address(usdc), ok);

        MockERC20 d0 = new MockERC20("z", "Z", 0, 1);
        vm.expectRevert(abi.encodeWithSelector(RiskManager.InvalidDecimals.selector, uint8(0)));
        risk.listAsset(address(d0), ok);
        MockERC20 d19 = new MockERC20("z", "Z", 19, 1);
        vm.expectRevert(abi.encodeWithSelector(RiskManager.InvalidDecimals.selector, uint8(19)));
        risk.listAsset(address(d19), ok);

        IRiskManager.ListingParams memory noIrm = params(7500, 8000, 500, 1000, address(0));
        vm.expectRevert(RiskManager.InvalidInterestRateModel.selector);
        risk.listAsset(address(weth), noIrm);

        IRiskManager.ListingParams memory zeroCap = ok;
        zeroCap.borrowCap = 0;
        vm.expectRevert(RiskManager.InvalidCap.selector);
        risk.listAsset(address(weth), zeroCap);
    }

    function test_AssetCountIsCapped() public {
        for (uint256 i; i < 8; ++i) {
            risk.listAsset(
                address(new MockERC20("t", "T", 18, 1)), params(7500, 8000, 500, 1000, address(usdcIrm))
            );
        }
        address ninth = address(new MockERC20("t", "T", 18, 1));
        IRiskManager.ListingParams memory p = params(7500, 8000, 500, 1000, address(usdcIrm));
        vm.expectRevert(RiskManager.TooManyAssets.selector);
        risk.listAsset(ninth, p);
    }

    function test_RiskParameterValidationTable() public {
        risk.listAsset(address(weth), params(7500, 8000, 500, 1000, address(wethIrm)));
        // [ltv, lt, bonus, protocolFee] combinations that must be rejected
        uint16[4][9] memory bad = [
            [uint16(0), 8000, 500, 1000], // LTV 0 on collateral
            [uint16(8000), 8000, 500, 1000], // LTV == LT
            [uint16(8500), 8000, 500, 1000], // LTV > LT
            [uint16(7500), 10_000, 500, 1000], // LT 100%
            [uint16(7500), 8000, 0, 1000], // no bonus
            [uint16(7500), 8000, 2001, 1000], // bonus above 20%
            [uint16(9000), 9500, 600, 1000], // LT * (1 + bonus) = 1.007 >= 1
            [uint16(7500), 8000, 500, 5001], // protocol fee above 50%
            [uint16(9400), 9500, 526, 1000] // valid boundary: 0.95 * 1.0526 = 0.99997 < 1
        ];
        for (uint256 i; i < 8; ++i) {
            vm.prank(riskAdmin);
            vm.expectRevert(RiskManager.InvalidRiskParameters.selector);
            risk.setRiskParams(address(weth), bad[i][0], bad[i][1], bad[i][2], bad[i][3]);
        }
        // the boundary case just below LT * (1 + bonus) = 1 is accepted
        vm.prank(riskAdmin);
        risk.setRiskParams(address(weth), bad[8][0], bad[8][1], bad[8][2], bad[8][3]);
        assertEq(risk.getAssetConfig(address(weth)).liqBonusBps, 526);
    }

    function testFuzz_AcceptedRiskParamsAreSafe(uint16 ltv, uint16 lt, uint16 bonus) public {
        risk.listAsset(address(weth), params(7500, 8000, 500, 1000, address(wethIrm)));
        vm.prank(riskAdmin);
        try risk.setRiskParams(address(weth), ltv, lt, bonus, 1000) {
            assertGt(ltv, 0);
            assertLt(ltv, lt);
            assertLt(lt, 10_000);
            assertGt(bonus, 0);
            assertLe(bonus, 2000);
            assertLt(uint256(lt) * (10_000 + bonus), 1e8);
        } catch (bytes memory reason) {
            assertEq(bytes4(reason), RiskManager.InvalidRiskParameters.selector);
        }
    }

    function test_NonCollateralAssetMustHaveZeroCollateralParams() public {
        IRiskManager.ListingParams memory p = params(0, 0, 0, 1000, address(usdcIrm));
        p.collateralEnabled = false;
        risk.listAsset(address(usdc), p);
        // enabling collateral without valid parameters is rejected
        vm.prank(riskAdmin);
        vm.expectRevert(RiskManager.InvalidRiskParameters.selector);
        risk.setAssetFlags(address(usdc), true, true);
        // a collateral asset can be frozen (no new deposits) while keeping its parameters
        risk.listAsset(address(weth), params(7500, 8000, 500, 1000, address(wethIrm)));
        vm.prank(riskAdmin);
        risk.setAssetFlags(address(weth), true, false);
        assertEq(risk.getAssetConfig(address(weth)).liqThresholdBps, 8000);
    }

    function test_GlobalParameterBounds() public {
        vm.startPrank(riskAdmin);
        vm.expectRevert(RiskManager.InvalidCloseFactor.selector);
        risk.setCloseFactor(0);
        vm.expectRevert(RiskManager.InvalidCloseFactor.selector);
        risk.setCloseFactor(10_001);
        risk.setCloseFactor(10_000);
        vm.expectRevert(RiskManager.InvalidDust.selector);
        risk.setLiquidationDust(1000e18 + 1);
        risk.setLiquidationDust(0);
        vm.stopPrank();
        assertEq(risk.closeFactorBps(), 10_000);
    }

    // ---------------------------------------------------------------- access control

    function test_RoleSeparation() public {
        listPresetAssets();
        IRiskManager.ListingParams memory p = params(7500, 8000, 500, 1000, address(usdcIrm));
        address token = address(new MockERC20("t", "T", 18, 1));

        // strangers can do nothing
        vm.startPrank(stranger);
        vm.expectRevert(_unauthorized(stranger));
        risk.listAsset(token, p);
        vm.expectRevert(_unauthorized(stranger));
        risk.setRiskParams(address(weth), 7000, 8000, 500, 1000);
        vm.expectRevert(_unauthorized(stranger));
        risk.pause();
        vm.stopPrank();

        // risk manager: parameters yes, listing and pausing no
        vm.startPrank(riskAdmin);
        risk.setRiskParams(address(weth), 7000, 8000, 500, 1000);
        risk.setCaps(address(weth), 1e24, 1e24, 1e24);
        vm.expectRevert(_unauthorized(riskAdmin));
        risk.listAsset(token, p);
        vm.expectRevert(_unauthorized(riskAdmin));
        risk.pause();
        vm.expectRevert(_unauthorized(riskAdmin));
        risk.setInterestRateModel(address(weth), address(usdcIrm));
        vm.stopPrank();

        // guardian: pause yes, unpause and parameters no
        vm.startPrank(guardian);
        risk.pause();
        risk.pauseLiquidations();
        risk.pauseSupply(address(weth));
        risk.pauseBorrow(address(weth));
        vm.expectRevert(_unauthorized(guardian));
        risk.unpause();
        vm.expectRevert(_unauthorized(guardian));
        risk.unpauseBorrow(address(weth));
        vm.expectRevert(_unauthorized(guardian));
        risk.setCloseFactor(4000);
        vm.stopPrank();
        assertTrue(risk.paused() && risk.liquidationPaused());
        assertTrue(risk.supplyPaused(address(weth)) && risk.borrowPaused(address(weth)));

        // admin unpauses
        risk.unpause();
        risk.unpauseLiquidations();
        risk.unpauseSupply(address(weth));
        risk.unpauseBorrow(address(weth));
        assertFalse(risk.paused() || risk.liquidationPaused());
        assertFalse(risk.supplyPaused(address(weth)) || risk.borrowPaused(address(weth)));
    }

    function test_RoleRevocation() public {
        listPresetAssets();
        gov.revokeRole(Roles.RISK_MANAGER, riskAdmin);
        vm.prank(riskAdmin);
        vm.expectRevert(_unauthorized(riskAdmin));
        risk.setCloseFactor(4000);
    }

    function test_DelayedExecutionForRiskManager() public {
        listPresetAssets();
        address timelocked = makeAddr("timelockedRiskManager");
        gov.grantRole(Roles.RISK_MANAGER, timelocked, 1 days);
        bytes memory call = abi.encodeCall(RiskManager.setCloseFactor, (4000));

        // direct call is refused: OZ AccessManaged tries to consume a scheduled op and finds none
        bytes32 expectedId = gov.hashOperation(timelocked, address(risk), call);
        vm.prank(timelocked);
        vm.expectRevert(abi.encodeWithSelector(IAccessManager.AccessManagerNotScheduled.selector, expectedId));
        risk.setCloseFactor(4000);

        vm.prank(timelocked);
        (bytes32 opId,) = gov.schedule(address(risk), call, 0);

        vm.warp(vm.getBlockTimestamp() + 1 days - 1);
        vm.prank(timelocked);
        vm.expectRevert(abi.encodeWithSelector(IAccessManager.AccessManagerNotReady.selector, opId));
        gov.execute(address(risk), call);

        vm.warp(vm.getBlockTimestamp() + 1);
        vm.prank(timelocked);
        gov.execute(address(risk), call);
        assertEq(risk.closeFactorBps(), 4000);
    }

    function test_ScheduledChangeCanBeCancelledByAdmin() public {
        listPresetAssets();
        address timelocked = makeAddr("timelockedRiskManager");
        gov.grantRole(Roles.RISK_MANAGER, timelocked, 1 days);
        bytes memory call = abi.encodeCall(RiskManager.setCloseFactor, (4000));
        vm.prank(timelocked);
        gov.schedule(address(risk), call, 0);
        gov.cancel(timelocked, address(risk), call); // ADMIN can veto during the delay
        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.prank(timelocked);
        vm.expectRevert();
        gov.execute(address(risk), call);
        assertEq(risk.closeFactorBps(), 5000);
    }

    // ---------------------------------------------------------------- accrual hook

    function test_AccruesBeforeRateAffectingChanges() public {
        listPresetAssets();
        RecordingPool pool = new RecordingPool(risk);
        risk.setPool(address(pool));
        vm.expectRevert(RiskManager.PoolAlreadySet.selector);
        risk.setPool(address(pool));

        vm.prank(riskAdmin);
        risk.setReserveFactor(address(weth), 2500);
        assertEq(pool.calls(), 1);
        assertEq(pool.reserveFactorSeen(), 1500, "accrued under the OLD reserve factor");
        assertEq(risk.getAssetConfig(address(weth)).reserveFactorBps, 2500);

        risk.setInterestRateModel(address(weth), address(usdcIrm));
        assertEq(pool.calls(), 2);
        assertEq(pool.irmSeen(), address(wethIrm), "accrued under the OLD curve");

        vm.expectRevert(RiskManager.InvalidInterestRateModel.selector);
        risk.setInterestRateModel(address(weth), address(0));

        // risk parameters that do not affect interest do not trigger accrual
        vm.prank(riskAdmin);
        risk.setRiskParams(address(weth), 7000, 8000, 500, 1000);
        assertEq(pool.calls(), 2);
    }

    function test_SettersRequireListedAsset() public {
        vm.prank(riskAdmin);
        vm.expectRevert(abi.encodeWithSelector(RiskManager.AssetNotListed.selector, address(weth)));
        risk.setCaps(address(weth), 1, 1, 1);
        vm.prank(guardian);
        vm.expectRevert(abi.encodeWithSelector(RiskManager.AssetNotListed.selector, address(weth)));
        risk.pauseBorrow(address(weth));
    }
}
