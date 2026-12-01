// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {HealthLib} from "src/libraries/HealthLib.sol";
import {LiquidationLib} from "src/libraries/LiquidationLib.sol";
import {MathLib} from "src/libraries/MathLib.sol";

contract LiquidationHarness {
    function compute(LiquidationLib.Params memory p) external pure returns (LiquidationLib.Amounts memory) {
        return LiquidationLib.compute(p);
    }
}

contract LiquidationLibTest is Test {
    LiquidationHarness internal h = new LiquidationHarness();

    /// @notice All 80 liquidation vectors from the Python model (6/8/18-decimal pairs, capped and uncapped,
    ///         close factor 50% and 100%, protocol fee 0/10%/50%) match exactly.
    function test_MatchesReferenceModelVectors() public view {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/test/vectors/liquidation.json"));
        uint256 n;
        uint256 capped;
        while (vm.keyExistsJson(json, string.concat(".cases[", vm.toString(n), "]"))) {
            string memory c = string.concat(".cases[", vm.toString(n), "]");
            LiquidationLib.Amounts memory a = h.compute(_params(json, c));
            assertEq(a.repay, _u(json, c, ".expRepay"), string.concat(c, " repay"));
            assertEq(a.seize, _u(json, c, ".expSeize"), string.concat(c, " seize"));
            assertEq(a.protocolFee, _u(json, c, ".expProtocolFee"), string.concat(c, " fee"));
            assertEq(a.cappedByCollateral, vm.parseJsonBool(json, string.concat(c, ".expCapped")), c);
            assertEq(a.liquidatorCollateral, a.seize - a.protocolFee);
            if (a.cappedByCollateral) ++capped;
            ++n;
        }
        assertEq(n, 80, "vector count");
        assertGt(capped, 0, "vectors must exercise the collateral cap");
        assertLt(capped, n, "vectors must exercise the uncapped path");
    }

    /// Worked example S5: 7,500 USDC repaid against WETH at $1,800 with a 5% bonus and a 10% protocol fee.
    function test_S5_WorkedExample() public view {
        LiquidationLib.Amounts memory a = h.compute(_example(10_000e6, type(uint256).max, 10e18));
        assertEq(a.repay, 5000e6); // 50% close factor
        assertEq(a.seize, 2_916_666_666_666_666_666); // 5000 / 1800 * 1.05, rounded down
        assertEq(a.protocolFee, 13_888_888_888_888_888);
        assertFalse(a.cappedByCollateral);
    }

    function test_DustPositionMayBeClosedInFull() public view {
        // $10 of debt is exactly at the dust threshold: the close factor no longer applies
        LiquidationLib.Amounts memory a = h.compute(_example(10e6, type(uint256).max, 10e18));
        assertEq(a.repay, 10e6);
        // one wei above the threshold: back to the close factor
        a = h.compute(_example(10e6 + 1, type(uint256).max, 10e18));
        assertEq(a.repay, 5_000_000);
    }

    function test_CollateralCapRecomputesRepayUp() public view {
        LiquidationLib.Amounts memory a = h.compute(_example(10_000e6, 5000e6, 1e18));
        assertTrue(a.cappedByCollateral);
        assertEq(a.seize, 1e18);
        // ceil(1 WETH * 1800 / 1.05) in USDC units
        assertEq(a.repay, 1_714_285_715);
        // the liquidator never gets more than the configured bonus on what it repaid
        assertLe(uint256(1800e18) * 10_000, a.repay * 1e12 * 10_500); // $1,800 seized <= repaid * 1.05
    }

    function test_Rejections() public {
        vm.expectRevert(LiquidationLib.NoCollateral.selector);
        h.compute(_example(10_000e6, 1e6, 0));

        LiquidationLib.Params memory p = _example(1, 1, 10e18);
        p.closeFactorBps = 5000;
        p.dustUsd = 0; // debt of 1 wei is above a zero dust threshold: cap = floor(1 * 50%) = 0
        vm.expectRevert(LiquidationLib.ZeroAmount.selector);
        h.compute(p);

        // 1 micro-USDC buys less than 1 wei of an 8-decimal asset priced at $60,000
        p = _example(10_000e6, 1, 1e8);
        p.priceCollateral = 60_000e18;
        p.decimalsCollateral = 8;
        vm.expectRevert(LiquidationLib.ZeroSeize.selector);
        h.compute(p);
    }

    /// Properties (INV-9, INV-10, INV-11) over arbitrary inputs.
    function testFuzz_Bounds(
        uint256 debt,
        uint256 requested,
        uint256 pd,
        uint256 pc,
        uint256 coll,
        uint256 bonus,
        uint8 dd,
        uint8 dc
    ) public view {
        LiquidationLib.Params memory p;
        p.decimalsDebt = [6, 8, 18][dd % 3];
        p.decimalsCollateral = [6, 8, 18][dc % 3];
        p.debt = bound(debt, 1, 1e12 * 10 ** p.decimalsDebt);
        p.requestedRepay = bound(requested, 1, type(uint256).max);
        p.priceDebt = bound(pd, 1e12, 1e24);
        p.priceCollateral = bound(pc, 1e12, 1e24);
        p.collateralBalance = bound(coll, 1, 1e12 * 10 ** p.decimalsCollateral);
        p.bonusBps = bound(bonus, 0, 2000);
        p.protocolFeeBps = 1000;
        p.closeFactorBps = 5000;
        p.dustUsd = 10e18;
        try h.compute(p) returns (LiquidationLib.Amounts memory a) {
            assertLe(a.seize, p.collateralBalance, "INV-9 seize <= collateral");
            assertLe(a.repay, p.requestedRepay, "repay <= requested");
            if (a.repay > p.debt * 5000 / 10_000) {
                assertLe(
                    HealthLib.valueUp(p.debt, p.priceDebt, p.decimalsDebt), p.dustUsd, "INV-10 close factor"
                );
            }
            // INV-11: seize * pColl * 10^dd * BPS <= repay * pDebt * (BPS + bonus) * 10^dc
            uint256 lhs = MathLib.mulDivDown(a.seize, p.priceCollateral * 10 ** p.decimalsDebt * 10_000, 1);
            uint256 rhs = MathLib.mulDivDown(
                a.repay, p.priceDebt * (10_000 + p.bonusBps) * 10 ** p.decimalsCollateral, 1
            );
            assertLe(lhs, rhs, "INV-11 seize value <= repaid value * (1 + bonus)");
            assertLe(a.protocolFee, a.seize - MathLib.mulDivUp(a.seize, 10_000, 10_000 + p.bonusBps));
        } catch (bytes memory err) {
            bytes4 sel = bytes4(err);
            assertTrue(
                sel == LiquidationLib.ZeroSeize.selector || sel == LiquidationLib.ZeroAmount.selector,
                "only dust-sized liquidations may revert"
            );
        }
    }

    // ---------------------------------------------------------------- helpers

    /// USDC debt, WETH collateral at $1,800, 5% bonus, 10% protocol fee, 50% close factor, $10 dust.
    function _example(uint256 debt, uint256 requested, uint256 coll)
        internal
        pure
        returns (LiquidationLib.Params memory)
    {
        return LiquidationLib.Params({
            debt: debt,
            requestedRepay: requested,
            priceDebt: 1e18,
            decimalsDebt: 6,
            priceCollateral: 1800e18,
            decimalsCollateral: 18,
            collateralBalance: coll,
            bonusBps: 500,
            protocolFeeBps: 1000,
            closeFactorBps: 5000,
            dustUsd: 10e18
        });
    }

    function _params(string memory json, string memory c)
        internal
        pure
        returns (LiquidationLib.Params memory p)
    {
        p.debt = _u(json, c, ".debt");
        p.requestedRepay = _u(json, c, ".requested_repay");
        p.priceDebt = _u(json, c, ".p_debt");
        // forge-lint: disable-next-line(unsafe-typecast) vector decimals are 6, 8 or 18
        p.decimalsDebt = uint8(_u(json, c, ".d_debt"));
        p.priceCollateral = _u(json, c, ".p_coll");
        // forge-lint: disable-next-line(unsafe-typecast) vector decimals are 6, 8 or 18
        p.decimalsCollateral = uint8(_u(json, c, ".d_coll"));
        p.collateralBalance = _u(json, c, ".collateral_balance");
        p.bonusBps = _u(json, c, ".bonus_bps");
        p.protocolFeeBps = _u(json, c, ".protocol_fee_bps");
        p.closeFactorBps = _u(json, c, ".close_factor_bps");
        p.dustUsd = _u(json, c, ".dust_usd");
    }

    function _u(string memory json, string memory c, string memory key) internal pure returns (uint256) {
        return vm.parseUint(vm.parseJsonString(json, string.concat(c, key)));
    }
}
