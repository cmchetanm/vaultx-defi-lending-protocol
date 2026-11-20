# Security findings register

Every finding is recorded with its source, severity, decision and residual risk. This register records internal
tooling output and self-review only. **It is not an audit.**

| ID | Date | Source | Location | Severity | Description | Decision / fix | Regression test | Residual risk |
|---|---|---|---|---|---|---|---|---|
| F-001 | 2026-12-10 | Slither 0.11.6 `low-level-calls` | `src/mocks/MockWETH.sol` `withdraw` | Informational | Low-level `call` sends ETH on unwrap | Accepted. This is the WETH9 pattern: the balance is burned before the call and the call result is checked. Suppressed inline with the reason. Mock only; never used by the pool | `Mocks.t.sol::test_MockWETH_WrapUnwrap` | None (testnet mock) |
| F-002 | 2026-12-10 | Slither 0.11.6 `naming-convention` | `src/mocks/MockERC20.sol` `_DECIMALS` | Informational | Immutable not in mixedCase | Accepted. The project follows the forge-lint convention (SCREAMING_SNAKE_CASE for immutables). Suppressed inline with the reason | n/a | None |
