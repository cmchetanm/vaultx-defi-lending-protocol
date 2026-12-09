import { useInfiniteQuery } from "@tanstack/react-query";
import { useConnection } from "wagmi";
import { FreshnessBadge, Notice, TxLink } from "../components/common";
import { useApp } from "../context";
import { apiGet, ApiError, type Envelope, type HistoryItem } from "../lib/api";
import { formatAmount } from "../lib/format";

const KIND_LABEL: Record<string, string> = {
  supply: "Supplied",
  withdraw: "Withdrew",
  collateral_deposit: "Deposited collateral",
  collateral_withdraw: "Withdrew collateral",
  borrow: "Borrowed",
  repay: "Repaid",
  liquidated_debt: "Liquidated: debt repaid",
  liquidated_collateral: "Liquidated: collateral seized",
  bad_debt_cover: "Bad debt covered",
};

export function ActivityPage() {
  const { deployment } = useApp();
  const conn = useConnection();
  const q = useInfiniteQuery({
    queryKey: ["api", "history", conn.address],
    queryFn: ({ pageParam, signal }) =>
      apiGet<HistoryItem[]>(`/positions/${conn.address}/history`, { limit: 25, cursor: pageParam ?? undefined }, signal),
    initialPageParam: null as string | null,
    getNextPageParam: (last: Envelope<HistoryItem[]>) => last.meta.nextCursor ?? undefined,
    enabled: !!conn.address,
    refetchInterval: 10_000,
    retry: 1,
  });
  if (!conn.address) return <p className="muted">Connect a wallet to see your activity.</p>;
  const items = q.data?.pages.flatMap((p) => p.data) ?? [];
  const meta = q.data?.pages[0]?.meta;
  const asset = (t: string) => deployment.assets.find((a) => a.token.toLowerCase() === t);

  return (
    <div className="page">
      <div className="page-head">
        <h1>Activity</h1>
        <FreshnessBadge meta={meta} />
      </div>
      {meta?.stale ? <Notice tone="warn">The indexer is behind the chain; recent transactions may be missing here (balances elsewhere are live).</Notice> : null}
      {q.isError ? (
        <Notice tone="warn">
          Activity is unavailable ({q.error instanceof ApiError ? q.error.message : "indexer API error"}). Balances and actions read from
          the chain and still work.
        </Notice>
      ) : null}
      {q.isSuccess && items.length === 0 ? <p className="muted">No indexed activity for this address yet.</p> : null}
      {items.length > 0 ? (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>Time</th>
                <th>Action</th>
                <th>Amount</th>
                <th>Transaction</th>
              </tr>
            </thead>
            <tbody>
              {items.map((i) => {
                const a = asset(i.asset);
                return (
                  <tr key={`${i.txHash}-${i.logIndex}-${i.leg}`} data-testid="activity-row">
                    <td title={`block ${i.blockNumber}`}>{new Date(i.blockTimestamp * 1000).toLocaleString()}</td>
                    <td>{KIND_LABEL[i.kind] ?? i.kind}</td>
                    <td>{a ? `${formatAmount(BigInt(i.amount), a.decimals)} ${a.symbol}` : i.amount}</td>
                    <td>
                      <TxLink hash={i.txHash} />
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      ) : null}
      {q.hasNextPage ? (
        <button type="button" className="secondary" disabled={q.isFetchingNextPage} onClick={() => q.fetchNextPage()}>
          {q.isFetchingNextPage ? "Loading…" : "Load more"}
        </button>
      ) : null}
    </div>
  );
}
