# Gas and contract size

Measured locally on 2026-12-11 with Foundry v1.10.1, solc 0.8.28, optimizer 200 runs, `via_ir = false`.
Gas regressions are gated in CI by `forge snapshot --check` (`contracts/.gas-snapshot`, non-fuzz tests).

**These are Anvil figures.** On Sepolia, contract creation currently costs about 6.6 to 7 times as much gas
(LendingPool: 23.4M vs 3.27M), and LendingPool's creation exceeds the 2^24 per-transaction gas cap of
EIP-7825, which Sepolia does not enforce today (F-031). Call costs below are not affected the same way;
`make deploy-sepolia-dry` shows the current deployment estimate.

## Contract size (`forge build --sizes`)

| Contract | Runtime size (B) | Margin to 24,576 B (EIP-170) |
|---|---|---|
| LendingPool | 14,778 | 9,798 |
| VaultXGovernor | 10,499 | 14,077 |
| RiskManager | 8,952 | 15,624 |
| OracleAdapter | 3,600 | 20,976 |
| ProtocolTreasury | 1,676 | 22,900 |
| InterestRateModel | 1,594 | 22,982 |

## LendingPool gas per call (`forge test --gas-report`, unit and integration tests)

Excludes fuzz, invariant, replay and century-long accrual tests, whose inputs are not representative.
Max values include first-touch market initialisation and cold storage.

| Function | Min | Median | Max |
|---|---|---|---|
| supply | 37,493 | 217,505 | 278,243 |
| withdraw | 40,315 | 106,507 | 109,452 |
| depositCollateral | 37,755 | 122,616 | 124,909 |
| withdrawCollateral | 40,201 | 145,007 | 251,502 |
| borrow | 40,250 | 238,346 | 291,030 |
| repay | 37,923 | 92,179 | 179,573 |
| liquidate | 38,438 | 189,628 | 378,029 |
| sweepReserves | 36,080 | 108,726 | 146,784 |
| coverBadDebt | 36,359 | 85,552 | 139,672 |
| accrue | 37,336 | 94,937 | 103,962 |

M7 note: the `Liquidation` event gained a `debtShares` word (F-019). Measured from the `.gas-snapshot` diff,
every liquidation path costs 283 gas more (one extra 32-byte log data word); the table above predates it.

Minimums are early reverts. Health checks loop over at most 8 listed assets and price only those an account
uses, so the worst case grows linearly with the number of assets an account touches (T13).
