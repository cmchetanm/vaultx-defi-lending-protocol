# ADR-0005: Capped cross-collateral accounts; collateral separate from supply

**Status:** accepted (2026-12-10, decisions D1 and D2)

**Decision.** Each user has one account whose health aggregates all listed assets, and at most 8 assets can ever be listed. Collateral deposits are held idle: they earn no yield and are never lent out.

**Rationale.** This matches the multi-asset HF in the specification, and it bounds loops. Collateral is always present to be seized, and supply withdrawals need no price data, so suppliers can exit during an oracle outage.

**Consequences.** Lower capital efficiency than Aave-style supply-as-collateral. 'Cross-margin' in the roadmap's non-goals is read as margin trading and leverage loops, which remain out of scope.
