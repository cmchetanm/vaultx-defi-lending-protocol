# Known limitations: what is real, what is mocked, what is unsafe

VaultX is a testnet portfolio project. **It has not been audited and must not hold real funds.** This page
says plainly what the Sepolia deployment demonstrates and what it does not.

## Status by axis

| Axis | State | Evidence |
|---|---|---|
| Implemented | Contracts, reference model, indexer, worker, API, web app | this repository |
| Tested | Unit, fuzz, stateful invariant, adversarial, differential and end-to-end suites pass locally | [testing/test-report.md](testing/test-report.md) |
| Deployed | Ethereum Sepolia (testnet) only, block 12330852, 29 transactions, all succeeded | [deployment-sepolia.md](deployment-sepolia.md), `contracts/deployments/11155111.json` |
| Verified | Source verified on Etherscan for all 14 contracts, as Etherscan reported at the time of the check | `verification` in the manifest |
| Audited | **No.** No independent review of any kind | n/a |
| CI on GitHub | Not run yet: the repository has no remote. The same checks pass locally with `make ci` | test report |

## Real vs mocked on Sepolia

| Part | Real | Mocked or simplified |
|---|---|---|
| Lending pool, risk manager, rate model, oracle adapter, treasury, governor | Real contracts, built from the commit recorded in the manifest (`sourceCommit`), source-verified | n/a |
| Tokens (USDC, WETH, WBTC) | Standard ERC-20 behaviour | **Mock tokens: anyone can mint them** (the app's "Get test …" buttons). They have no value |
| Prices | The oracle adapter's validation is real: stale, zero, future-dated or incomplete prices are refused | **Mock Chainlink-style feeds whose owner (a demo key) sets any price.** They go stale 1 hour after the last push (USDC: 1 day), and then price-dependent actions stop until someone pushes again |
| Governance | OpenZeppelin AccessManager with real delays: ADMIN and RISK_MANAGER calls execute 24 hours after scheduling | **All four roles are held by one deployer key (an EOA), not a multisig.** Whoever holds that key controls the protocol, subject to the 24-hour delay |
| Liquidations | Real, permissionless, demonstrated on-chain ([demo-sepolia-run.md](demo-sepolia-run.md)) | No liquidation bot runs; the demo liquidator is a scripted account |
| Interest | Accrues per second in real time | On a testnet nobody borrows organically, so rates stay near their base |
| Sequencer-uptime check | Implemented and tested | Disabled: Sepolia is an L1 and has no sequencer |
| Indexer, API, web app | Run against Sepolia from this repository (`make up-sepolia`, `make web-sepolia`) | Not hosted anywhere; they run on the presenter's machine |

## Unsafe for production, even with real feeds and a multisig

Protocol design (also in the [threat model](threat-model.md)):

- **No audit.** The tests show the properties we thought to check; they do not show the absence of bugs.
- **Oracle outages stop liquidations.** The adapter fails closed, so during an outage unhealthy positions
  cannot be liquidated and bad debt can grow.
- **No automatic bad-debt socialization.** Bad debt is flagged (`UnbackedDebt`) and can only be written off
  from reserves by the treasurer.
- **Interest compounds per accrual, not continuously.** Idle markets are slightly under-charged.
- **Extreme long-run accrual.** A market held at 100% utilization at the maximum rate for years can overflow
  its borrow index and stop accruing (F-018).
- **Liquidation MEV.** Liquidations can be front-run; the close factor only limits the size of each call.
- **Non-upgradeable core.** A bug fix means a new deployment and a migration by users (ADR-0002).
- **Token assumptions.** Only standard, non-rebasing ERC-20 tokens with at most 18 decimals; fee-on-transfer
  tokens are rejected, rebasing tokens are not supported.
- **At most 8 listed assets**, and one chain.

Operations:

- **One key holds every role on Sepolia.** Production needs a multisig per role, a separate guardian, and
  monitoring of `OperationScheduled` events so a malicious change can be seen within the delay.
- **Unpausing takes 24 hours on Sepolia**, because unpause is an ADMIN call.
- **The indexer and API are single-instance.** The rate limit is per process (F-023); there is no high
  availability, backup or alerting setup, only the metrics and runbooks to build it on
  ([runbooks/monitoring.md](runbooks/monitoring.md)).
- **Sepolia gas differs from local gas.** Contract creation currently costs about 7 times Anvil's figures,
  and LendingPool's creation exceeds the 2^24 per-transaction gas cap of EIP-7825, which Sepolia does not
  enforce today (F-031). A network that enforces it would need LendingPool split before deploying.
- **The free RPC tier bounds the indexer.** With Alchemy's free tier it reads 10 blocks per request; a long
  backfill is slow (F-037).
