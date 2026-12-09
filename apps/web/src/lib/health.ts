// Mirror of contracts/src/libraries/HealthLib.sol, used for the post-action preview. Verified against the
// same 60 vectors as the Solidity library (health.test.ts). The preview is an ESTIMATE: the chain re-checks
// every action, and prices or interest can move before the transaction is mined.

import { BPS, MAX_UINT256, WAD, max, min, mulDivDown, mulDivUp } from "./math";

export interface AssetPosition {
  asset: string;
  decimals: number;
  ltvBps: bigint;
  ltBps: bigint;
  /** null when the oracle rejects the feed (stale, invalid): the contract would revert. */
  priceWad: bigint | null;
  collateral: bigint;
  /** debt in token units (debtBalanceOf: shares at the current index, rounded up) */
  debt: bigint;
}

export interface AccountHealth {
  collateralValue: bigint;
  borrowLimit: bigint;
  liqAdjustedCollateral: bigint;
  debtValue: bigint;
}

export type HealthResult =
  | { ok: true; health: AccountHealth; healthFactor: bigint }
  | { ok: false; missingPrice: string[] };

export function valueDown(amount: bigint, priceWad: bigint, decimals: number): bigint {
  return mulDivDown(amount, priceWad, 10n ** BigInt(decimals));
}

export function valueUp(amount: bigint, priceWad: bigint, decimals: number): bigint {
  return mulDivUp(amount, priceWad, 10n ** BigInt(decimals));
}

export function healthFactor(h: AccountHealth): bigint {
  return h.debtValue === 0n ? MAX_UINT256 : mulDivDown(h.liqAdjustedCollateral, WAD, h.debtValue);
}

/** HealthLib.add over every asset the account uses. Unused assets are never priced (as on-chain). */
export function computeHealth(positions: readonly AssetPosition[]): HealthResult {
  const h: AccountHealth = { collateralValue: 0n, borrowLimit: 0n, liqAdjustedCollateral: 0n, debtValue: 0n };
  const missing: string[] = [];
  for (const p of positions) {
    if (p.collateral === 0n && p.debt === 0n) continue;
    if (p.priceWad === null) {
      missing.push(p.asset);
      continue;
    }
    if (p.collateral !== 0n) {
      const cv = valueDown(p.collateral, p.priceWad, p.decimals);
      h.collateralValue += cv;
      h.borrowLimit += mulDivDown(cv, p.ltvBps, BPS);
      h.liqAdjustedCollateral += mulDivDown(cv, p.ltBps, BPS);
    }
    if (p.debt !== 0n) h.debtValue += valueUp(p.debt, p.priceWad, p.decimals);
  }
  if (missing.length) return { ok: false, missingPrice: missing };
  return { ok: true, health: h, healthFactor: healthFactor(h) };
}

export type Action =
  | { kind: "depositCollateral" | "withdrawCollateral" | "borrow" | "repay"; asset: string; amount: bigint }
  | { kind: "supply" | "withdraw"; asset: string; amount: bigint };

/** Positions after `action`, assuming it succeeds. Supply-side actions do not affect health (collateral is
 *  separate from supply, ADR-0005). Amounts are clamped like the contract does for "max" withdrawals/repays. */
export function applyAction(positions: readonly AssetPosition[], action: Action): AssetPosition[] {
  return positions.map((p) => {
    if (p.asset.toLowerCase() !== action.asset.toLowerCase()) return p;
    switch (action.kind) {
      case "depositCollateral":
        return { ...p, collateral: p.collateral + action.amount };
      case "withdrawCollateral":
        return { ...p, collateral: max(0n, p.collateral - action.amount) };
      case "borrow":
        return { ...p, debt: p.debt + action.amount };
      case "repay":
        return { ...p, debt: p.debt - min(p.debt, action.amount) };
      default:
        return p;
    }
  });
}

export type Preview =
  | { kind: "unchanged" }
  | { kind: "missingPrice"; assets: string[] }
  | {
      kind: "ok";
      before: bigint;
      after: bigint;
      afterHealth: AccountHealth;
      /** the contract would reject it: debt above the borrow limit after a borrow or collateral withdrawal */
      exceedsBorrowLimit: boolean;
      /** at or below 1.0: the account would be liquidatable */
      liquidatable: boolean;
    };

export function previewAction(positions: readonly AssetPosition[], action: Action): Preview {
  if (action.kind === "supply" || action.kind === "withdraw") return { kind: "unchanged" };
  const after = applyAction(positions, action);
  const b = computeHealth(positions);
  const a = computeHealth(after);
  if (!a.ok) return { kind: "missingPrice", assets: a.missingPrice };
  if (!b.ok) return { kind: "missingPrice", assets: b.missingPrice };
  const risky = action.kind === "borrow" || action.kind === "withdrawCollateral";
  return {
    kind: "ok",
    before: b.healthFactor,
    after: a.healthFactor,
    afterHealth: a.health,
    exceedsBorrowLimit: risky && a.health.debtValue > a.health.borrowLimit,
    liquidatable: a.health.liqAdjustedCollateral < a.health.debtValue,
  };
}

/** Largest borrow of `asset` that keeps debt within the borrow limit (rounded down; the liquidity and borrow
 *  cap are applied separately). */
export function maxBorrow(positions: readonly AssetPosition[], asset: string): bigint {
  const h = computeHealth(positions);
  const p = positions.find((x) => x.asset.toLowerCase() === asset.toLowerCase());
  if (!h.ok || !p || p.priceWad === null || p.priceWad === 0n) return 0n;
  const room = h.health.borrowLimit - h.health.debtValue;
  if (room <= 0n) return 0n;
  // value of `amount` is rounded up on-chain, so the largest amount whose rounded-up value fits is
  // floor(room * 10^d / price)
  return mulDivDown(room, 10n ** BigInt(p.decimals), p.priceWad);
}
