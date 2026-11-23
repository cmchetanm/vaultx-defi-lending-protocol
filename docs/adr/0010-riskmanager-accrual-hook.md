# ADR-0010: RiskManager settles interest before rate-affecting changes

**Status:** accepted (2026-12-10, during M2)

**Context.** Interest accrues lazily, when an asset is next touched. If governance changes an asset's
interest-rate model or reserve factor while the market has unaccrued time, the pool would later apply the
*new* parameters retroactively to the whole elapsed period.

**Decision.** `RiskManager.setInterestRateModel` and `setReserveFactor` call `IAccrualHook(pool).accrue(asset)`
before writing the new value. The pool address is set once, by ADMIN. `accrue` is a public, permissionless
pool function with no privileged effect.

**Consequences.** Parameter changes are correct by construction, so they do not rely on governance remembering to
batch an `accrue` call. This adds one call edge RiskManager → LendingPool, so the dependency graph is no longer
strictly acyclic (plan §2.2). It is safe because the pool only *reads* RiskManager and `accrue` cannot call back
into a RiskManager setter. Tested in `RiskManager.t.sol::test_AccruesBeforeRateAffectingChanges`, which shows that
the hook observes the *old* parameters.
