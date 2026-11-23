// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Roles} from "./libraries/Roles.sol";
import {AccessManager} from "@openzeppelin/contracts/access/manager/AccessManager.sol";

/// @title VaultXGovernor
/// @notice Authority for every `restricted` VaultX function (ADR-0008). Roles, per-member execution delays,
///         scheduling and cancellation come from OpenZeppelin AccessManager; this contract only fixes the
///         initial admin and labels the protocol roles so they are visible in events and explorers.
/// @dev The function-to-role mapping is configured by the deployment script (script/DeployCore.s.sol).
contract VaultXGovernor is AccessManager {
    constructor(address initialAdmin) AccessManager(initialAdmin) {
        _labelRole(Roles.RISK_MANAGER, "RISK_MANAGER");
        _labelRole(Roles.GUARDIAN, "GUARDIAN");
        _labelRole(Roles.TREASURER, "TREASURER");
    }

    function _labelRole(uint64 roleId, string memory label) private {
        emit RoleLabel(roleId, label);
    }
}
