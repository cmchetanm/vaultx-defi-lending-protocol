# Runbook: incident response

For the Sepolia deployment, where every role is held by the deployer key (`vaultx-deployer`,
`0x5b14eD2C0E80c090B98E966b69C553b5e58102c4`). A deployment holding real value would need separate role
holders, a multisig and an on-call rota; this runbook still applies to it, with those people in place.

**A pause cannot reverse finalized transactions.** It only stops new ones.

## Severity

| Level | Examples | First response |
|---|---|---|
| SEV-1 | funds can be taken or are being taken; accounting broken (solvency invariant violated); a role key leaked | pause immediately, then investigate |
| SEV-2 | bad debt (`UnbackedDebt`); oracle reporting wrong prices; liquidations failing for healthy reasons | consider a targeted pause (asset or liquidations); investigate within hours |
| SEV-3 | indexer or API down or drifting; UI wrong while the chain is right | fix the service; balances in the UI come from the chain and stay correct ([reorg.md](reorg.md)) |

## Pause authority

| Action | Role | Delay on Sepolia | Call |
|---|---|---|---|
| Pause everything | GUARDIAN | none | `RiskManager.pause()` |
| Pause supply or borrow of one asset | GUARDIAN | none | `pauseSupply(asset)`, `pauseBorrow(asset)` |
| Pause liquidations (oracle emergencies only) | GUARDIAN | none | `pauseLiquidations()` |
| Unpause anything | ADMIN | **24 hours** | `unpause()`, `unpauseSupply(asset)`, ... scheduled via the governor |

The global pause stops supply, withdraw, borrow and collateral withdrawal. **Repay, collateral deposit and
liquidation stay open**, so users can reduce risk while paused (ADR-0006).

Commands (the keystore asks for its password; addresses are in [../deployment-sepolia.md](../deployment-sepolia.md)):

```bash
# immediate (GUARDIAN)
cast send <riskManager> "pause()" --account vaultx-deployer --rpc-url "$SEPOLIA_RPC_URL"

# unpause (ADMIN): schedule now, execute after 24 hours
DATA=$(cast calldata "unpause()")
cast send <governor> "schedule(address,bytes,uint48)" <riskManager> "$DATA" 0 --account vaultx-deployer --rpc-url "$SEPOLIA_RPC_URL"
cast send <governor> "execute(address,bytes)" <riskManager> "$DATA" --account vaultx-deployer --rpc-url "$SEPOLIA_RPC_URL"

# a scheduled operation that should not run (e.g. scheduled by a leaked key) is cancelled by ADMIN
cast send <governor> "cancel(address,address,bytes)" <caller> <target> "$DATA" --account vaultx-deployer --rpc-url "$SEPOLIA_RPC_URL"
```

## Steps

1. **Declare.** Write down the time, who noticed, what was seen and the severity. One person leads.
2. **Contain.** SEV-1: pause. A leaked key: pause, then cancel any operation it scheduled on the governor
   (`OperationScheduled` events) and plan the key rotation through ADMIN (role grants are delayed too).
3. **Preserve evidence** before anything is restarted or reset: transaction hashes and blocks, the
   `reconciliation_runs` and `jobs` rows, service logs (`docker compose logs > file`), a database dump
   (`pg_dump`), and the deployment manifest at the current commit. Do not `make reset` the database.
4. **Communicate.** A short notice to users: what is affected, what still works (repay, collateral deposit,
   liquidation stay open under a pause), and when the next update comes. State facts only.
5. **Recover.** Fix the cause. The contracts are not upgradeable (ADR-0002): a contract bug means a new
   deployment and a migration plan, not a patch. Unpause through the 24-hour ADMIN path once the cause is
   fixed and verified.
6. **Reconcile.** Let the indexer catch up, enqueue a reconciliation (`vaultx-indexer enqueue reconcile`) and
   check `/api/v1/indexer/status` shows no drift.
7. **Postmortem** within a week: timeline, cause, impact, what worked, what did not, and actions. Record any
   defect in [../security/findings.md](../security/findings.md) with a regression test.

## Oracle incident (Sepolia mocks)

Stale feeds are expected on Sepolia (1-hour heartbeat): `make refresh-prices-sepolia` re-pushes the current
prices. A wrong price pushed by mistake: push the right one with the oracle key (`setPrice` on the feed), and
consider `pauseLiquidations()` first if positions became liquidatable because of it.
