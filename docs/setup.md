# Setup, local reset and deployment commands

## Prerequisites (pinned)

| Tool | Version | Notes |
|---|---|---|
| Foundry (forge, anvil, cast) | v1.10.1 | `foundryup --install v1.10.1`. On glibc < 2.32 (e.g. Ubuntu 20.04) use the release's `alpine_amd64` build and verify its `.sha256` |
| solc | 0.8.28 | downloaded automatically by forge |
| OpenZeppelin Contracts | v5.7.0 | git submodule `contracts/lib/openzeppelin-contracts` |
| forge-std | v1.17.0 | git submodule |
| Python | 3.12 | managed by `uv` (0.13.7) |
| Node.js | 24 (≥ 22) | web app |
| Docker + Compose v2 | — | Postgres 16.16 and the API |
| Slither | 0.11.6 | run through `uv tool run` (no global install needed) |

## First run

```bash
git clone --recurse-submodules <repo> && cd vaultx-defi-lending-protocol
cp .env.example .env            # optional; the defaults work locally (see "Environment" below)
make bootstrap                  # submodules, uv envs, npm ci
make build
make up                         # Postgres on 127.0.0.1:5433, migrations, API on 127.0.0.1:8000
make test                       # model, contracts, API, indexer (own Anvil + compose DB), web
```

## Local chain

```bash
make anvil                      # terminal 1: deterministic chain (id 31337, default test mnemonic)
make deploy-local               # terminal 2: mocks, governance, oracle, treasury, pool, listed markets
cat contracts/deployments/31337.json
make indexer                    # terminal 3: index the deployment into Postgres (metrics on :9101)
make worker                     # terminal 4 (optional): runs backfill / reconcile jobs
                                #   (VAULTX_RECONCILE_INTERVAL_S=600 also schedules reconciliations)
make demo-local                 # the recorded demo: open positions, 30 days pass, WETH crashes, liquidation
curl -s localhost:8000/api/v1/markets
```
The indexer and worker run on the host because Anvil listens on 127.0.0.1 only (binding it publicly would
expose the unlocked test accounts). Against a remote RPC they also run in Compose:
`VAULTX_RPC_URL=... docker compose -f infra/docker-compose.yml --profile indexer up -d`.
API reference: `docs/api.md`. Reorgs and drift: `docs/runbooks/reorg.md`.

## Web app

```bash
make web                        # http://localhost:5173 against the local deployment; /api is proxied to :8000
```
Use a browser wallet (e.g. MetaMask) on network `http://127.0.0.1:8545`, chain id 31337, with an Anvil test
account. The "Get test …" buttons mint mock tokens. After `make deploy-local`, restart `make web`: the
deployment manifest is compiled in (ADR-0012).

`make test-e2e` runs the browser journey (supply, collateral, borrow, repay, liquidation, oracle outage, API
down) against its own Anvil on port 8546. It uses Playwright's Chromium when installed
(`npx playwright install chromium`), else the pinned Playwright Docker image (for example on Ubuntu 20.04, which
Playwright no longer supports).
`make test-e2e-full` (needs `make up` for Postgres) runs the full-stack scenario instead: its own Anvil,
deployment, a fresh `vaultx_e2e` database, the real indexer, worker and API, the web app, and three browser
contexts with separate wallets (supplier, borrower, liquidator). It covers the roadmap's 10-step flow and the
failure cases; see `docs/testing/e2e-scenarios.md`. Logs are kept in `apps/web/e2e/.run/`.

Deployments are deterministic. A fresh Anvil always yields the same addresses, e.g. USDC
`0x5FbDB2315678afecb367f032d93F642f64180aa3`. No private key is stored in the repository: the script uses
`--unlocked --sender <anvil account #0>`.

## Sepolia deployment (testnet only)

Needs in `.env` (never committed): `SEPOLIA_RPC_URL`, `ETHERSCAN_API_KEY`, `DEPLOYER_ACCOUNT` (a Foundry
keystore: `cast wallet new ~/.foundry/keystores vaultx-deployer`), `DEPLOYER_ADDRESS` (its public address) and
`ORACLE_ADMIN` (the account that will own the mock price feeds). Fund the deployer from a Sepolia faucet.

```bash
make sepolia-check              # refuses unless the RPC is Sepolia (11155111); shows balance and gas price
make deploy-sepolia-dry         # simulates every transaction against Sepolia; no key, nothing sent
make deploy-sepolia             # asks for the keystore password, broadcasts, verifies on Etherscan
```

`deploy-sepolia` refuses to run with uncommitted changes (the manifest records the commit) or when
`contracts/deployments/11155111.json` already exists. It then completes the manifest from the broadcast record
(`contracts/script/finalize_manifest.py`): every transaction hash and status, the deployment block, each
contract's creation transaction, compiler settings, the source commit, and the verification status as
Etherscan reports it. If verification is still pending, `make sepolia-manifest` checks again later.

Demo on Sepolia (the four throwaway demo accounts, keys in `.env`; add `DRY=1` to any of these to simulate only):

```bash
make fund-demo-sepolia          # once: tops each demo account up to 0.005 Sepolia ETH (keystore password)
make refresh-prices-sepolia     # before every session: re-pushes current prices, feeds stale after 1 hour
make demo-sepolia STEP=open     # supplier supplies 20,000 USDC; borrower: 5 WETH collateral, borrows 7,000 USDC
make demo-sepolia STEP=crash    # WETH to $1,700: the borrower's health factor drops below 1
make demo-sepolia STEP=liquidate  # liquidator repays half the debt and seizes WETH with the bonus
make demo-sepolia STEP=restore  # WETH back to $2,000
make demo-sepolia STEP=unwind   # borrower repays and withdraws everything: the next run starts clean
```

Presenting it: [demo-script.md](demo-script.md). On a real network time cannot be fast-forwarded, so interest between steps is real-time (small).

Governance on Sepolia: ADMIN and RISK_MANAGER calls are scheduled and execute 24 hours later
(`GOVERNANCE_DELAY_SECONDS`); GUARDIAN pauses immediately; unpausing is an ADMIN call, so it waits too.
Contract creation costs about 7 times Anvil's gas on Sepolia (F-031); `deploy-sepolia-dry` shows the estimate.

### Web app and indexer on Sepolia

```bash
make up-sepolia                 # Postgres, API (:8001), indexer and worker for the Sepolia deployment
make logs-sepolia               # follow the indexer and worker
make web-sepolia                # dev server: http://localhost:5174 (history from the API on :8001)
make build-web-sepolia          # static build in apps/web/dist-sepolia
make preview-web-sepolia        # serve that build: http://localhost:4174
make down-sepolia               # stop the Sepolia stack (its database is kept)
```

- The Sepolia stack is a separate Compose project (`vaultx-sepolia`) with its own database volume, so it never
  mixes with local data. Its indexer reads the chain through `SEPOLIA_RPC_URL` on the server side, 10 blocks per
  `eth_getLogs` call and one poll per Sepolia block, which fits Alchemy's free tier (F-037).
- The browser reads the chain through `WEB_SEPOLIA_RPC_URL` (default: the public
  `https://ethereum-sepolia-rpc.publicnode.com`). That value is compiled into the bundle, so it must never be your
  private RPC URL; the targets refuse that, and the build fails if the private key appears in the output (F-038).
- In the browser: a wallet (e.g. MetaMask) on Sepolia with a little Sepolia ETH for gas. The "Get test …" buttons
  mint the mock tokens. Feeds count as stale an hour after the last price push (USDC: a day): run
  `make refresh-prices-sepolia` before showing the app, or the price-dependent actions are refused.
- Hosting the static build elsewhere: serve `dist-sepolia` and point `/api` at the API, or set `VITE_API_URL` at
  build time and allow that origin in the API with `VAULTX_API_CORS_ORIGINS`.

## Presenting from another machine

The checklist for running the Sepolia demo live from a machine other than the one that deployed it.

1. **Tools.** Foundry 1.10.1, uv with Python 3.12, Node 24, Docker with Compose v2 (see Prerequisites). On
   Windows, work inside WSL2 (Ubuntu): the Makefile needs bash.
2. **Code.** `git clone <repository>`, then `make bootstrap` (submodules, Python and web dependencies).
3. **Secrets, never through git, email or chat.** Copy them privately (a password manager or a USB stick) into
   a new `.env` (start from `cp .env.example .env`):
   - `SEPOLIA_RPC_URL`: your Sepolia RPC endpoint (it contains your provider key);
   - `DEPLOYER_ADDRESS`: the deployer's public address (not a secret; the demo commands check the network with it);
   - `ORACLE_KEY`, `SUPPLIER_KEY`, `BORROWER_KEY`, `LIQUIDATOR_KEY`: the four throwaway demo keys.
   The deployer keystore stays on the deploying machine; it is only needed to top up the demo accounts
   (`make fund-demo-sepolia`).
4. **Check.** `make presenter-check`: read-only; it checks the tools, that the `.env` values are set (it never
   prints them), that the RPC is Sepolia, free ports, each demo account's Sepolia ETH, the price feeds'
   freshness and ownership, and whether the borrower still has a position from an earlier run. It ends with
   READY or lists what to fix, with the command for it.
5. **Rehearse once**, a day ahead: the whole [demo script](demo-script.md) on that machine.
6. **On the day:** `make demo-sepolia STEP=unwind` if the check notes a leftover position, then
   `make refresh-prices-sepolia`, `make presenter-check` until it says READY, `make up-sepolia`,
   `make web-sepolia`. A browser wallet (e.g. MetaMask) on Sepolia is only needed to show wallet actions.

Afterwards, remove `.env` from that machine if it is not yours.

## Reset

```bash
make down       # stop containers, keep data
make reset      # stop containers and delete the local database volume
# restart Anvil to reset chain state. A new Anvil has different block hashes for the same chain id:
# the indexer stops with a deep-reorg error until the indexed data is reset (make reset && make up).
```

## Checks

`make lint`, `make slither`, `make ci` (lint, all tests, both E2E suites, differential fuzzing, Slither, gas;
needs `make up` and Docker or Playwright's Chromium). GitHub Actions runs the same steps
(`.github/workflows/ci.yml`), with actions pinned to commit SHAs, a read-only token, `pip-audit`, `npm audit`,
a Trivy container scan and gitleaks.

## Environment

`make` reads `.env` and exports it. The Postgres settings (`POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`,
`POSTGRES_PORT`) drive Compose, the test database URL and the indexer's database URL, so they always agree.
Postgres keeps the password it was first started with: after changing it, `make reset && make up` (this deletes
the local database, which only holds re-indexable data). Under `make`, tests that need Postgres fail if it is
unreachable instead of being skipped (`VAULTX_REQUIRE_DB=1`).

Testnet settings (`ORACLE_ADMIN`, `*_KEY` for the demo) are ignored on the local chain: local deployments and
the demo always use Anvil's accounts.

## Ports

Postgres uses **5433** on the host, so it does not clash with an existing local Postgres on 5432. Override it
with `POSTGRES_PORT` in `.env`.
