// @vitest-environment node
import { readFileSync } from "node:fs";
import { encodeErrorResult, ContractFunctionRevertedError, UserRejectedRequestError } from "viem";
import { describe, expect, test } from "vitest";
import { protocolErrors } from "./abi";
import { describeError, knownErrorNames } from "./errors";
import { formatAmount, formatBps, formatCap, formatHealth, formatUnits, formatUsd, NO_CAP, parseAmount } from "./format";
import { computeHealth, maxBorrow, previewAction, valueUp, type AssetPosition } from "./health";
import { MAX_UINT256, RAY, WAD, aprBps, debtAssetsUp, mulDivUp, supplyAssetsDown, utilization } from "./math";
import { idle, txReducer, type TxState } from "./tx";

const HASH_A = `0x${"aa".repeat(32)}` as const;
const HASH_B = `0x${"bb".repeat(32)}` as const;

describe("math", () => {
  test("rounding directions match SharesLib", () => {
    expect(mulDivUp(0n, 5n, 3n)).toBe(0n);
    expect(mulDivUp(10n, 1n, 3n)).toBe(4n);
    expect(supplyAssetsDown(3n, RAY + 1n)).toBe(3n); // rounds down
    expect(debtAssetsUp(3n, RAY + 1n)).toBe(4n); // rounds up
    expect(utilization(0n, 0n)).toBe(0n);
    expect(utilization(1n, 1n)).toBe(RAY / 2n);
  });
  test("APR from a per-second rate", () => {
    expect(aprBps(1_585_489_599_188_229_325n)).toBe(499n);
  });
});

describe("format", () => {
  test("truncates, never rounds up", () => {
    expect(formatUnits(1_999_999n, 6, 2)).toBe("1.99");
    expect(formatUnits(1_234_567_890_000_000_000_000n, 18)).toBe("1,234.5678");
    expect(formatUnits(5n * 10n ** 18n, 18)).toBe("5");
    expect(formatUnits(-1_500_000n, 6)).toBe("-1.5");
    expect(formatAmount(1n, 18)).toBe("<0.0001");
    expect(formatAmount(0n, 18)).toBe("0");
    expect(formatCap(NO_CAP, 6)).toBe("no cap");
    expect(formatCap(5_000_000n * 10n ** 6n, 6)).toBe("5,000,000");
  });
  test("usd, bps and health", () => {
    expect(formatUsd(15_000_000_001n * 10n ** 12n)).toBe("$15,000");
    expect(formatUsd(1_999n * 10n ** 16n)).toBe("$19.99");
    expect(formatBps(7500n)).toBe("75%");
    expect(formatBps(499)).toBe("4.99%");
    expect(formatHealth(MAX_UINT256)).toBe("∞");
    expect(formatHealth(1_066_666_666_595_555_555n)).toBe("1.06");
    expect(formatHealth(WAD)).toBe("1.00");
    expect(formatHealth(999_999_999_999_999_999n)).toBe("0.99"); // never shows 1.00 when liquidatable
  });
  test("parseAmount is strict", () => {
    expect(parseAmount("1.5", 6)).toEqual({ ok: true, value: 1_500_000n });
    expect(parseAmount(".5", 6)).toEqual({ ok: true, value: 500_000n });
    expect(parseAmount("2.", 6)).toEqual({ ok: true, value: 2_000_000n });
    expect(parseAmount("0.0000001", 6).ok).toBe(false);
    for (const bad of ["", " ", ".", "-1", "1e6", "1,000", "0x10", "abc", "0", "0.000"]) {
      expect(parseAmount(bad, 18).ok, bad).toBe(false);
    }
    expect(parseAmount("1".repeat(80), 18)).toEqual({ ok: false, error: "Amount too large" });
  });
});

describe("health mirrors HealthLib (contracts/test/vectors/health.json)", () => {
  type Vec = {
    positions: { collateral: string; debt: string; price: string; decimals: string; ltvBps: string; ltBps: string }[];
    expCollateralValue: string;
    expBorrowLimit: string;
    expLiqAdjusted: string;
    expDebtValue: string;
    expHealthFactor: string;
  };
  const vectors = JSON.parse(readFileSync(new URL("../../../../contracts/test/vectors/health.json", import.meta.url), "utf8")) as { cases: Vec[] };

  test("all 60 vectors", () => {
    expect(vectors.cases.length).toBe(60);
    for (const [i, c] of vectors.cases.entries()) {
      const positions: AssetPosition[] = c.positions.map((p, j) => ({
        asset: `a${j}`,
        decimals: Number(p.decimals),
        ltvBps: BigInt(p.ltvBps),
        ltBps: BigInt(p.ltBps),
        priceWad: BigInt(p.price),
        collateral: BigInt(p.collateral),
        debt: BigInt(p.debt),
      }));
      const r = computeHealth(positions);
      expect(r.ok, `case ${i}`).toBe(true);
      if (!r.ok) continue;
      expect(r.health.collateralValue, `case ${i}`).toBe(BigInt(c.expCollateralValue));
      expect(r.health.borrowLimit, `case ${i}`).toBe(BigInt(c.expBorrowLimit));
      expect(r.health.liqAdjustedCollateral, `case ${i}`).toBe(BigInt(c.expLiqAdjusted));
      expect(r.health.debtValue, `case ${i}`).toBe(BigInt(c.expDebtValue));
      expect(r.healthFactor, `case ${i}`).toBe(BigInt(c.expHealthFactor));
    }
  });
});

describe("preview", () => {
  const usdc = (debt: bigint): AssetPosition => ({
    asset: "USDC", decimals: 6, ltvBps: 8000n, ltBps: 8500n, priceWad: WAD, collateral: 0n, debt,
  });
  const weth = (collateral: bigint, price = 2_000n * WAD): AssetPosition => ({
    asset: "WETH", decimals: 18, ltvBps: 7500n, ltBps: 8000n, priceWad: price, collateral, debt: 0n,
  });
  const book = [weth(10n * WAD), usdc(10_000n * 10n ** 6n)];

  test("borrow lowers health; repay raises it; supply does not change it", () => {
    const b = previewAction(book, { kind: "borrow", asset: "USDC", amount: 1_000n * 10n ** 6n });
    const r = previewAction(book, { kind: "repay", asset: "USDC", amount: 1_000n * 10n ** 6n });
    expect(b.kind === "ok" && r.kind === "ok").toBe(true);
    if (b.kind !== "ok" || r.kind !== "ok") return;
    expect(b.before).toBe(16_000n * WAD * WAD / (10_000n * WAD)); // 1.6
    expect(b.after < b.before && r.after > r.before).toBe(true);
    expect(previewAction(book, { kind: "supply", asset: "USDC", amount: 1n }).kind).toBe("unchanged");
  });

  test("over-limit borrow and collateral withdrawal are flagged before sending", () => {
    const limit = maxBorrow(book, "USDC"); // 15,000 limit - 10,000 debt
    expect(limit).toBe(5_000n * 10n ** 6n);
    const atLimit = previewAction(book, { kind: "borrow", asset: "USDC", amount: limit });
    const over = previewAction(book, { kind: "borrow", asset: "USDC", amount: limit + 1n });
    expect(atLimit.kind === "ok" && !atLimit.exceedsBorrowLimit).toBe(true);
    expect(over.kind === "ok" && over.exceedsBorrowLimit).toBe(true);
    const out = previewAction(book, { kind: "withdrawCollateral", asset: "WETH", amount: 35n * WAD / 10n }); // $13,000 left
    expect(out.kind === "ok" && out.exceedsBorrowLimit && !out.liquidatable).toBe(true);
    // repaying more than owed is clamped like the contract's max repay
    const all = previewAction(book, { kind: "repay", asset: "USDC", amount: MAX_UINT256 });
    expect(all.kind === "ok" && all.after === MAX_UINT256).toBe(true);
  });

  test("maxBorrow is the largest amount whose rounded-up value fits (odd price)", () => {
    const price = 999_999_999_999_999_999n;
    const odd: AssetPosition = { ...usdc(0n), priceWad: price };
    const pos = [weth(10n * WAD), odd];
    const m = maxBorrow(pos, "USDC");
    const h = computeHealth(pos);
    if (!h.ok) throw new Error("unexpected");
    expect(valueUp(m, price, 6) <= h.health.borrowLimit).toBe(true);
    expect(valueUp(m + 1n, price, 6) > h.health.borrowLimit).toBe(true);
  });

  test("a missing price is reported, never guessed", () => {
    const p = previewAction([weth(1n, 0n), { ...usdc(5n), priceWad: null }], { kind: "repay", asset: "USDC", amount: 1n });
    expect(p).toEqual({ kind: "missingPrice", assets: ["USDC"] });
  });
});

describe("transaction state machine", () => {
  const run = (...evs: Parameters<typeof txReducer>[1][]): TxState => evs.reduce(txReducer, idle);

  test("happy path", () => {
    const s = run({ type: "start", label: "Supply" }, { type: "simulated" }, { type: "submitted", hash: HASH_A },
      { type: "mined", hash: HASH_A, success: true, blockNumber: 7n });
    expect(s).toEqual({ status: "confirmed", label: "Supply", hash: HASH_A, blockNumber: 7n });
  });
  test("simulation failure sends nothing; wallet rejection; on-chain revert", () => {
    expect(run({ type: "start", label: "x" }, { type: "error", message: "m" })).toMatchObject({ status: "failed", stage: "simulation" });
    expect(run({ type: "start", label: "x" }, { type: "simulated" }, { type: "rejected" }).status).toBe("rejected");
    expect(run({ type: "start", label: "x" }, { type: "simulated" }, { type: "submitted", hash: HASH_A },
      { type: "mined", hash: HASH_A, success: false, blockNumber: 1n })).toMatchObject({ status: "failed", stage: "reverted", hash: HASH_A });
  });
  test("replacement: repriced keeps the outcome, replaced/cancelled is surfaced with both hashes", () => {
    const pending = run({ type: "start", label: "x" }, { type: "simulated" }, { type: "submitted", hash: HASH_A });
    expect(txReducer(pending, { type: "replacement", oldHash: HASH_A, newHash: HASH_B, reason: "repriced", success: true, blockNumber: 2n }))
      .toEqual({ status: "confirmed", label: "x", hash: HASH_B, blockNumber: 2n, repricedFrom: HASH_A });
    expect(txReducer(pending, { type: "replacement", oldHash: HASH_A, newHash: HASH_B, reason: "cancelled", success: true, blockNumber: 2n }))
      .toEqual({ status: "replaced", label: "x", hash: HASH_B, replacedHash: HASH_A, reason: "cancelled" });
  });
  test("an in-flight transaction is never forgotten or overwritten; stale events are ignored", () => {
    const pending = run({ type: "start", label: "x" }, { type: "simulated" }, { type: "submitted", hash: HASH_A });
    expect(txReducer(pending, { type: "reset" })).toBe(pending);
    expect(txReducer(pending, { type: "start", label: "y" })).toBe(pending);
    expect(txReducer(pending, { type: "mined", hash: HASH_B, success: true, blockNumber: 1n })).toBe(pending);
    expect(txReducer(pending, { type: "error", message: "timeout" })).toMatchObject({ status: "failed", stage: "rpc", hash: HASH_A });
  });
});

describe("errors", () => {
  test("every explained error exists in a protocol ABI", () => {
    const names = new Set(protocolErrors.map((e) => e.name));
    for (const n of knownErrorNames()) expect(names.has(n), n).toBe(true);
  });
  test("decodes a bubbled-up oracle error and a wallet rejection", () => {
    const data = encodeErrorResult({
      abi: protocolErrors,
      errorName: "StalePrice",
      args: ["0x0000000000000000000000000000000000000001", 5n],
    });
    const err = new ContractFunctionRevertedError({ abi: protocolErrors, data, functionName: "borrow" });
    expect(describeError(err)).toMatchObject({ kind: "revert", name: "StalePrice" });
    expect(describeError(new UserRejectedRequestError(new Error("no")))).toEqual({ kind: "rejected" });
    expect(describeError("boom")).toEqual({ kind: "other", message: "boom" });
  });
});
