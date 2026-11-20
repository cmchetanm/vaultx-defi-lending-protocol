// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";

/// @notice Smoke test: the reference-model vectors are readable from Foundry (decimal strings, uint256-safe).
///         The real differential checks against contracts arrive with M2-M5.
contract VectorsTest is Test {
    function _load(string memory name) internal view returns (string memory) {
        return vm.readFile(string.concat(vm.projectRoot(), "/test/vectors/", name, ".json"));
    }

    function test_VectorFilesParse() public view {
        string[4] memory files = ["irm", "accrual", "health", "liquidation"];
        for (uint256 i; i < files.length; ++i) {
            string memory json = _load(files[i]);
            assertEq(vm.parseJsonUint(json, ".seed"), 20_261_210);
            assertGt(vm.parseJsonKeys(json, ".cases[0]").length, 0);
        }
    }

    function test_LargeUintStringsRoundTrip() public view {
        string memory json = _load("accrual");
        uint256 bi = vm.parseUint(vm.parseJsonString(json, ".cases[0].expBorrowIndex"));
        assertGe(bi, 1e27);
    }
}
