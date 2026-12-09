import { useQuery } from "@tanstack/react-query";
import { AddressLink, FreshnessBadge, LiveBadge, Notice } from "../components/common";
import { useApp } from "../context";
import { useProtocol } from "../hooks/useProtocol";
import { apiGet, type IndexerStatus } from "../lib/api";
import { formatAmount, formatBps, formatUsd } from "../lib/format";

/** Read-only view of governance-controlled state. Changes go through the governor (AccessManager) and its
 *  per-role delays (ADR-0008); this UI never holds an admin role. */
export function AdminPage() {
  const { deployment } = useApp();
  const protocol = useProtocol(deployment);
  const status = useQuery({
    queryKey: ["api", "status"],
    queryFn: ({ signal }) => apiGet<IndexerStatus>("/indexer/status", {}, signal),
    refetchInterval: 10_000,
    retry: 1,
  });
  const p = protocol.data;
  return (
    <div className="page">
      <div className="page-head">
        <h1>Protocol</h1>
        <LiveBadge block={p?.blockNumber} />
      </div>
      <p className="muted">
        Read-only. Parameter changes are made through the governor with role-specific delays; the guardian can pause but not
        unpause.
      </p>
      <h2>Contracts</h2>
      <dl className="kv">
        {(
          [
            ["Lending pool", deployment.lendingPool],
            ["Governor", deployment.governor],
            ["Risk manager", deployment.riskManager],
            ["Oracle adapter", deployment.oracleAdapter],
            ["Treasury", deployment.treasury],
          ] as const
        ).map(([k, v]) => (
          <div key={k}>
            <dt>{k}</dt>
            <dd>
              <AddressLink address={v} />
            </dd>
          </div>
        ))}
      </dl>
      {p ? (
        <>
          <h2>Global state</h2>
          <dl className="kv">
            <div>
              <dt>Protocol paused</dt>
              <dd>{p.paused ? "yes" : "no"}</dd>
            </div>
            <div>
              <dt>Liquidations paused</dt>
              <dd>{p.liquidationPaused ? "yes" : "no"}</dd>
            </div>
            <div>
              <dt>Close factor</dt>
              <dd>{formatBps(p.closeFactorBps)}</dd>
            </div>
            <div>
              <dt>Full-liquidation dust threshold</dt>
              <dd>{formatUsd(p.liquidationDustUsd)}</dd>
            </div>
          </dl>
          <h2>Risk parameters</h2>
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>Asset</th>
                  <th>LTV</th>
                  <th>Liq. threshold</th>
                  <th>Liq. bonus</th>
                  <th>Reserve factor</th>
                  <th>Protocol fee (of bonus)</th>
                  <th>Supply cap</th>
                  <th>Borrow cap</th>
                  <th>Collateral cap</th>
                  <th>Paused</th>
                  <th>Reserves</th>
                </tr>
              </thead>
              <tbody>
                {p.markets.map((m) => (
                  <tr key={m.token}>
                    <th scope="row">{m.symbol}</th>
                    <td>{formatBps(m.config.ltvBps)}</td>
                    <td>{formatBps(m.config.ltBps)}</td>
                    <td>{formatBps(m.config.liqBonusBps)}</td>
                    <td>{formatBps(m.config.reserveFactorBps)}</td>
                    <td>{formatBps(m.config.liqProtocolFeeBps)}</td>
                    <td>{formatAmount(m.config.supplyCap, m.decimals, 0)}</td>
                    <td>{m.config.borrowable ? formatAmount(m.config.borrowCap, m.decimals, 0) : "not borrowable"}</td>
                    <td>{m.config.collateralEnabled ? formatAmount(m.config.collateralCap, m.decimals, 0) : "disabled"}</td>
                    <td>{[m.supplyPaused && "supply", m.borrowPaused && "borrow"].filter(Boolean).join(", ") || "no"}</td>
                    <td>{formatAmount(m.reserves, m.decimals)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      ) : null}
      <div className="page-head">
        <h2>Indexer</h2>
        <FreshnessBadge meta={status.data?.meta} />
      </div>
      {status.isError ? <Notice tone="warn">The indexer API is unreachable.</Notice> : null}
      {status.data ? (
        <dl className="kv">
          <div>
            <dt>Indexed block / head</dt>
            <dd>
              {status.data.data.lastBlock} / {status.data.data.headBlock ?? "?"} (lag {status.data.data.lagBlocks})
            </dd>
          </div>
          <div>
            <dt>Reorgs handled</dt>
            <dd>{status.data.data.reorgs}</dd>
          </div>
          <div>
            <dt>Last reconciliation</dt>
            <dd>
              {status.data.data.lastReconciliation
                ? `${status.data.data.lastReconciliation.ok ? "matches chain" : `${status.data.data.lastReconciliation.mismatches} mismatches`} at block ${status.data.data.lastReconciliation.blockNumber}`
                : "never run"}
            </dd>
          </div>
        </dl>
      ) : null}
    </div>
  );
}
