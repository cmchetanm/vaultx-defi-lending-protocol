// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {InterestRateModel} from "src/InterestRateModel.sol";
import {IInterestRateModel} from "src/interfaces/IInterestRateModel.sol";
import {HealthLib} from "src/libraries/HealthLib.sol";
import {InterestLib, Market} from "src/libraries/InterestLib.sol";
import {LiquidationLib} from "src/libraries/LiquidationLib.sol";
import {MathLib} from "src/libraries/MathLib.sol";

contract LiquidationDiffHarness {
    function compute(LiquidationLib.Params memory p) external pure returns (LiquidationLib.Amounts memory) {
        return LiquidationLib.compute(p);
    }
}

/// @notice Live differential fuzzing: for every fuzzer-chosen input the independent Python reference model
///         (research/reference-model, called through ffi) and the Solidity libraries must agree bit for bit,
///         including which inputs are rejected. Opt-in: FOUNDRY_PROFILE=diff (make diff-fuzz). The static JSON
///         vectors in test/unit cover the same functions without ffi in the default profile.
contract ModelDifferentialTest is Test {
    uint256 internal constant RAY = MathLib.RAY;
    uint256 internal constant MAX_RATE = 10 * RAY / MathLib.SECONDS_PER_YEAR; // InterestRateModel.MAX_BORROW_RATE
    string internal constant PY = "../research/reference-model/.venv/bin/python";
    string internal constant SCRIPT = "../research/reference-model/scripts/ffi.py";

    LiquidationDiffHarness internal liq = new LiquidationDiffHarness();

    struct Curve {
        uint256 base;
        uint256 s1;
        uint256 s2;
        uint256 opt;
        uint256 max;
    }

    // ---------------------------------------------------------------- interest rate model

    function testFuzz_IrmMatchesModel(uint256[5] memory c, uint256 util) public {
        Curve memory k = _curve(c);
        util = bound(util, 0, RAY);
        string[] memory args = _args("irm", 6);
        _curveArgs(args, k);
        args[8] = vm.toString(util);
        uint256 expected = abi.decode(vm.ffi(args), (uint256));
        assertEq(_deploy(k).borrowRate(util), expected, "borrow rate");
    }

    // ---------------------------------------------------------------- accrual

    function testFuzz_AccrualMatchesModel(uint256[5] memory c, uint256[6] memory s, uint256 rf, uint256 dt)
        public
    {
        Curve memory k = _curve(c);
        Market memory m;
        m.supplyIndex = bound(s[1], RAY, 10 * RAY);
        m.borrowIndex = bound(s[3], RAY, 10 * RAY);
        m.totalSupplyShares = bound(s[0], 0, 1e33);
        m.totalDebtShares = bound(s[2], 0, m.totalSupplyShares); // debt shares never exceed supply shares
        m.cash = bound(s[4], 0, 1e33);
        m.reserves = bound(s[5], 0, 1e30);
        rf = bound(rf, 0, 9999);
        dt = bound(dt, 0, 10 * 365 days);

        string[] memory args = _args("accrual", 13);
        _curveArgs(args, k);
        args[8] = vm.toString(m.totalSupplyShares);
        args[9] = vm.toString(m.supplyIndex);
        args[10] = vm.toString(m.totalDebtShares);
        args[11] = vm.toString(m.borrowIndex);
        args[12] = vm.toString(m.cash);
        args[13] = vm.toString(m.reserves);
        args[14] = vm.toString(rf);
        args[15] = vm.toString(dt);
        uint256[6] memory e = abi.decode(vm.ffi(args), (uint256[6]));

        (Market memory n, InterestLib.Accrual memory a) = InterestLib.accrue(m, _deploy(k), rf, dt);
        assertEq(n.borrowIndex, e[0], "borrowIndex");
        assertEq(n.supplyIndex, e[1], "supplyIndex");
        assertEq(n.reserves, e[2], "reserves");
        assertEq(a.interest, e[3], "interest");
        assertEq(a.reserveCut, e[4], "reserveCut");
        assertEq(a.rate, e[5], "rate");
    }

    // ---------------------------------------------------------------- liquidation

    function testFuzz_LiquidationMatchesModel(uint256[8] memory x, uint8 dd, uint8 dc) public {
        LiquidationLib.Params memory p;
        p.decimalsDebt = [6, 8, 18][dd % 3];
        p.decimalsCollateral = [6, 8, 18][dc % 3];
        p.debt = bound(x[0], 1, 1e12 * 10 ** p.decimalsDebt);
        p.requestedRepay = x[1] % 5 == 0 ? type(uint256).max : bound(x[1], 1, 2 * p.debt);
        p.priceDebt = bound(x[2], 1e10, type(uint128).max);
        p.priceCollateral = bound(x[3], 1e10, type(uint128).max);
        p.collateralBalance = bound(x[4], 0, 1e12 * 10 ** p.decimalsCollateral);
        p.bonusBps = bound(x[5], 0, 2000);
        p.protocolFeeBps = bound(x[6], 0, 10_000);
        p.closeFactorBps = bound(x[7], 1, 10_000);
        p.dustUsd = 10e18;

        string[] memory args = _args("liquidation", 11);
        args[3] = vm.toString(p.debt);
        args[4] = vm.toString(p.requestedRepay);
        args[5] = vm.toString(p.priceDebt);
        args[6] = vm.toString(uint256(p.decimalsDebt));
        args[7] = vm.toString(p.priceCollateral);
        args[8] = vm.toString(uint256(p.decimalsCollateral));
        args[9] = vm.toString(p.collateralBalance);
        args[10] = vm.toString(p.bonusBps);
        args[11] = vm.toString(p.protocolFeeBps);
        args[12] = vm.toString(p.closeFactorBps);
        args[13] = vm.toString(p.dustUsd);
        uint256[5] memory e = abi.decode(vm.ffi(args), (uint256[5]));

        try liq.compute(p) returns (LiquidationLib.Amounts memory a) {
            assertEq(e[0], 0, "model rejected an input the contract accepted");
            assertEq(a.repay, e[1], "repay");
            assertEq(a.seize, e[2], "seize");
            assertEq(a.protocolFee, e[3], "protocolFee");
            assertEq(a.cappedByCollateral ? 1 : 0, e[4], "capped");
        } catch (bytes memory err) {
            bytes4[4] memory codes = [
                bytes4(0),
                LiquidationLib.NoCollateral.selector,
                LiquidationLib.ZeroAmount.selector,
                LiquidationLib.ZeroSeize.selector
            ];
            assertTrue(e[0] != 0, "contract rejected an input the model accepted");
            assertEq(bytes4(err), codes[e[0]], "same rejection reason");
        }
    }

    // ---------------------------------------------------------------- health

    function testFuzz_HealthMatchesModel(uint256[24] memory x, uint8 n) public {
        n = uint8(bound(n, 1, 4));
        string[] memory args = _args("health", 1 + 6 * uint256(n));
        args[3] = vm.toString(uint256(n));
        HealthLib.AccountHealth memory h;
        for (uint256 i; i < n; ++i) {
            uint8 d = [6, 8, 18][x[6 * i] % 3];
            uint256 coll = x[6 * i + 1] % 3 == 0 ? 0 : bound(x[6 * i + 1], 1, 1e9 * 10 ** d);
            uint256 debt = x[6 * i + 2] % 3 == 0 ? 0 : bound(x[6 * i + 2], 1, 1e9 * 10 ** d);
            uint256 price = bound(x[6 * i + 3], 1e10, type(uint128).max);
            uint16 lt = uint16(bound(x[6 * i + 4], 2, 9999));
            uint16 ltv = uint16(bound(x[6 * i + 5], 1, lt - 1));
            HealthLib.add(h, coll, debt, price, d, ltv, lt);
            uint256 b = 4 + 6 * i;
            args[b] = vm.toString(coll);
            args[b + 1] = vm.toString(debt);
            args[b + 2] = vm.toString(price);
            args[b + 3] = vm.toString(uint256(d));
            args[b + 4] = vm.toString(uint256(ltv));
            args[b + 5] = vm.toString(uint256(lt));
        }
        uint256[5] memory e = abi.decode(vm.ffi(args), (uint256[5]));
        assertEq(h.collateralValue, e[0], "collateralValue");
        assertEq(h.borrowLimit, e[1], "borrowLimit");
        assertEq(h.liqAdjustedCollateral, e[2], "liqAdjusted");
        assertEq(h.debtValue, e[3], "debtValue");
        assertEq(HealthLib.healthFactor(h), e[4], "healthFactor");
    }

    // ---------------------------------------------------------------- helpers

    /// A valid kink curve: optimal in (0, 1), base <= max <= MAX_BORROW_RATE, slopes up to 10x the cap.
    function _curve(uint256[5] memory c) internal pure returns (Curve memory k) {
        k.max = bound(c[4], 0, MAX_RATE);
        k.base = bound(c[0], 0, k.max);
        k.s1 = bound(c[1], 0, 10 * MAX_RATE);
        k.s2 = bound(c[2], 0, 10 * MAX_RATE);
        k.opt = bound(c[3], 1, RAY - 1);
    }

    function _deploy(Curve memory k) internal returns (IInterestRateModel) {
        return new InterestRateModel(k.base, k.s1, k.s2, k.opt, k.max);
    }

    function _args(string memory cmd, uint256 n) internal pure returns (string[] memory a) {
        a = new string[](3 + n);
        a[0] = PY;
        a[1] = SCRIPT;
        a[2] = cmd;
    }

    function _curveArgs(string[] memory a, Curve memory k) internal pure {
        a[3] = vm.toString(k.base);
        a[4] = vm.toString(k.s1);
        a[5] = vm.toString(k.s2);
        a[6] = vm.toString(k.opt);
        a[7] = vm.toString(k.max);
    }
}
