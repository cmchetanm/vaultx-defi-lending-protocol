// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {HealthLib} from "src/libraries/HealthLib.sol";

contract HealthHarness {
    function evaluate(uint256[6][] memory positions)
        external
        pure
        returns (HealthLib.AccountHealth memory h)
    {
        for (uint256 i; i < positions.length; ++i) {
            uint256[6] memory p = positions[i];
            // forge-lint: disable-next-line(unsafe-typecast) test inputs are generated within range
            HealthLib.add(h, p[0], p[1], p[2], uint8(p[3]), uint16(p[4]), uint16(p[5]));
        }
    }

    function hf(HealthLib.AccountHealth memory h) external pure returns (uint256, bool, bool) {
        return (HealthLib.healthFactor(h), HealthLib.isLiquidatable(h), HealthLib.isWithinBorrowLimit(h));
    }
}

contract HealthLibTest is Test {
    HealthHarness internal h = new HealthHarness();

    /// @notice All 60 multi-asset health vectors from the Python model (6/8/18 decimals) match exactly.
    function test_MatchesReferenceModelVectors() public view {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/test/vectors/health.json"));
        uint256 n;
        while (vm.keyExistsJson(json, string.concat(".cases[", vm.toString(n), "]"))) {
            string memory c = string.concat(".cases[", vm.toString(n), "]");
            uint256 k;
            while (vm.keyExistsJson(json, string.concat(c, ".positions[", vm.toString(k), "]"))) ++k;
            uint256[6][] memory ps = new uint256[6][](k);
            for (uint256 j; j < k; ++j) {
                string memory p = string.concat(c, ".positions[", vm.toString(j), "]");
                ps[j] = [
                    _u(json, p, ".collateral"),
                    _u(json, p, ".debt"),
                    _u(json, p, ".price"),
                    _u(json, p, ".decimals"),
                    _u(json, p, ".ltvBps"),
                    _u(json, p, ".ltBps")
                ];
            }
            HealthLib.AccountHealth memory r = h.evaluate(ps);
            assertEq(r.collateralValue, _u(json, c, ".expCollateralValue"), c);
            assertEq(r.borrowLimit, _u(json, c, ".expBorrowLimit"), c);
            assertEq(r.liqAdjustedCollateral, _u(json, c, ".expLiqAdjusted"), c);
            assertEq(r.debtValue, _u(json, c, ".expDebtValue"), c);
            (uint256 factor,,) = h.hf(r);
            assertEq(factor, _u(json, c, ".expHealthFactor"), c);
            ++n;
        }
        assertEq(n, 60, "vector count");
    }

    function test_SpecExample_HF_1_33() public view {
        // adjusted collateral $8,000 vs debt $6,000 -> HF 1.333...
        uint256[6][] memory ps = new uint256[6][](2);
        ps[0] = [uint256(10_000e6), 0, 1e18, 6, 7500, 8000];
        ps[1] = [uint256(0), 3e18, 2000e18, 18, 7500, 8000];
        HealthLib.AccountHealth memory r = h.evaluate(ps);
        (uint256 factor, bool liquidatable,) = h.hf(r);
        assertEq(r.liqAdjustedCollateral, 8000e18);
        assertEq(r.debtValue, 6000e18);
        assertEq(factor, 1_333_333_333_333_333_333);
        assertFalse(liquidatable);
    }

    function test_ExactBoundaryIsNotLiquidatable() public view {
        uint256[6][] memory ps = new uint256[6][](2);
        ps[0] = [uint256(10_000e6), 0, 1e18, 6, 7500, 8000];
        ps[1] = [uint256(0), 8000e6, 1e18, 6, 7500, 8000];
        (uint256 factor, bool liquidatable,) = h.hf(h.evaluate(ps));
        assertEq(factor, 1e18);
        assertFalse(liquidatable);
        ps[1][1] += 1;
        (, liquidatable,) = h.hf(h.evaluate(ps));
        assertTrue(liquidatable);
    }

    function test_NoDebtMeansMaxHealth() public view {
        uint256[6][] memory ps = new uint256[6][](1);
        ps[0] = [uint256(1), 0, 1e18, 18, 7500, 8000];
        (uint256 factor, bool liquidatable, bool within) = h.hf(h.evaluate(ps));
        assertEq(factor, type(uint256).max);
        assertFalse(liquidatable);
        assertTrue(within);
    }

    function _u(string memory json, string memory prefix, string memory key) internal pure returns (uint256) {
        return vm.parseUint(vm.parseJsonString(json, string.concat(prefix, key)));
    }
}
