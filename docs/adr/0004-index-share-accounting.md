# ADR-0004: Index-based share accounting and rounding policy

**Status:** accepted

**Decision.** Supply and debt are tracked as shares against RAY indices that start at 1.0 and grow only through accrual. Liquidity is an internal `cash` counter, never `balanceOf`. All rounding favours the protocol (financial-model §1).

**Consequences.** Donations cannot inflate share prices. Interest is distributed without iterating over users. Rounding dust accumulates as a tiny pool surplus.
