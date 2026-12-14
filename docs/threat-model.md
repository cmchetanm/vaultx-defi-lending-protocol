# VaultX threat model

Scope: the contracts in `contracts/src`, the oracle dependencies, governance roles, and the off-chain
indexer/API/UI. The status is **unaudited testnet software**. This document lists assumptions and
mitigations; it does not claim the protocol is safe.

## Trust assumptions

1. Price feeds report honest prices that are no older than their configured heartbeat. On Sepolia the feeds are **mocks under ORACLE_ADMIN control**.
2. The ADMIN and RISK_MANAGER keys are held by a multisig on any deployment that matters. **On Sepolia all four roles are held by one deployer EOA** (`admin` in the manifest), with the 24-hour delay on ADMIN and RISK_MANAGER; see `known-limitations.md`.
3. Listed tokens follow the supported-token profile in `requirements.md`.
4. The EVM and the chain behave as specified. Reorgs deeper than the indexer's confirmation depth are out of scope.

## Threats and mitigations

| # | Threat | Mitigation | Test |
|---|---|---|---|
| T1 | Reentrancy through token callbacks (ERC-777-like, malicious token) | `nonReentrant` on every external mutating function; checks-effects-interactions; state written before transfers | `test/adversarial/ReentrancyAttacks.t.sol` (repay, collateral withdrawal, liquidation, read-only); supply hook test |
| T2 | Incorrect decimal normalization | Decimals stored at listing (1–18); feed decimals stored at `setFeed` (≤18); all values via `mulDiv`; vectors across 6/8/18 decimal combinations | health and liquidation vectors, fuzz |
| T3 | Stale, zero, negative or incomplete oracle data | `OracleAdapter` rejects `answer ≤ 0`, `updatedAt == 0`, a future `updatedAt`, `age > heartbeat`, `answeredInRound < roundId`, a feed revert (try/catch), and sequencer down or within the grace period | `OracleAdapter.t.sol` per branch; `test/adversarial/OracleAttacks.t.sol` at pool level |
| T4 | Oracle manipulation and flash-loan price attacks | Only push-based aggregator feeds are used, never AMM spot prices. A flash loan cannot move them. Residual: compromised or erroneous feed | documented residual; `test_InflatedPriceIsBoundedByLtvAndCorrectedByLiquidation` |
| T5 | Oracle outage | Fail closed: borrow, collateral withdrawal and liquidation revert; supply exits, repay and collateral deposit stay open. Residual: no liquidations during an outage, so bad debt can accumulate | `OracleAttacks.t.sol`; `test_OracleOutageFailsClosedButKeepsExitsOpen` |
| T6 | Share inflation and donation attacks | Internal `cash` accounting (donations are ignored); indices start at 1.0 and grow only through accrual; zero-share deposits revert | donation test, first-depositor test |
| T7 | Rounding exploitation (dust loops) | Protocol-favouring rounding on every conversion (financial-model §1); zero-share repays and withdrawals revert | conversion fuzz, stateful invariants |
| T8 | Insolvency through accounting error | Solvency invariant, share conservation, differential tests against the Python model | invariant suite; 400-step replay; live differential fuzzing (`make diff-fuzz`) |
| T9 | Liquidation over-seizure or a liquidation that makes the position worse | Seize capped at the balance with repay recomputed up; close factor; `LT × (1+bonus) < 1` enforced at configuration | liquidation vectors and fuzz; handler INV-8 to INV-11 |
| T10 | Unauthorized configuration change | `AccessManager` `restricted` modifier on every setter; parameter validation; execution delays | `RoleCompromise.t.sol`; handler INV-12 |
| T11 | Role compromise: GUARDIAN | Can only pause; unpause requires ADMIN; repay, collateral deposit and liquidation stay open while paused | `PauseGaps.t.sol`; `test_GuardianCanOnlyPause` |
| T12 | Role compromise: ADMIN or RISK_MANAGER | 24h delay on Sepolia, multisig, monitoring of `OperationScheduled` events; residual risk acknowledged | delay tests; `test_CompromisedRiskManagerIsBoundedByValidation` |
| T13 | Denial of service through unbounded loops | At most 8 listed assets; no per-user arrays; no external loops over users | gas tests |
| T14 | Front-running and MEV on liquidations | Inherent; close factor limits the size per call; bonus kept moderate | documented |
| T15 | Token transfer failures and non-standard returns | SafeERC20; fee-on-transfer rejected by a balance-delta check | false-return, no-return and fee-on-transfer mocks |
| T16 | Timestamp manipulation | Validator drift of a few seconds has negligible effect on per-second accrual. Long dormancy and decades of accrual handled; index-overflow horizon in F-018 | `test/adversarial/TimeAttacks.t.sol` |
| T17 | Indexer reorg or duplicate events causing wrong UI data | Idempotent inserts keyed on `(chain_id, tx_hash, log_index)`, parent-hash checks with rollback, and reconciliation; the UI reads balances on-chain | reorg tests |
| T18 | Malicious frontend or API | The UI never treats API data as authoritative for transactions; hashes and explorer links are shown | e2e |
| T19 | Self-liquidation | Allowed: equivalent to repaying and withdrawing at the bonus, and bounded by the same checks; not profitable versus an honest liquidator | `test_SelfLiquidationIsAllowedAndUnprofitable` |
| T20 | Bad debt | Flagged with an `UnbackedDebt` event; written off against reserves by TREASURER; no automatic socialization | `test_CollateralCapAndBadDebtCover`; handler cover path |

## Residual risks (known limitations)

No independent audit. No automatic bad-debt socialization. Liquidations stop during oracle outages.
Linear-per-interval compounding under-charges idle markets slightly. Governance relies on key holders.
Testnet prices are mocked. A market held at 100% utilization at the maximum allowed rate for years can
overflow its borrow index and stop accruing (F-018).
