// Integer helpers mirroring contracts/src/libraries/MathLib.sol. All protocol math in the UI is bigint:
// floats never touch token amounts, prices or health.

export const WAD = 10n ** 18n;
export const RAY = 10n ** 27n;
export const BPS = 10_000n;
export const SECONDS_PER_YEAR = 365n * 24n * 3600n;
export const MAX_UINT256 = 2n ** 256n - 1n;

export function mulDivDown(a: bigint, b: bigint, d: bigint): bigint {
  if (d === 0n) throw new RangeError("division by zero");
  return (a * b) / d;
}

export function mulDivUp(a: bigint, b: bigint, d: bigint): bigint {
  if (d === 0n) throw new RangeError("division by zero");
  const p = a * b;
  return p === 0n ? 0n : (p - 1n) / d + 1n;
}

export const min = (a: bigint, b: bigint): bigint => (a < b ? a : b);
export const max = (a: bigint, b: bigint): bigint => (a > b ? a : b);

/** SharesLib.toSupplyAssetsDown */
export const supplyAssetsDown = (shares: bigint, supplyIndex: bigint): bigint =>
  mulDivDown(shares, supplyIndex, RAY);

/** SharesLib.toDebtAssetsUp */
export const debtAssetsUp = (shares: bigint, borrowIndex: bigint): bigint =>
  mulDivUp(shares, borrowIndex, RAY);

/** InterestRateModel.utilization: debt / (cash + debt), RAY. */
export const utilization = (cash: bigint, debt: bigint): bigint =>
  debt === 0n ? 0n : mulDivDown(debt, RAY, cash + debt);

/** Simple (non-compounded) annual rate in basis points from a per-second RAY rate. */
export const aprBps = (ratePerSecondRay: bigint): bigint =>
  (ratePerSecondRay * SECONDS_PER_YEAR * BPS) / RAY;
