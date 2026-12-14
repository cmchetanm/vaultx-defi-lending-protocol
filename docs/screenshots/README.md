# Screenshots

Taken on 2026-12-14 from the built Sepolia web app (`make build-web-sepolia`, `make preview-web-sepolia`)
against the live deployment, around block 12331116, after the scripted demo ([../demo-sepolia-run.md](../demo-sepolia-run.md)).
No wallet was connected, so pages that need one (Position, Activity, the action panels) are not shown; the
local browser suites exercise those (`make test-e2e`, `make test-e2e-full`).

| File | Shows |
|---|---|
| [sepolia-markets.png](sepolia-markets.png) | markets read from the chain: prices, 20,000 USDC supplied, 3,500 borrowed after the liquidation |
| [sepolia-liquidations.png](sepolia-liquidations.png) | the demo borrower's health factor (1.29, read on-chain) and the indexed liquidation with its explorer link |
| [sepolia-protocol.png](sepolia-protocol.png) | contracts, risk parameters, and the indexer at lag 0 with a reconciliation that matches the chain |
