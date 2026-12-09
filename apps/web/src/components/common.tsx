import type { ReactNode } from "react";
import { useApp } from "../context";
import type { Meta } from "../lib/api";
import { formatHealth, shortAddress } from "../lib/format";
import { MAX_UINT256, WAD } from "../lib/math";
import type { TxState } from "../lib/tx";
import { explorerAddressUrl, explorerTxUrl } from "../wagmi";

export function Notice({ tone = "info", children }: { tone?: "info" | "warn" | "error" | "ok"; children: ReactNode }) {
  return (
    <div className={`notice notice-${tone}`} role={tone === "error" || tone === "warn" ? "alert" : "status"}>
      {children}
    </div>
  );
}

/** Marks data read directly from the chain, with the block it reflects. */
export function LiveBadge({ block }: { block: bigint | undefined }) {
  return (
    <span className="badge badge-live" title="Read directly from the chain">
      on-chain{block !== undefined ? ` · block ${block.toString()}` : ""}
    </span>
  );
}

/** Marks indexed data: the block it reflects and whether the indexer is behind. */
export function FreshnessBadge({ meta }: { meta: Meta | undefined }) {
  if (!meta) return null;
  const at = new Date(meta.indexedAt);
  return (
    <span
      className={`badge ${meta.stale ? "badge-stale" : "badge-fresh"}`}
      title={`Indexed through block ${meta.blockNumber}; last check-in ${at.toLocaleString()}`}
    >
      indexed · block {meta.blockNumber}
      {meta.stale ? " · stale" : ""}
    </span>
  );
}

export function healthTone(hf: bigint | null): "ok" | "warn" | "error" | "none" {
  if (hf === null) return "none";
  if (hf === MAX_UINT256) return "ok";
  if (hf < WAD) return "error";
  if (hf < (WAD * 11n) / 10n) return "warn";
  return "ok";
}

export function HealthValue({ hf }: { hf: bigint | null }) {
  return <span className={`hf hf-${healthTone(hf)}`}>{hf === null ? "unavailable" : formatHealth(hf)}</span>;
}

export function AddressLink({ address }: { address: string }) {
  const { chain } = useApp();
  const url = explorerAddressUrl(chain, address);
  return url ? (
    <a href={url} target="_blank" rel="noreferrer noopener" className="mono" title={address}>
      {shortAddress(address)}
    </a>
  ) : (
    <span className="mono" title={address}>
      {shortAddress(address)}
    </span>
  );
}

export function TxLink({ hash }: { hash: string }) {
  const { chain } = useApp();
  const url = explorerTxUrl(chain, hash);
  return (
    <span className="txlink">
      <code className="mono" title={hash}>
        {hash}
      </code>
      {url ? (
        <a href={url} target="_blank" rel="noreferrer noopener">
          View on explorer
        </a>
      ) : (
        <span className="muted">local chain: no explorer</span>
      )}
    </span>
  );
}

const STAGE: Record<string, string> = {
  simulation: "Not sent: the chain would reject it.",
  wallet: "The wallet could not send it.",
  reverted: "Mined but reverted.",
  rpc: "Sent, but its outcome could not be confirmed. Check the transaction before retrying.",
};

export function TxStatus({ state, onDismiss }: { state: TxState; onDismiss?: () => void }) {
  if (state.status === "idle") return null;
  const done = state.status !== "simulating" && state.status !== "signing" && state.status !== "pending";
  let tone: "info" | "warn" | "error" | "ok" = "info";
  let text: ReactNode;
  switch (state.status) {
    case "simulating":
      text = "Checking the transaction against the current chain state…";
      break;
    case "signing":
      text = "Confirm the transaction in your wallet.";
      break;
    case "pending":
      text = "Pending: waiting to be mined.";
      break;
    case "confirmed":
      tone = "ok";
      text = `Confirmed in block ${state.blockNumber.toString()}${state.repricedFrom ? " (sped up by your wallet)" : ""}.`;
      break;
    case "rejected":
      tone = "warn";
      text = "You rejected the request in your wallet. Nothing was sent.";
      break;
    case "replaced":
      tone = "warn";
      text = `Your wallet ${state.reason === "cancelled" ? "cancelled" : "replaced"} this transaction (previous hash ${shortAddress(state.replacedHash)}). Check the new transaction's effect before retrying.`;
      break;
    case "failed":
      tone = "error";
      text = (
        <>
          {STAGE[state.stage]} {state.message}
        </>
      );
      break;
  }
  return (
    <div className={`tx tx-${tone}`} role="status" aria-live="polite" data-testid="tx-status" data-status={state.status}>
      <div className="tx-head">
        <strong>{state.label}</strong>
        <span className="tx-state">{state.status}</span>
        {done && onDismiss ? (
          <button type="button" className="link" onClick={onDismiss}>
            Dismiss
          </button>
        ) : null}
      </div>
      <div>{text}</div>
      {"hash" in state && state.hash ? <TxLink hash={state.hash} /> : null}
    </div>
  );
}
