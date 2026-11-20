# ADR-0006: Pause semantics

**Status:** accepted

**Decision.** GUARDIAN can set a global pause, per-asset supply and borrow pauses, and a liquidation pause. Only ADMIN can unpause. The global pause blocks supply, withdraw, borrow and withdrawCollateral. **Repay, depositCollateral and liquidate stay available**, because blocking them would increase insolvency risk. The separate liquidation pause exists only for oracle emergencies.

**Consequences.** A compromised guardian can freeze exits until ADMIN acts. A pause cannot reverse finalized transactions.
