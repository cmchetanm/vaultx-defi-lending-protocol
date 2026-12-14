# End-to-end scenarios (milestone M9)

This maps the roadmap's §9 to the tests that automate it. All of it runs locally against Anvil and is
**tested locally only**: nothing here is deployed to a testnet yet (milestone M10).

## How it runs

`make test-e2e-full` (`apps/web/e2e/run.sh` with `E2E_STACK=full`) starts, from nothing:

1. Anvil on port 8546 and a fresh deployment (`Deploy.s.sol`): mock tokens and feeds, governance, oracle,
   risk manager, pool, treasury, three listed markets.
2. A fresh Postgres database `vaultx_e2e` (needs `make up`), migrated with Alembic.
3. The real indexer (0 confirmations, 0.3 s polls), the job worker (reconciles every 3 s) and the read API
   (stale after 5 s).
4. The web app (Vite) with the E2E mock wallet, then Playwright: `apps/web/e2e/scenario.spec.ts`.

Three people use the UI at once, in separate browser contexts with separate wallets: a **supplier**
(Anvil account 2), a **borrower** (3) and a **liquidator** (4). The **operator** (account 0: oracle admin,
guardian, risk manager) acts directly on the RPC, as a multisig or keeper would. Every transaction is real
and mined by Anvil. The run also fails if any scheduled reconciliation found drift during the scenario
(the UI shows only the latest one).

`make test-e2e` runs the shorter single-wallet journey (`journey.spec.ts`) with the API deliberately down.

## The 10-step flow

| Roadmap §9 step | Where | What is asserted |
|---|---|---|
| 1. Deploy mock assets and feeds | `run.sh` (Deploy.s.sol); scenario step 1 | Markets listed from the deployment manifest, prices read live from the chain |
| 2. Register a market | Deploy.s.sol `listAsset` ×3; scenario step 1 | USDC, WETH and WBTC shown, WETH at $2,000 |
| 3. Supplier deposits liquidity | step 2 | Faucet, exact approval, supply 10,000 USDC through the UI |
| 4. Borrower deposits collateral | step 3 | 5 WETH deposited as collateral through the UI |
| 5. Borrower borrows within limits | step 3 | 7,000 USDC borrowed (limit 7,500) |
| 6. Accrue interest | step 4 | 90 days pass (`evm_increaseTime`); debt and supply grow, reserves take their cut; the Position page shows exactly the on-chain balances |
| 7. Price makes the position unhealthy | step 5 | WETH to $1,700; health factor below 1, shown as such |
| 8. Liquidator repays and receives collateral | step 6 | Liquidation through the UI (third wallet): about half the debt repaid, WETH received worth more than the repayment and at most the 5% bonus, health restored |
| 9. Indexer records events | step 7 | Borrower's Activity shows collateral, borrow and both liquidation legs; Liquidations page lists it; the Protocol page shows a reconciliation that matches the chain, and no reorgs |
| 10. UI displays updated state | steps 4–7 | Every page after each action; on-chain values marked with their block, indexed values with theirs |

## Failure cases

| Roadmap §9 case | Where | What is asserted |
|---|---|---|
| RPC outage | scenario step 8 | Browser requests to the RPC are refused: a banner names the last block read, the last values stay on screen; when the RPC returns, the banner clears by itself |
| Duplicate logs | indexer integration tests | `test_duplicate_logs_within_a_batch_are_stored_once`, `test_restart_resumes_from_the_checkpoint`, `test_missed_event_is_detected_and_repaired_by_a_backfill_job` (events are keyed by tx hash and log index and inserted idempotently). Not reproducible through a browser: a node does not serve duplicate logs on request |
| Pre-finality reorg | scenario step 11; indexer tests | A supply made through the UI is indexed and shown in Activity, then the chain reverts to before it and grows longer without it. The row disappears, the Protocol page counts 1 reorg, and reconciliation matches the new chain. Unit level: `test_reorg_rolls_back_orphaned_blocks_and_replays_the_new_fork`, `test_reorg_to_a_shorter_chain`, `test_reorg_deeper_than_the_limit_stops_the_indexer`, `test_reconcile_during_an_unrepaired_reorg_records_nothing` |
| Oracle outage | scenario step 9; journey | The WETH feed reverts: WETH shows "unavailable", a borrow is refused before signing with an explanation, while withdrawing supply (no price needed) still goes through. The journey covers a stale feed. Contract level: `OracleAttacks.t.sol` |
| Token transfer revert | Foundry tests | `test_PausedTokenRevertsAtomically`, `test_RejectsFalseReturningToken`, `test_RejectsFeeOnTransferToken`, `test_SupportsNoReturnToken` (`LendingPoolSupply.t.sol`), reentrant tokens in `ReentrancyAttacks.t.sol`. In the UI, a transfer that would fail (e.g. allowance too low) is caught by the simulation before signing (journey, liquidation step). The mock tokens deployed for the UI cannot be made to fail transfers, so no browser test |
| Pause during borrow | scenario step 10 | Mining is held; the borrower's transaction passes simulation and is pending; the guardian sends `pauseBorrow` with a higher tip, and both are mined in one block, pause first. The UI reports "Mined but reverted" with the hash, no debt was created, later attempts are refused before signing, and borrowing works again after `unpauseBorrow` |
| Backend outage while direct contract reads remain available | scenario step 12; journey | The indexer is stopped: Activity is marked stale with a notice and still shows the last indexed history; the Position page stays live and a repay goes through. The journey runs with no API at all |

## Demo script

`contracts/script/Demo.s.sol` runs the recorded demo in phases (`PHASE=open|crash|liquidate|restore|unwind`, plus `refresh` and `fund`
for testnets) against
any deployment manifest. `make demo-local` runs open, a 30-day warp, crash, liquidate on the local Anvil
(`make anvil`, `make deploy-local`). Locally the actors are Anvil's development accounts, derived at run time
from Anvil's public test mnemonic; on any other chain the script requires `*_KEY` variables and refuses to
run without them. Tested by `contracts/test/integration/Demo.t.sol`. Presenting it on Sepolia: [../demo-script.md](../demo-script.md).

## Findings from this milestone

F-027 to F-030 in `docs/security/findings.md`. The first three are real defects in the UI and indexer that
only the full-stack scenario exposed (a revert reported as "unknown", a false drift alarm during a reorg, an
RPC outage that was invisible).
