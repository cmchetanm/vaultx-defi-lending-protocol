import { useState } from "react";
import { useConnection } from "wagmi";
import { HealthValue, LiveBadge, Notice } from "../components/common";
import { useApp } from "../context";
import { useAccountState, useProtocol } from "../hooks/useProtocol";
import { formatAmount, formatUsd } from "../lib/format";
import { ActionPanel, type Kind } from "./ActionPanel";

export function PositionPage() {
  const { deployment } = useApp();
  const conn = useConnection();
  const protocol = useProtocol(deployment);
  const account = useAccountState(deployment, conn.address);
  const [selected, setSelected] = useState<{ token: string; kind: Kind } | null>(null);

  if (!conn.address) return <p className="muted">Connect a wallet to see your position.</p>;
  if (account.isError || protocol.isError || (protocol.rpcDown && !protocol.data)) return <Notice tone="error">Could not read your position from the chain RPC.</Notice>;
  if (!account.data || !protocol.data) return <p className="muted">Reading your position from the chain…</p>;
  const acc = account.data;
  const h = acc.health;
  const used = acc.assets.filter((a) => a.supplied > 0n || a.collateral > 0n || a.debt > 0n);
  const market = selected ? protocol.data.markets.find((m) => m.token === selected.token) : undefined;

  return (
    <div className="page">
      <div className="page-head">
        <h1>Your position</h1>
        <LiveBadge block={acc.blockNumber} />
      </div>
      <div className="cards" data-testid="health-card">
        <div className="card">
          <div className="label">Health factor</div>
          <div className="big">
            <HealthValue hf={acc.healthFactor} />
          </div>
          <div className="muted small">Below 1.00 the position can be liquidated.</div>
        </div>
        <div className="card">
          <div className="label">Collateral value</div>
          <div className="big">{h ? formatUsd(h.collateralValue) : "—"}</div>
        </div>
        <div className="card">
          <div className="label">Borrow limit</div>
          <div className="big">{h ? formatUsd(h.borrowLimit) : "—"}</div>
        </div>
        <div className="card">
          <div className="label">Liquidation threshold</div>
          <div className="big">{h ? formatUsd(h.liqAdjustedCollateral) : "—"}</div>
        </div>
        <div className="card">
          <div className="label">Debt</div>
          <div className="big">{h ? formatUsd(h.debtValue) : "—"}</div>
        </div>
      </div>
      {h === null ? (
        <Notice tone="warn">A price feed your account needs is unavailable, so values and health cannot be computed right now.</Notice>
      ) : null}

      {used.length === 0 ? (
        <p className="muted">No positions yet. Start from the Markets page.</p>
      ) : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>Asset</th>
                <th>Supplied (earning)</th>
                <th>Collateral</th>
                <th>Debt</th>
                <th />
              </tr>
            </thead>
            <tbody>
              {used.map((a) => (
                <tr key={a.token} data-testid={`position-${a.symbol}`}>
                  <th scope="row">{a.symbol}</th>
                  <td>{formatAmount(a.supplied, a.decimals)}</td>
                  <td>{formatAmount(a.collateral, a.decimals)}</td>
                  <td>{formatAmount(a.debt, a.decimals)}</td>
                  <td className="row-actions">
                    {a.debt > 0n ? (
                      <button type="button" className="secondary" onClick={() => setSelected({ token: a.token, kind: "repay" })}>
                        Repay
                      </button>
                    ) : null}
                    {a.collateral > 0n ? (
                      <button type="button" className="secondary" onClick={() => setSelected({ token: a.token, kind: "withdrawCollateral" })}>
                        Withdraw collateral
                      </button>
                    ) : null}
                    {a.supplied > 0n ? (
                      <button type="button" className="secondary" onClick={() => setSelected({ token: a.token, kind: "withdraw" })}>
                        Withdraw
                      </button>
                    ) : null}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted small">Collateral does not earn interest and is never lent out (ADR-0005). Supplied assets earn the supply rate.</p>
      {market && selected ? (
        <ActionPanel key={`${market.token}-${selected.kind}`} market={market} protocol={protocol.data} account={acc} initialKind={selected.kind} />
      ) : null}
    </div>
  );
}
