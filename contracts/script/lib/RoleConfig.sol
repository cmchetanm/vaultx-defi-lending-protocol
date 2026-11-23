// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {RiskManager} from "src/RiskManager.sol";
import {VaultXGovernor} from "src/VaultXGovernor.sol";
import {Roles} from "src/libraries/Roles.sol";

/// @title RoleConfig
/// @notice Single source of truth for the function-to-role mapping (docs/requirements.md, ADR-0008).
///         Any `restricted` function not listed here stays on AccessManager's default, ADMIN.
///         Must be called by an account holding ADMIN on `gov`.
library RoleConfig {
    function riskManagerSelectors() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](6);
        s[0] = RiskManager.setRiskParams.selector;
        s[1] = RiskManager.setReserveFactor.selector;
        s[2] = RiskManager.setCaps.selector;
        s[3] = RiskManager.setAssetFlags.selector;
        s[4] = RiskManager.setCloseFactor.selector;
        s[5] = RiskManager.setLiquidationDust.selector;
    }

    function guardianSelectors() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](4);
        s[0] = RiskManager.pause.selector;
        s[1] = RiskManager.pauseLiquidations.selector;
        s[2] = RiskManager.pauseSupply.selector;
        s[3] = RiskManager.pauseBorrow.selector;
    }

    function configure(VaultXGovernor gov, address riskManager) internal {
        gov.setTargetFunctionRole(riskManager, riskManagerSelectors(), Roles.RISK_MANAGER);
        gov.setTargetFunctionRole(riskManager, guardianSelectors(), Roles.GUARDIAN);
    }
}
