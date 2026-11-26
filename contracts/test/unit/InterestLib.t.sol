// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {InterestRateModel} from "src/InterestRateModel.sol";
import {IInterestRateModel} from "src/interfaces/IInterestRateModel.sol";
import {InterestLib, Market} from "src/libraries/InterestLib.sol";
import {MathLib} from "src/libraries/MathLib.sol";
import {SharesLib} from "src/libraries/SharesLib.sol";

/// @dev Exposes the internal libraries so they can be checked against reference vectors and properties.
contract AccountingHarness {
    function accrue(Market memory m, IInterestRateModel irm, uint256 rf, uint256 ts)
        external
        view
        returns (Market memory, InterestLib.Accrual memory)
    {
        return InterestLib.accrue(m, irm, rf, ts);
    }

    function totalSupplyAssets(Market memory m) external pure returns (uint256) {
        return InterestLib.totalSupplyAssets(m);
    }

    function totalDebtAssets(Market memory m) external pure returns (uint256) {
        return InterestLib.totalDebtAssets(m);
    }

    function shares(uint256 assets, uint256 index) external pure returns (uint256[4] memory r) {
        r[0] = SharesLib.toSupplySharesDown(assets, index);
        r[1] = SharesLib.toSupplySharesUp(assets, index);
        r[2] = SharesLib.toDebtSharesUp(assets, index);
        r[3] = SharesLib.toDebtSharesDown(assets, index);
    }

    function assetsOf(uint256 s, uint256 index) external pure returns (uint256 supplyDown, uint256 debtUp) {
        return (SharesLib.toSupplyAssetsDown(s, index), SharesLib.toDebtAssetsUp(s, index));
    }
}

contract InterestLibTest is Test {
    uint256 internal constant RAY = MathLib.RAY;
    AccountingHarness internal h = new AccountingHarness();

    // ---------------------------------------------------------------- differential: reference vectors

    /// @notice All 60 accrual vectors from the independent Python model must match bit for bit.
    function test_AccrualMatchesReferenceModelVectors() public {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/test/vectors/accrual.json"));
        uint256 n;
        while (vm.keyExistsJson(json, string.concat(".cases[", vm.toString(n), "]"))) {
            string memory p = string.concat(".cases[", vm.toString(n), "]");
            InterestRateModel irm = new InterestRateModel(
                _u(json, p, ".baseRate"),
                _u(json, p, ".slope1"),
                _u(json, p, ".slope2"),
                _u(json, p, ".optimalUtil"),
                _u(json, p, ".maxRate")
            );
            Market memory m = Market({
                totalSupplyShares: _u(json, p, ".totalSupplyShares"),
                supplyIndex: _u(json, p, ".supplyIndex"),
                totalDebtShares: _u(json, p, ".totalDebtShares"),
                borrowIndex: _u(json, p, ".borrowIndex"),
                cash: _u(json, p, ".cash"),
                reserves: _u(json, p, ".reserves"),
                totalCollateral: 0,
                lastAccrual: 0
            });
            (Market memory r, InterestLib.Accrual memory a) =
                h.accrue(m, irm, _u(json, p, ".reserveFactorBps"), _u(json, p, ".dt"));
            assertEq(r.borrowIndex, _u(json, p, ".expBorrowIndex"), string.concat(p, " borrowIndex"));
            assertEq(r.supplyIndex, _u(json, p, ".expSupplyIndex"), string.concat(p, " supplyIndex"));
            assertEq(r.reserves, _u(json, p, ".expReserves"), string.concat(p, " reserves"));
            assertEq(a.interest, _u(json, p, ".expInterest"), string.concat(p, " interest"));
            ++n;
        }
        assertEq(n, 60, "vector count");
    }

    // ---------------------------------------------------------------- properties

    function testFuzz_ConversionsFavourTheProtocol(uint256 assets, uint256 index) public view {
        assets = bound(assets, 1, 1e30);
        index = bound(index, RAY, 1000 * RAY);
        uint256[4] memory s = h.shares(assets, index);
        (uint256 depositValue,) = h.assetsOf(s[0], index);
        assertLe(depositValue, assets, "deposit cannot create value");
        assertGe(s[1] * index, assets * RAY, "withdraw burns at least the value removed");
        (, uint256 borrowedDebt) = h.assetsOf(s[2], index);
        assertGe(borrowedDebt, assets, "borrowed debt is never understated");
        assertLe(s[3] * index, assets * RAY, "repay never erases more than paid");
    }

    function testFuzz_AccrualPreservesSolvencyAndMonotonicity(
        uint256 cash,
        uint256 debt,
        uint256 dt,
        uint256 rf,
        uint256 bi,
        uint256 si
    ) public {
        cash = bound(cash, 0, 1e30);
        debt = bound(debt, 1, 1e30);
        dt = bound(dt, 1, 50 * 365 days);
        rf = bound(rf, 0, 5000);
        bi = bound(bi, RAY, 100 * RAY);
        si = bound(si, RAY, 100 * RAY);
        uint256 year = MathLib.SECONDS_PER_YEAR; // USDC preset curve: 0 / 4% / 75% / kink 80% / max 100%
        InterestRateModel irm =
            new InterestRateModel(0, 4 * RAY / 100 / year, 75 * RAY / 100 / year, 8e26, RAY / year);
        Market memory m = Market({
            totalSupplyShares: (cash + debt) * RAY / si,
            supplyIndex: si,
            totalDebtShares: debt * RAY / bi + 1,
            borrowIndex: bi,
            cash: cash,
            reserves: 0,
            totalCollateral: 0,
            lastAccrual: 0
        });
        (Market memory r, InterestLib.Accrual memory a) = h.accrue(m, irm, rf, dt);
        assertGe(r.borrowIndex, m.borrowIndex);
        assertGe(r.supplyIndex, m.supplyIndex);
        assertLe(a.reserveCut, a.interest);
        assertEq(a.interest, h.totalDebtAssets(r) - h.totalDebtAssets(m));
        // solvency is preserved by accrual: Δdebt >= Δsupply + Δreserves
        uint256 lhsBefore = m.cash + h.totalDebtAssets(m);
        uint256 rhsBefore = h.totalSupplyAssets(m) + m.reserves;
        uint256 lhsAfter = r.cash + h.totalDebtAssets(r);
        uint256 rhsAfter = h.totalSupplyAssets(r) + r.reserves;
        assertGe(lhsAfter - lhsBefore, rhsAfter - rhsBefore);
    }

    function test_NoDebtOnlyAdvancesTimestamp() public {
        InterestRateModel irm = new InterestRateModel(1e18, 1, 1, RAY / 2, 1e18);
        Market memory m = Market(100, RAY, 0, RAY, 100, 0, 0, 10);
        (Market memory r, InterestLib.Accrual memory a) = h.accrue(m, irm, 1000, 100);
        assertEq(r.lastAccrual, 100);
        assertEq(r.borrowIndex, RAY);
        assertEq(a.interest, 0);
        (r,) = h.accrue(r, irm, 1000, 100); // dt == 0
        assertEq(r.lastAccrual, 100);
    }

    function _u(string memory json, string memory prefix, string memory key) internal pure returns (uint256) {
        return vm.parseUint(vm.parseJsonString(json, string.concat(prefix, key)));
    }
}
