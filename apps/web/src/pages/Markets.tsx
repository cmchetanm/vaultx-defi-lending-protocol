import { useState } from "react";
import { useConnection } from "wagmi";
import { LiveBadge, Notice } from "../components/common";
import { useApp } from "../context";
import { useAccountState, useProtocol } from "../hooks/useProtocol";
import { formatAmount, formatBps, formatUsd } from "../lib/format";
import { aprBps, RAY, BPS } from "../lib/math";
import { ActionPanel, type Kind } from "./ActionPanel";

export function MarketsPage() {
  const { deployment } = useApp();
  const conn = useConnection();
  const protocol = useProtocol(deployment);
  const account = useAccountState(deployment, conn.address);
  const [selected, setSelected] = useState<{ token: string; kind: Kind } | null>(null);

  if (protocol.isError || (protocol.rpcDown && !protocol.data)) return <Notice tone="error">Could not read the protocol from the chain RPC. Check that the node is reachable.</Notice>;
  if (!protocol.data) return <p className="muted">Reading markets from the chain…</p>;
  const p = protocol.data;
  const market = selected ? p.markets.find((m) => m.token === selected.token) : undefined;

  return (
    <div className="page">
      <div className="page-head">
        <h1>Markets</h1>
        <LiveBadge block={p.blockNumber} />
      </div>
      {p.paused ? <Notice tone="warn">The protocol is paused. Repaying and adding collateral remain available.</Notice> : null}
      {p.markets.some((m) => m.priceWad === null) ? (
        <Notice tone="warn">
          A price is unavailable: its feed is stale or invalid, so the protocol refuses it. Borrowing, withdrawing collateral and
          liquidations that need it are blocked; supplying, withdrawing supply and repaying still work. On this testnet the feeds are
          mock feeds that the demo operator updates; they count as stale an hour after the last update (USDC: a day).
        </Notice>
      ) : null}
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Asset</th>
              <th>Price</th>
              <th>Supplied</th>
              <th>Borrowed</th>
              <th>Utilization</th>
              <th title="Simple annual rate from the current per-second rate">Supply APR</th>
              <th title="Simple annual rate from the current per-second rate">Borrow APR</th>
              <th title="Borrow limit / liquidation threshold">LTV / LT</th>
              <th>Wallet</th>
              <th />
            </tr>
          </thead>
          <tbody>
            {p.markets.map((m) => {
              const mine = account.data?.assets.find((x) => x.token === m.token);
              return (
                <tr key={m.token} data-testid={`market-${m.symbol}`} className={selected?.token === m.token ? "selected" : undefined}>
                  <th scope="row">
                    {m.symbol}
                    {m.supplyPaused || m.borrowPaused ? <span className="badge badge-stale">paused</span> : null}
                  </th>
                  <td>{m.priceWad === null ? <span className="error-text">unavailable</span> : formatUsd(m.priceWad)}</td>
                  <td>{formatAmount(m.totalSupplyAssets, m.decimals, 2)}</td>
                  <td>{formatAmount(m.totalDebtAssets, m.decimals, 2)}</td>
                  <td>{formatBps((m.utilizationRay * BPS) / RAY)}</td>
                  <td>{formatBps(aprBps(m.supplyRateRay))}</td>
                  <td>{m.config.borrowable ? formatBps(aprBps(m.borrowRateRay)) : "—"}</td>
                  <td>
                    {formatBps(m.config.ltvBps)} / {formatBps(m.config.ltBps)}
                  </td>
                  <td>{mine ? formatAmount(mine.wallet, m.decimals, 2) : "—"}</td>
                  <td className="row-actions">
                    <button type="button" className="secondary" onClick={() => setSelected({ token: m.token, kind: "supply" })}>
                      Supply
                    </button>
                    <button type="button" className="secondary" onClick={() => setSelected({ token: m.token, kind: "borrow" })}>
                      Borrow
                    </button>
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      {market && selected ? (
        <ActionPanel key={`${market.token}-${selected.kind}`} market={market} protocol={p} account={account.data} initialKind={selected.kind} />
      ) : (
        <p className="muted">Choose a market to supply, borrow, manage collateral or repay.</p>
      )}
    </div>
  );
}
