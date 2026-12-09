import { useState } from "react";
import type { Address } from "viem";
import { HealthValue, Notice, TxStatus } from "../components/common";
import { useWriter } from "../components/Header";
import { useApp } from "../context";
import { toPositions, type AccountState, type MarketView, type ProtocolState } from "../hooks/useProtocol";
import { useTx, type WriteRequest } from "../hooks/useTx";
import { erc20Abi, poolWithErrors, tokenWithErrors } from "../lib/abi";
import { formatAmount, formatUsd, parseAmount } from "../lib/format";
import { maxBorrow, previewAction, type Action, type AssetPosition } from "../lib/health";
import { BPS, MAX_UINT256, min } from "../lib/math";

export const KINDS = [
  ["supply", "Supply"],
  ["withdraw", "Withdraw"],
  ["depositCollateral", "Deposit collateral"],
  ["withdrawCollateral", "Withdraw collateral"],
  ["borrow", "Borrow"],
  ["repay", "Repay"],
] as const;
export type Kind = (typeof KINDS)[number][0];

const NEEDS_APPROVAL: ReadonlySet<Kind> = new Set(["supply", "depositCollateral", "repay"]);
/** Max borrow / collateral withdrawal leaves this much headroom for interest accrued before mining. */
const HEADROOM_BPS = 10n; // 0.1%
/** A full repay pulls the debt as of the mining block, which keeps growing. Approve debt + 0.05%; treat an
 *  allowance of at least debt + 0.01% as enough (hours of accrual at normal rates). Using one margin for both
 *  would ask for a new approval every block, since the debt grows past the approved amount. */
const REPAY_APPROVE_MARGIN_BPS = 5n; // 0.05%
const REPAY_SUFFICIENT_MARGIN_BPS = 1n; // 0.01%

const FAUCET_UNITS: Record<string, bigint> = { USDC: 10_000n, WETH: 10n, WBTC: 1n };

/** Largest amount in [0, upper] whose post-action account stays within the borrow limit (binary search). */
export function safeMax(positions: readonly AssetPosition[], kind: "borrow" | "withdrawCollateral", asset: string, upper: bigint): bigint {
  const ok = (x: bigint) => {
    const p = previewAction(positions, { kind, asset, amount: x });
    return p.kind === "ok" && !p.exceedsBorrowLimit;
  };
  if (upper <= 0n || !ok(0n)) return 0n;
  if (ok(upper)) return upper;
  let lo = 0n;
  let hi = upper;
  while (hi - lo > 1n) {
    const mid = (lo + hi) / 2n;
    if (ok(mid)) lo = mid;
    else hi = mid;
  }
  return lo;
}

const withHeadroom = (x: bigint) => (x * (BPS - HEADROOM_BPS)) / BPS;

interface Props {
  market: MarketView;
  protocol: ProtocolState;
  account: AccountState | undefined;
  initialKind?: Kind;
}

export function ActionPanel({ market, protocol, account, initialKind = "supply" }: Props) {
  const { deployment } = useApp();
  const writer = useWriter();
  const tx = useTx();
  const [kind, setKind] = useState<Kind>(initialKind);
  const [input, setInput] = useState("");
  const [isMax, setIsMax] = useState(false);

  const a = account?.assets.find((x) => x.token === market.token);
  const positions = account ? toPositions(protocol, account) : [];
  const anyDebt = account?.assets.some((x) => x.debt > 0n) ?? false;
  const sym = market.symbol;
  const dec = market.decimals;

  // --- limits per action -------------------------------------------------------------------------------
  const wallet = a?.wallet ?? 0n;
  let maxAmount = 0n; // what "Max" fills in
  let maxIsSentinel = false; // "Max" sends type(uint256).max: the contract computes the exact amount
  let limitNote = "";
  switch (kind) {
    case "supply":
    case "depositCollateral":
      maxAmount = wallet;
      limitNote = `Wallet: ${formatAmount(wallet, dec)} ${sym}`;
      break;
    case "withdraw":
      maxAmount = min(a?.supplied ?? 0n, market.cash);
      maxIsSentinel = (a?.supplied ?? 0n) <= market.cash && (a?.supplied ?? 0n) > 0n;
      limitNote = `Supplied: ${formatAmount(a?.supplied ?? 0n, dec)} ${sym}`;
      break;
    case "withdrawCollateral":
      if (!anyDebt) {
        maxAmount = a?.collateral ?? 0n;
        maxIsSentinel = maxAmount > 0n;
      } else {
        maxAmount = withHeadroom(safeMax(positions, "withdrawCollateral", market.token, a?.collateral ?? 0n));
      }
      limitNote = `Collateral: ${formatAmount(a?.collateral ?? 0n, dec)} ${sym}`;
      break;
    case "borrow": {
      const capRoom = market.config.borrowCap > market.totalDebtAssets ? market.config.borrowCap - market.totalDebtAssets : 0n;
      maxAmount = min(min(withHeadroom(maxBorrow(positions, market.token)), market.cash), capRoom);
      limitNote = `Available liquidity: ${formatAmount(market.cash, dec)} ${sym}`;
      break;
    }
    case "repay":
      maxIsSentinel = (a?.debt ?? 0n) > 0n && wallet >= (a?.debt ?? 0n);
      maxAmount = maxIsSentinel ? (a?.debt ?? 0n) : wallet;
      limitNote = `Debt: ${formatAmount(a?.debt ?? 0n, dec)} ${sym} · wallet ${formatAmount(wallet, dec)}`;
      break;
  }

  const parsed = isMax ? ({ ok: true, value: maxAmount } as const) : parseAmount(input, dec);
  const amount = parsed.ok ? parsed.value : 0n;
  const sendAmount = isMax && maxIsSentinel ? MAX_UINT256 : amount;

  // --- validation (each mirrors a contract revert, explained before signing) -----------------------------
  const problems: string[] = [];
  if (!parsed.ok && input !== "") problems.push(parsed.error);
  if (parsed.ok && amount > 0n) {
    if ((kind === "supply" || kind === "depositCollateral") && amount > wallet) problems.push("Amount exceeds your wallet balance.");
    if (kind === "withdraw" && amount > (a?.supplied ?? 0n)) problems.push("Amount exceeds what you supplied.");
    if (kind === "withdraw" && amount > market.cash) problems.push("Not enough liquidity in the market right now.");
    if (kind === "withdrawCollateral" && amount > (a?.collateral ?? 0n)) problems.push("Amount exceeds your collateral.");
    if (kind === "borrow" && amount > market.cash) problems.push("Not enough liquidity in the market.");
    if (kind === "repay" && !isMax && amount > wallet) problems.push("Amount exceeds your wallet balance.");
    if (kind === "repay" && (a?.debt ?? 0n) === 0n) problems.push("You have no debt in this asset.");
  }
  if (protocol.paused && kind !== "repay" && kind !== "depositCollateral") {
    problems.push("The protocol is paused. Repaying and adding collateral remain available.");
  }
  if (kind === "supply" && market.supplyPaused) problems.push(`Supplying ${sym} is paused.`);
  if (kind === "borrow" && market.borrowPaused) problems.push(`Borrowing ${sym} is paused.`);
  if (kind === "borrow" && !market.config.borrowable) problems.push(`${sym} cannot be borrowed.`);
  if (kind === "depositCollateral" && !market.config.collateralEnabled) problems.push(`${sym} is not accepted as new collateral.`);

  const previewAmount = isMax ? maxAmount : amount;
  const action: Action = { kind, asset: market.token, amount: previewAmount };
  const preview = account && previewAmount > 0n ? previewAction(positions, action) : null;
  if (preview?.kind === "ok" && preview.exceedsBorrowLimit) problems.push("This would put your debt above your borrow limit.");
  if (preview?.kind === "missingPrice" && (kind === "borrow" || (kind === "withdrawCollateral" && anyDebt))) {
    problems.push("A price your account needs is unavailable, so the contract would reject this.");
  }

  // --- approval -------------------------------------------------------------------------------------------
  const fullRepay = kind === "repay" && isMax && maxIsSentinel;
  const withMargin = (x: bigint, bps: bigint) => (x * (BPS + bps)) / BPS + 1n;
  const required = fullRepay ? withMargin(maxAmount, REPAY_APPROVE_MARGIN_BPS) : previewAmount;
  const sufficient = fullRepay ? withMargin(maxAmount, REPAY_SUFFICIENT_MARGIN_BPS) : previewAmount;
  const needsApproval = NEEDS_APPROVAL.has(kind) && previewAmount > 0n && (a?.allowance ?? 0n) < sufficient;

  const canSubmit = !!writer && !!account && previewAmount > 0n && problems.length === 0 && !tx.busy;
  const pool = { address: deployment.lendingPool, abi: poolWithErrors } as const;

  function request(): WriteRequest {
    const asset = market.token;
    const me = writer as Address;
    switch (kind) {
      case "supply":
        return { ...pool, functionName: "supply", args: [asset, sendAmount] };
      case "withdraw":
        return { ...pool, functionName: "withdraw", args: [asset, sendAmount] };
      case "depositCollateral":
        return { ...pool, functionName: "depositCollateral", args: [asset, sendAmount, me] };
      case "withdrawCollateral":
        return { ...pool, functionName: "withdrawCollateral", args: [asset, sendAmount] };
      case "borrow":
        return { ...pool, functionName: "borrow", args: [asset, sendAmount] };
      case "repay":
        return { ...pool, functionName: "repay", args: [asset, sendAmount, me] };
    }
  }

  async function submit() {
    if (!writer) return;
    const label = `${KINDS.find(([k]) => k === kind)?.[1]} ${isMax && maxIsSentinel ? "all" : formatAmount(previewAmount, dec)} ${sym}`;
    if (await tx.run(label, writer, request())) {
      setInput("");
      setIsMax(false);
    }
  }

  async function approve() {
    if (!writer) return;
    await tx.run(`Approve ${formatAmount(required, dec)} ${sym}`, writer, {
      address: market.token,
      abi: tokenWithErrors,
      functionName: "approve",
      args: [deployment.lendingPool, required],
    });
  }

  async function faucet() {
    if (!writer) return;
    const units = FAUCET_UNITS[sym] ?? 1_000n;
    await tx.run(`Mint ${units} test ${sym}`, writer, {
      address: market.token,
      abi: [...erc20Abi, ...tokenWithErrors],
      functionName: "mint",
      args: [writer, units * 10n ** BigInt(dec)],
    });
  }

  return (
    <section className="panel" aria-label={`${sym} actions`}>
      <div className="tabs" role="tablist">
        {KINDS.map(([k, label]) => (
          <button
            key={k}
            type="button"
            role="tab"
            aria-selected={kind === k}
            className={kind === k ? "tab active" : "tab"}
            onClick={() => {
              setKind(k);
              setIsMax(false);
              setInput("");
              tx.reset();
            }}
          >
            {label}
          </button>
        ))}
      </div>

      <label className="field">
        <span>
          Amount ({sym}) <span className="muted">· {limitNote}</span>
        </span>
        <div className="amount-row">
          <input
            inputMode="decimal"
            autoComplete="off"
            placeholder="0.0"
            aria-label={`Amount in ${sym}`}
            value={isMax ? (maxIsSentinel ? "Max" : formatAmount(maxAmount, dec, dec).replaceAll(",", "")) : input}
            onChange={(e) => {
              setIsMax(false);
              setInput(e.target.value);
            }}
          />
          <button type="button" className="secondary" disabled={maxAmount === 0n} onClick={() => setIsMax(true)}>
            Max
          </button>
        </div>
      </label>
      {(kind === "borrow" || (kind === "withdrawCollateral" && anyDebt)) && maxAmount > 0n ? (
        <p className="muted small">Max leaves 0.1% headroom for interest that accrues before the transaction is mined.</p>
      ) : null}

      <HealthPreview preview={preview} current={account?.healthFactor ?? null} />

      {problems.map((p) => (
        <Notice key={p} tone="warn">
          {p}
        </Notice>
      ))}

      {!writer ? <p className="muted">Connect a wallet on the right network to transact.</p> : null}

      <div className="actions">
        {needsApproval ? (
          <button type="button" disabled={!canSubmit} onClick={approve}>
            Approve {formatAmount(required, dec)} {sym}
          </button>
        ) : null}
        <button type="button" disabled={!canSubmit || needsApproval} onClick={submit}>
          {KINDS.find(([k]) => k === kind)?.[1]}
        </button>
        <button type="button" className="secondary" disabled={!writer || tx.busy} onClick={faucet} title="Testnet mock token faucet">
          Get test {sym}
        </button>
      </div>
      {needsApproval ? (
        <p className="muted small">Approves exactly this amount for the pool (no unlimited approvals).</p>
      ) : null}

      <TxStatus state={tx.state} onDismiss={tx.reset} />
    </section>
  );
}

function HealthPreview({ preview, current }: { preview: ReturnType<typeof previewAction> | null; current: bigint | null }) {
  if (!preview || preview.kind === "unchanged") {
    return (
      <div className="preview">
        Health factor <HealthValue hf={current} />
        {preview?.kind === "unchanged" ? <span className="muted"> · supplying and withdrawing do not change it</span> : null}
      </div>
    );
  }
  if (preview.kind === "missingPrice") {
    return <div className="preview">Health factor after: unavailable (a price feed is not usable right now)</div>;
  }
  return (
    <div className="preview" data-testid="hf-preview">
      Health factor <HealthValue hf={preview.before} /> → <HealthValue hf={preview.after} />{" "}
      <span className="muted">
        estimate · borrow limit {formatUsd(preview.afterHealth.borrowLimit)} · debt {formatUsd(preview.afterHealth.debtValue)}
      </span>
      {preview.liquidatable ? <Notice tone="error">Your position would be liquidatable (health factor below 1).</Notice> : null}
    </div>
  );
}
