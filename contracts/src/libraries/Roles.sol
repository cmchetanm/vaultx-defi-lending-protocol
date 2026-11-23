// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title Roles
/// @notice AccessManager role ids used by VaultX. ADMIN is AccessManager's built-in role 0.
///         See docs/requirements.md ("Roles and permitted actions") and ADR-0008.
library Roles {
    uint64 internal constant ADMIN = 0; // AccessManager.ADMIN_ROLE
    uint64 internal constant RISK_MANAGER = 1; // risk parameters, caps, close factor, reserve factor
    uint64 internal constant GUARDIAN = 2; // pause only; cannot unpause
    uint64 internal constant TREASURER = 3; // reserves and treasury movements
}
