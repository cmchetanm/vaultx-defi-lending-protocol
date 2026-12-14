# VaultX requirements

VaultX is a testnet portfolio lending protocol. It is **not approved for real funds** and **has not been audited**.

## Functional requirements

| ID | Requirement | Source |
|---|---|---|
| FR-1 | Supply an allowlisted ERC-20 and receive interest-bearing supply shares. Only assets listed as borrowable can be supplied; an asset listed as collateral-only is refused with `NotBorrowable`. All three Sepolia assets are borrowable. | Scenario 1/2, roadmap §1 |
| FR-2 | Withdraw supplied assets up to available liquidity; no health check is needed because supply is not collateral | Scenario 1 |
| FR-3 | Deposit collateral (for self or on behalf of another account) | Scenario 3 |
| FR-4 | Withdraw collateral only if the account stays within its borrow limit afterwards | roadmap §5 |
| FR-5 | Borrow against the sum of LTV-weighted collateral across up to 8 listed assets | Scenario 3, D1 |
| FR-6 | Repay partially or fully (`type(uint256).max`), for self or on behalf of another account | roadmap §1 |
| FR-7 | Interest accrues on a utilization-based kink curve; reserves take a reserve factor | Scenario 6 |
| FR-8 | Permissionless liquidation of accounts with HF < 1, with close factor, bonus, dust full-close and collateral cap | Scenario 4/5 |
| FR-9 | Protocol fees: reserve factor and a liquidation protocol fee, swept to `ProtocolTreasury` | Scenario 6 |
| FR-10 | Oracle prices are validated (stale, ≤0, incomplete round, future timestamp, feed revert, sequencer) and fail closed | prompt §6 |
| FR-11 | Role-separated governance with execution delays; the guardian can pause but cannot unpause | prompt §7 |
| FR-12 | Supply, borrow and collateral caps per asset | roadmap §2 |
| FR-13 | Bad debt is flagged on-chain and can be covered from reserves | plan §1 |
| FR-14 | Reorg-aware indexer, FastAPI read API with freshness metadata, React UI showing tx hash and status | roadmap §7–8 |
| FR-15 | Local Anvil deployment, a Sepolia deployment, and verified source | roadmap §10 |

## Roles and permitted actions

| Role | Allowed | Compromise impact |
|---|---|---|
| Supplier | supply, withdraw | own funds only |
| Borrower | deposit/withdraw collateral, borrow, repay | own position only |
| Liquidator (anyone) | liquidate unhealthy accounts | bounded by close factor and bonus; cannot touch healthy accounts |
| RISK_MANAGER (24h delay on Sepolia) | LTV/LT/bonus/close factor/caps/reserve factor within validated bounds | can make positions liquidatable after the delay; the delay gives users time to exit |
| ADMIN (24h delay) | list assets, swap IRM/oracle feed, manage roles, unpause | the most powerful role; a malicious feed swap could drain the pool. Mitigated by the delay, a multisig and monitoring |
| GUARDIAN (no delay) | pause globally or per asset; pause liquidations | can freeze withdrawals until ADMIN unpauses; cannot move funds |
| TREASURER (no delay) | sweep reserves, cover bad debt, move treasury funds | can take protocol reserves; cannot touch user balances |
| ORACLE_ADMIN (testnet mocks only) | set mock prices | testnet only; on Sepolia this is the demo lever and is explicitly labelled |
| Observer | read views, API | none |

## Non-goals (MVP)

Flash loans, leverage loops, native ETH (WETH only), fee-on-transfer and rebasing tokens, arbitrary market
creation, upgradeable proxies, automatic bad-debt socialization, mainnet deployment, token-based governance voting.

## Supported token behaviour

Supported tokens are standard ERC-20s with 1–18 decimals. A token that returns `false` or returns nothing is
handled through SafeERC20. Fee-on-transfer tokens are **rejected** at runtime by a balance-delta check.
Rebasing tokens, ERC-777 hooks and tokens with blocklists are **unsupported** and must not be listed; this is
a listing-governance responsibility.

## Non-functional requirements

- Solidity 0.8.28, OpenZeppelin v5, pinned Foundry; non-upgradeable contracts.
- All loops are bounded (at most 8 assets).
- Contracts and the reference model must agree exactly on the shared vectors (`contracts/test/vectors`).
- On-chain state is authoritative. Off-chain data carries `chainId`, `blockNumber`, `indexedAt` and a `stale` flag.
- No secrets in the repository. `.env.example` holds placeholders only.
