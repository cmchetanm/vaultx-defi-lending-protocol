import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { isAddress, type Address } from "viem";
import { useBlockNumber, useConfig } from "wagmi";
import { simulateContract } from "wagmi/actions";
import { AddressLink, FreshnessBadge, HealthValue, LiveBadge, Notice, TxLink, TxStatus } from "../components/common";
import { useWriter } from "../components/Header";
import { useApp } from "../context";
import { loadAccount, need, useAccountState, useProtocol } from "../hooks/useProtocol";
import { useTx } from "../hooks/useTx";
import { apiGet, ApiError, type LiquidationItem } from "../lib/api";
import { describeError } from "../lib/errors";
import { formatAmount, parseAmount } from "../lib/format";
import { valueUp } from "../lib/health";
import { BPS, MAX_UINT256, mulDivDown } from "../lib/math";
import { poolWithErrors, tokenWithErrors } from "../lib/abi";

export function LiquidationsPage() {
  return (
    <div className="page">
      <h1>Liquidations</h1>
      <CheckAccount />
      <RecentLiquidations />
    </div>
  );
}

function useSymbol() {
  const { deployment } = useApp();
  return (token: string) => deployment.assets.find((a) => a.token.toLowerCase() === token.toLowerCase());
}

function RecentLiquidations() {
  const asset = useSymbol();
  const q = useQuery({
    queryKey: ["api", "liquidations"],
    queryFn: ({ signal }) => apiGet<LiquidationItem[]>("/liquidations", { limit: 50 }, signal),
    refetchInterval: 10_000,
    retry: 1,
  });
  return (
    <section>
      <div className="page-head">
        <h2>Recent liquidations</h2>
        <FreshnessBadge meta={q.data?.meta} />
      </div>
      {q.isError ? (
        <Notice tone="warn">
          History is unavailable ({q.error instanceof ApiError ? q.error.message : "indexer API error"}). Everything else on this page
          reads from the chain and still works.
        </Notice>
      ) : null}
      {q.data && q.data.data.length === 0 ? <p className="muted">No liquidations indexed yet.</p> : null}
      {q.data && q.data.data.length > 0 ? (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>Block</th>
                <th>Borrower</th>
                <th>Liquidator</th>
                <th>Repaid</th>
                <th>Seized</th>
                <th>Transaction</th>
              </tr>
            </thead>
            <tbody>
              {q.data.data.map((l) => {
                const d = asset(l.debtAsset);
                const c = asset(l.collateralAsset);
                return (
                  <tr key={`${l.txHash}-${l.logIndex}`}>
                    <td>{l.blockNumber}</td>
                    <td>
                      <AddressLink address={l.borrower} />
                    </td>
                    <td>
                      <AddressLink address={l.liquidator} />
                    </td>
                    <td>{d ? `${formatAmount(BigInt(l.repaid), d.decimals)} ${d.symbol}` : l.repaid}</td>
                    <td>{c ? `${formatAmount(BigInt(l.seized), c.decimals)} ${c.symbol}` : l.seized}</td>
                    <td>
                      <TxLink hash={l.txHash} />
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      ) : null}
    </section>
  );
}

function CheckAccount() {
  const { deployment } = useApp();
  const config = useConfig();
  const writer = useWriter();
  const tx = useTx();
  const protocol = useProtocol(deployment);
  const me = useAccountState(deployment, writer);
  const { data: block } = useBlockNumber({ watch: true });
  const [input, setInput] = useState("");
  const borrower = isAddress(input.trim()) ? (input.trim() as Address) : undefined;
  const target = useQuery({
    queryKey: ["borrower", borrower, block?.toString()],
    queryFn: () => loadAccount(config, deployment, need(borrower, "borrower"), need(block, "block")),
    enabled: !!borrower && block !== undefined,
    placeholderData: (prev) => (prev?.user === borrower ? prev : undefined),
  });
  const [debtToken, setDebtToken] = useState<string>("");
  const [collToken, setCollToken] = useState<string>("");
  const [amountText, setAmountText] = useState("");

  const acc = target.data;
  const p = protocol.data;
  const debts = acc?.assets.filter((a) => a.debt > 0n) ?? [];
  const colls = acc?.assets.filter((a) => a.collateral > 0n) ?? [];
  const debtA = debts.find((a) => a.token === debtToken) ?? debts[0];
  const collA = colls.find((a) => a.token === collToken) ?? colls[0];
  const liquidatable = !!acc?.health && acc.health.liqAdjustedCollateral < acc.health.debtValue;

  // close factor, unless the debt is dust (then the whole debt may be repaid)
  let maxRepay = 0n;
  if (debtA && p) {
    const m = p.markets.find((x) => x.token === debtA.token);
    const dustDebt = m?.priceWad ? valueUp(debtA.debt, m.priceWad, debtA.decimals) <= p.liquidationDustUsd : false;
    maxRepay = dustDebt ? debtA.debt : mulDivDown(debtA.debt, p.closeFactorBps, BPS);
  }
  const parsed = debtA ? parseAmount(amountText, debtA.decimals) : null;
  const amount = parsed?.ok ? parsed.value : 0n;

  const quote = useQuery({
    queryKey: ["liq-quote", borrower, debtA?.token, collA?.token, amount.toString(), writer, block?.toString()],
    queryFn: async () => {
      const sim = await simulateContract(config, {
        address: deployment.lendingPool,
        abi: poolWithErrors,
        functionName: "liquidate",
        args: [need(borrower, "borrower"), need(debtA, "debt asset").token, need(collA, "collateral asset").token, amount],
        account: need(writer, "account"),
      });
      return sim.result;
    },
    enabled: !!borrower && !!debtA && !!collA && amount > 0n && !!writer && liquidatable,
    retry: false,
  });
  const myDebtAsset = me.data?.assets.find((a) => a.token === debtA?.token);
  const needsApproval = !!myDebtAsset && amount > 0n && myDebtAsset.allowance < amount;

  return (
    <section className="panel">
      <h2>Check an account</h2>
      <label className="field">
        <span>Borrower address</span>
        <input value={input} onChange={(e) => setInput(e.target.value)} placeholder="0x…" spellCheck={false} aria-label="Borrower address" />
      </label>
      {input && !borrower ? <Notice tone="warn">Not a valid address.</Notice> : null}
      {acc ? (
        <div className="preview">
          Health factor <HealthValue hf={acc.healthFactor} /> <LiveBadge block={acc.blockNumber} />{" "}
          {acc.health === null ? <span className="error-text">price unavailable: liquidation is blocked until feeds recover</span> : null}
          {acc.health && !liquidatable ? <span className="muted"> · healthy, cannot be liquidated</span> : null}
          {p?.liquidationPaused ? <Notice tone="warn">Liquidations are paused by the guardian (oracle emergency).</Notice> : null}
        </div>
      ) : null}

      {acc && liquidatable && debtA && collA ? (
        <div className="liq-form">
          <label className="field">
            <span>Repay debt in</span>
            <select value={debtA.token} onChange={(e) => setDebtToken(e.target.value)}>
              {debts.map((d) => (
                <option key={d.token} value={d.token}>
                  {d.symbol} (owes {formatAmount(d.debt, d.decimals)})
                </option>
              ))}
            </select>
          </label>
          <label className="field">
            <span>Seize collateral in</span>
            <select value={collA.token} onChange={(e) => setCollToken(e.target.value)}>
              {colls.map((c) => (
                <option key={c.token} value={c.token}>
                  {c.symbol} (has {formatAmount(c.collateral, c.decimals)})
                </option>
              ))}
            </select>
          </label>
          <label className="field">
            <span>
              Repay amount ({debtA.symbol}) <span className="muted">· max {formatAmount(maxRepay, debtA.decimals)} (close factor)</span>
            </span>
            <div className="amount-row">
              <input value={amountText} onChange={(e) => setAmountText(e.target.value)} inputMode="decimal" aria-label="Repay amount" />
              <button type="button" className="secondary" onClick={() => setAmountText(formatAmount(maxRepay, debtA.decimals, debtA.decimals).replaceAll(",", ""))}>
                Max
              </button>
            </div>
          </label>
          {parsed && !parsed.ok && amountText ? <Notice tone="warn">{parsed.error}</Notice> : null}
          {amount > maxRepay ? <Notice tone="warn">Above the close factor; the contract caps or rejects it.</Notice> : null}
          {quote.data ? (
            <p data-testid="liq-quote">
              Simulated at block {block?.toString()}: repay {formatAmount(quote.data[0], debtA.decimals)} {debtA.symbol}, receive{" "}
              {formatAmount(quote.data[1], collA.decimals)} {collA.symbol}.
            </p>
          ) : null}
          {quote.isError ? <Notice tone="warn">{describeError(quote.error).kind === "revert" ? (describeError(quote.error) as { message: string }).message : "Simulation failed."}</Notice> : null}
          <div className="actions">
            {needsApproval ? (
              <button
                type="button"
                disabled={!writer || tx.busy}
                onClick={() =>
                  tx.run(`Approve ${formatAmount(amount, debtA.decimals)} ${debtA.symbol}`, need(writer, "account"), {
                    address: debtA.token,
                    abi: tokenWithErrors,
                    functionName: "approve",
                    args: [deployment.lendingPool, amount],
                  })
                }
              >
                Approve {debtA.symbol}
              </button>
            ) : null}
            <button
              type="button"
              disabled={!writer || tx.busy || needsApproval || amount === 0n || amount === MAX_UINT256 || !quote.data}
              onClick={() =>
                tx.run(`Liquidate ${formatAmount(amount, debtA.decimals)} ${debtA.symbol}`, need(writer, "account"), {
                  address: deployment.lendingPool,
                  abi: poolWithErrors,
                  functionName: "liquidate",
                  args: [need(borrower, "borrower"), debtA.token, collA.token, amount],
                })
              }
            >
              Liquidate
            </button>
          </div>
          {!writer ? <p className="muted">Connect a wallet on the right network to liquidate.</p> : null}
          <TxStatus state={tx.state} onDismiss={tx.reset} />
        </div>
      ) : null}
    </section>
  );
}
