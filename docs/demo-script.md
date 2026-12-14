# Demo script (about 7 minutes)

A walkthrough for presenting VaultX on Sepolia: the web app, Etherscan and the scripted liquidation. Every
number shown comes from the chain at the time of the demo. Testnet only, not audited: say so at the start.

## Before the session (15 minutes ahead)

On a machine other than the deploying one, follow "Presenting from another machine" in [setup.md](setup.md) first.

```bash
make presenter-check                  # tools, .env, network, demo accounts, prices: READY or what to fix
make demo-sepolia STEP=unwind         # only if a previous run left the borrower with a position
make refresh-prices-sepolia           # feeds go stale 1 hour after the last push (USDC: a day)
make presenter-check                  # again: should now say READY
make up-sepolia                       # indexer, worker, API for history (:8001)
make build-web-sepolia && make preview-web-sepolia    # the app on http://localhost:4174
```

- Each demo account needs a little Sepolia ETH (`make fund-demo-sepolia` tops them up to 0.005 ETH; one full
  run costs a tiny fraction of that at current Sepolia gas prices).
- Open tabs: the app (Markets), [deployment-sepolia.md](deployment-sepolia.md) for the Etherscan links, and a
  terminal in the repository.
- Optional, for the "do it yourself" part: a browser wallet on Sepolia with a little Sepolia ETH.
- Each `make demo-sepolia` step takes about a minute (it waits for each transaction). If the network is slow,
  use the recorded run in [demo-sepolia-run.md](demo-sepolia-run.md) instead: every transaction is linked.

## Script

**1. What it is (0:00–0:45).** VaultX is an overcollateralized lending protocol: lenders supply assets and
earn interest; borrowers post collateral and borrow against it; positions that become unsafe are liquidated
by anyone. Testnet project, not audited, mock tokens and mock price feeds.

**2. The live deployment (0:45–1:30).** On the app's Protocol page: the six contracts, the risk parameters
(loan-to-value, liquidation threshold, bonus), the indexer at lag 0 and the last reconciliation matching the
chain. Click one address: Etherscan shows the verified source. Point out the governance: risk changes wait 24
hours; the guardian can pause immediately but cannot unpause.

**3. Open a position (1:30–3:00).** In the terminal: `make demo-sepolia STEP=open`. The supplier lends 20,000
USDC; the borrower deposits 5 WETH ($10,000 at $2,000) and borrows 7,000 USDC, within its 75% limit. Refresh
Markets: utilization and rates moved. Liquidations page, "Check an account" with the borrower
`0x2BaF0756224B843740706CDC0971280a77E50bC1`: health factor about 1.14 (5 × 2,000 × 80% / 7,000).

**4. The price crash (3:00–4:00).** `make demo-sepolia STEP=crash`: the oracle pushes WETH at $1,700. The
collateral is now worth $8,500; the health factor drops to about 0.97, below 1, and the app marks the account
liquidatable. Explain that prices are validated: stale, zero or future-dated prices are refused, so a broken
feed stops borrowing and liquidations rather than letting them use a wrong price.

**5. Liquidation (4:00–5:30).** `make demo-sepolia STEP=liquidate`: the liquidator repays half the debt (the
50% close factor) and receives WETH worth the repayment plus a 5% bonus, of which a tenth goes to the protocol
(4.5% net). The borrower is healthy again, at about 1.10. Liquidations page: the event appears with its
transaction; follow the link to Etherscan and show the token transfers.

**6. Under the hood (5:30–6:30).** One slide or the README: the contracts are tested against an independent
Python model of the same math, with stateful invariants (solvency, share conservation, no over-seizure), fuzzing
and adversarial tests (reentrancy, bad oracles, role compromise). The indexer handles chain reorganizations and
reconciles its data with the contracts. Balances in the app come from the chain, never from the indexer.

**7. Limits and close (6:30–7:00).** What is mocked and what is unsafe for production
([known-limitations.md](known-limitations.md)): no audit, mock prices, one key holds all roles on Sepolia. Then
`make demo-sepolia STEP=restore` to put WETH back at $2,000, and `STEP=unwind` to leave a clean state.

## Rehearsal: one real-wallet run through the app

The browser test suites use a mock wallet, and the recorded Sepolia run was signed by scripts. This
checklist covers the remaining path: a real browser wallet signing through the app on Sepolia. Do it once
on the presenting machine before the session, so that if a client asks you to click it live, it has been
done before.

**Setup**

- Use a **fresh wallet account**, not one of the four demo keys. A borrow from the demo borrower would leave
  a position that breaks `STEP=liquidate`.
- Give it a little Sepolia ETH, about 0.005 ETH, from a Sepolia faucet or from your own wallet.
- Prices must be fresh: run `make refresh-prices-sepolia` within the hour before you start. A stale feed makes
  Borrow and the health preview show "unavailable".
- Have the app open at http://localhost:4174 (`make preview-web-sepolia`). Run `make up-sepolia` for the
  Activity page.

**Steps**

Tick each step, and note the transaction hash of each one that is signed.

| # | Action in the app | Expected |
|---|---|---|
| 1 | Header: **Connect wallet**, approve in the wallet | Address and `chain 11155111` badge shown |
| 2 | In the wallet, switch to another network | Warning "Your wallet is on chain …"; action buttons disabled. **Switch to Sepolia** restores them |
| 3 | Markets → USDC → **Get test USDC**; WETH → **Get test WETH** | 10,000 USDC and 10 WETH minted; the transaction shows pending → confirmed with an Etherscan link |
| 4 | USDC → Supply 1,000: **Approve 1,000 USDC**, then **Supply** | Approval for exactly 1,000 (not unlimited); supply confirms; supplied balance shows 1,000 |
| 5 | WETH → Deposit collateral 2: approve, then **Deposit collateral** | Collateral shows 2 WETH; health factor ∞ (no debt) |
| 6 | USDC → Borrow 1,000; read the health preview first | Preview is about 3.2 (2 × 2,000 × 80% / 1,000) and labelled an estimate; after confirming, the account page shows the same value from the chain |
| 7 | Start a Repay and **reject** it in the wallet | The app shows the rejection; nothing is sent; the form is usable again |
| 8 | USDC → Repay → **Max**: approve, then **Repay** | Debt goes to 0, with no dust left |
| 9 | WETH → Withdraw collateral → **Max** | Collateral 0; WETH back in the wallet |
| 10 | USDC → Withdraw → **Max** | Supplied balance 0, plus any interest earned |
| 11 | Activity page (needs `make up-sepolia`) | The steps above appear in order once the indexer catches up (about a minute at 12 s polling) |
| 12 | Open two of the transaction links | Etherscan shows the same transactions, all successful |

If every step passes, record it in [testing/test-report.md](testing/test-report.md) under "Not covered": give the
date, the wallet used and the hashes. Until then, that gap stays as written there.

## If something goes wrong

| Symptom | Cause | Fix |
|---|---|---|
| Prices show "unavailable" | feeds stale | `make refresh-prices-sepolia` |
| `liquidate` stops with `NotLiquidatable` | the borrower still had an earlier position, so the crash did not take it below 1 | `STEP=restore`, `STEP=unwind`, then start again at `open` |
| `MissingKey` | demo keys not in `.env` | add `SUPPLIER_KEY`, `BORROWER_KEY`, `LIQUIDATOR_KEY`, `ORACLE_KEY` |
| History pages empty or "stale" | indexer not running or behind | `make up-sepolia`, `make logs-sepolia` |
| Wallet shows the wrong network | wallet not on Sepolia | the app's network switch button, or select Sepolia in the wallet |
