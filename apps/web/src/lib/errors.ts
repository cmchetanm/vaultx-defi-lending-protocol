import { BaseError, ContractFunctionRevertedError, UserRejectedRequestError } from "viem";

// Plain-language explanations for the protocol's custom errors. Unknown errors fall back to their name.
const MESSAGES: Record<string, string> = {
  InsufficientCollateralValue: "Your debt would exceed your borrow limit.",
  InsufficientCollateral: "You do not have that much collateral deposited.",
  InsufficientBalance: "You do not have that much supplied.",
  InsufficientLiquidity: "The market does not have enough available liquidity right now.",
  BorrowCapExceeded: "This borrow would exceed the market's borrow cap.",
  SupplyCapExceeded: "This deposit would exceed the market's supply cap.",
  CollateralCapExceeded: "This deposit would exceed the market's collateral cap.",
  SupplyPaused: "Supplying this asset is paused by the guardian.",
  BorrowPaused: "Borrowing this asset is paused by the guardian.",
  ProtocolPaused: "The protocol is paused. Repaying and adding collateral remain available.",
  LiquidationPaused: "Liquidations are paused (oracle emergency).",
  NotBorrowable: "This asset cannot be borrowed.",
  NotCollateral: "This asset is not accepted as new collateral.",
  StalePrice: "A price feed is stale. Actions that need prices are blocked until it updates.",
  InvalidPrice: "A price feed reported an invalid price. Actions that need prices are blocked.",
  OracleUnavailable: "A price feed is unavailable. Actions that need prices are blocked.",
  FuturePrice: "A price feed reported a timestamp in the future.",
  IncompleteRound: "A price feed round is incomplete.",
  SequencerDown: "The L2 sequencer is down.",
  SequencerGracePeriod: "The L2 sequencer recently restarted; prices are not trusted yet.",
  PositionHealthy: "This account is healthy (health factor at or above 1) and cannot be liquidated.",
  NoDebt: "This account has no debt in that asset.",
  NoCollateral: "This account has no collateral in that asset.",
  ZeroAmount: "Amount must be greater than zero.",
  ZeroShares: "Amount is too small (rounds to zero shares).",
  ZeroSeize: "Repay amount is too small to seize any collateral.",
  TooManyAssets: "The account already uses the maximum number of assets.",
  FeeOnTransferNotSupported: "Fee-on-transfer tokens are not supported.",
  MintCapExceeded: "Faucet limit: mint a smaller amount per transaction.",
  ERC20InsufficientAllowance: "Token allowance too low. Approve first.",
  ERC20InsufficientBalance: "Your wallet balance is too low.",
};

export type Described = { kind: "rejected" } | { kind: "revert"; name: string; message: string } | { kind: "other"; message: string };

export function describeError(err: unknown): Described {
  if (err instanceof BaseError) {
    if (err.walk((e) => e instanceof UserRejectedRequestError)) return { kind: "rejected" };
    const revert = err.walk((e) => e instanceof ContractFunctionRevertedError);
    if (revert instanceof ContractFunctionRevertedError) {
      const name = revert.data?.errorName ?? revert.reason ?? "unknown";
      return { kind: "revert", name, message: MESSAGES[name] ?? `The contract rejected this (${name}).` };
    }
    return { kind: "other", message: err.shortMessage };
  }
  return { kind: "other", message: err instanceof Error ? err.message : String(err) };
}

export const knownErrorNames = (): string[] => Object.keys(MESSAGES);
