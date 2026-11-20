# ADR-0008: Governance through OpenZeppelin AccessManager

**Status:** accepted

**Decision.** VaultXGovernor extends OZ v5 `AccessManager`. Every privileged function is `restricted` and mapped to a role. Execution delays are set per role member: ADMIN and RISK_MANAGER get 24h on Sepolia and 0 on Anvil; GUARDIAN and TREASURER get 0. On Sepolia, ADMIN is held by a Safe if one is available, otherwise by the deployer EOA, as stated in the manifest.

**Consequences.** Delays, scheduling and cancellation come built in, without a separate TimelockController. Token voting is out of scope.
