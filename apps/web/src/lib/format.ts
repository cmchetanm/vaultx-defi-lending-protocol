import { MAX_UINT256, WAD } from "./math";

/** Group the integer part with thin commas: 1234567 -> "1,234,567". */
function group(int: string): string {
  return int.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
}

/**
 * Fixed-point bigint to text, TRUNCATED (never rounded up) to `maxFraction` digits, so a displayed balance
 * is never more than what exists. Trailing zeros are dropped.
 */
export function formatUnits(value: bigint, decimals: number, maxFraction = 4): string {
  const neg = value < 0n;
  const abs = neg ? -value : value;
  const base = 10n ** BigInt(decimals);
  const int = abs / base;
  let frac = (abs % base).toString().padStart(decimals, "0").slice(0, Math.min(maxFraction, decimals));
  frac = frac.replace(/0+$/, "");
  const body = group(int.toString()) + (frac ? `.${frac}` : "");
  if (neg && body !== "0") return `-${body}`;
  return body;
}

/** Like formatUnits, but a non-zero amount that truncates to zero shows as "<0.0001" instead of "0". */
export function formatAmount(value: bigint, decimals: number, maxFraction = 4): string {
  const s = formatUnits(value, decimals, maxFraction);
  if (s === "0" && value > 0n) return `<${(1 / 10 ** Math.min(maxFraction, decimals)).toFixed(Math.min(maxFraction, decimals))}`;
  return s;
}

/** Caps are uint128; the maximum means "no cap" (Deploy.s.sol lists assets that way). */
export const NO_CAP = (1n << 128n) - 1n;

export function formatCap(cap: bigint, decimals: number): string {
  return cap >= NO_CAP ? "no cap" : formatAmount(cap, decimals, 0);
}

/** WAD USD value -> "$1,234.56" (truncated to cents). */
export function formatUsd(wad: bigint): string {
  return `$${formatUnits(wad, 18, 2)}`;
}

/** Health factor (WAD). No debt (max uint) shows as infinity. */
export function formatHealth(hf: bigint): string {
  if (hf === MAX_UINT256) return "∞";
  if (hf >= 1000n * WAD) return ">1,000";
  const [int, frac = ""] = formatUnits(hf, 18, 2).split(".");
  return `${int}.${frac.padEnd(2, "0")}`;
}

/** Basis points -> percent text: 7500 -> "75%", 499 -> "4.99%". */
export function formatBps(bps: bigint | number): string {
  return `${formatUnits(BigInt(bps), 2, 2)}%`;
}

export function shortAddress(a: string): string {
  return a.length > 12 ? `${a.slice(0, 6)}…${a.slice(-4)}` : a;
}

export type Parsed = { ok: true; value: bigint } | { ok: false; error: string };

/**
 * Parse a user-typed decimal amount into token units. Strict: rejects signs, exponents, separators and more
 * fraction digits than the token has (rather than silently rounding, as viem's parseUnits does).
 */
export function parseAmount(input: string, decimals: number): Parsed {
  const s = input.trim();
  if (s === "") return { ok: false, error: "Enter an amount" };
  const m = /^(\d*)(?:\.(\d*))?$/.exec(s);
  if (!m || (m[1] === "" && (m[2] ?? "") === "")) return { ok: false, error: "Not a number" };
  const int = m[1] || "0";
  const frac = m[2] ?? "";
  if (frac.length > decimals) return { ok: false, error: `At most ${decimals} decimal places` };
  const value = BigInt(int) * 10n ** BigInt(decimals) + BigInt(frac.padEnd(decimals, "0") || "0");
  if (value === 0n) return { ok: false, error: "Amount must be greater than zero" };
  if (value > MAX_UINT256 - 1n) return { ok: false, error: "Amount too large" };
  return { ok: true, value };
}
