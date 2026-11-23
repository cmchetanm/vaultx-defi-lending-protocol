// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ConfigFixture} from "../utils/ConfigFixture.sol";
import {InterestRateModel} from "src/InterestRateModel.sol";

contract InterestRateModelTest is ConfigFixture {
    function test_KinkPoints() public view {
        InterestRateModel m = usdcIrm;
        uint256 opt = m.optimalUtilization();
        assertEq(m.borrowRate(0), m.baseRate());
        assertEq(m.borrowRate(opt), m.baseRate() + m.slope1());
        assertEq(m.borrowRate(RAY), m.baseRate() + m.slope1() + m.slope2()); // 79% APR < 100% cap
        // annualised rate at the kink is 4% minus at most one unit of per-second flooring
        uint256 aprAtKink = m.borrowRate(opt) * YEAR;
        assertLe(aprAtKink, 4 * RAY / 100);
        assertGe(aprAtKink, 4 * RAY / 100 - YEAR);
    }

    function test_MaxRateCapApplies() public {
        InterestRateModel m = new InterestRateModel(10, 100, 10_000, RAY / 2, 500);
        assertEq(m.borrowRate(RAY), 500);
        assertEq(m.borrowRate(RAY / 2), 110);
    }

    function test_RevertsOnInvalidParameters() public {
        vm.expectRevert(InterestRateModel.InvalidOptimalUtilization.selector);
        new InterestRateModel(0, 1, 1, 0, 1);
        vm.expectRevert(InterestRateModel.InvalidOptimalUtilization.selector);
        new InterestRateModel(0, 1, 1, RAY, 1);
        vm.expectRevert(InterestRateModel.InvalidMaxRate.selector);
        new InterestRateModel(5, 1, 1, RAY / 2, 4);
        uint256 tooHigh = usdcIrm.MAX_BORROW_RATE() + 1;
        vm.expectRevert(InterestRateModel.InvalidMaxRate.selector);
        new InterestRateModel(0, 1, 1, RAY / 2, tooHigh);
    }

    function test_RevertsWhenUtilizationAboveOne() public {
        vm.expectRevert(InterestRateModel.UtilizationAboveOne.selector);
        usdcIrm.borrowRate(RAY + 1);
    }

    function test_Utilization() public view {
        assertEq(usdcIrm.utilization(100, 0), 0);
        assertEq(usdcIrm.utilization(0, 0), 0);
        assertEq(usdcIrm.utilization(0, 5), RAY);
        assertEq(usdcIrm.utilization(85_000e6, 15_000e6), 15 * RAY / 100);
    }

    function test_SupplyRate() public view {
        uint256 u = 90 * RAY / 100;
        assertLt(usdcIrm.supplyRate(u, 1000), usdcIrm.borrowRate(u));
        assertEq(usdcIrm.supplyRate(0, 1000), 0);
    }

    function testFuzz_MonotonicAndBounded(uint256 u1, uint256 u2) public view {
        u1 = bound(u1, 0, RAY);
        u2 = bound(u2, 0, RAY);
        (uint256 lo, uint256 hi) = u1 <= u2 ? (u1, u2) : (u2, u1);
        InterestRateModel[3] memory ms = [usdcIrm, wethIrm, wbtcIrm];
        for (uint256 i; i < 3; ++i) {
            assertLe(ms[i].borrowRate(lo), ms[i].borrowRate(hi));
            assertLe(ms[i].borrowRate(hi), ms[i].maxRate());
        }
    }

    function testFuzz_UtilizationBounds(uint112 cash, uint112 debt) public view {
        uint256 u = usdcIrm.utilization(cash, debt);
        assertLe(u, RAY);
        if (debt == 0) assertEq(u, 0);
    }

    /// @notice Differential check: every IRM vector from the independent Python model matches exactly.
    function test_MatchesReferenceModelVectors() public {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/test/vectors/irm.json"));
        uint256 n;
        while (vm.keyExistsJson(json, string.concat(".cases[", vm.toString(n), "]"))) {
            string memory p = string.concat(".cases[", vm.toString(n), "]");
            InterestRateModel m = new InterestRateModel(
                _u(json, p, ".baseRate"),
                _u(json, p, ".slope1"),
                _u(json, p, ".slope2"),
                _u(json, p, ".optimalUtil"),
                _u(json, p, ".maxRate")
            );
            assertEq(m.borrowRate(_u(json, p, ".util")), _u(json, p, ".rate"), p);
            ++n;
        }
        assertEq(n, 87, "vector count");
    }

    function _u(string memory json, string memory prefix, string memory key) internal pure returns (uint256) {
        return vm.parseUint(vm.parseJsonString(json, string.concat(prefix, key)));
    }
}
