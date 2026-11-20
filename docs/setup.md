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
cp .env.example .env            # optional; the defaults work locally
make bootstrap                  # submodules, uv envs, npm ci
make build
make up                         # Postgres on 127.0.0.1:5433, migrations, API on 127.0.0.1:8000
make test                       # model, contracts, API (uses the compose DB), web
```

## Local chain

```bash
make anvil                      # terminal 1: deterministic chain (id 31337, default test mnemonic)
make deploy-local               # terminal 2: mock USDC/WBTC/WETH and price feeds
cat contracts/deployments/31337-mocks.json
```
Deployments are deterministic. A fresh Anvil always yields the same addresses, e.g. USDC
`0x5FbDB2315678afecb367f032d93F642f64180aa3`. No private key is stored in the repository: the script uses
`--unlocked --sender <anvil account #0>`.

## Reset

```bash
make down       # stop containers, keep data
make reset      # stop containers and delete the local database volume
# restart Anvil to reset chain state
```

## Checks

`make lint`, `make slither`, `make ci` (lint + all tests + slither). GitHub Actions runs the same steps
(`.github/workflows/ci.yml`), with actions pinned to commit SHAs, a read-only token, `pip-audit`, `npm audit`,
a Trivy container scan and gitleaks.

## Ports

Postgres uses **5433** on the host, so it does not clash with an existing local Postgres on 5432. Override it
with `POSTGRES_PORT` in `.env`.
