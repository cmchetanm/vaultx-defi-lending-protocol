import { useConnect, useConnection, useConnectors, useDisconnect, useSwitchChain } from "wagmi";
import { useApp } from "../context";
import { describeError } from "../lib/errors";
import { shortAddress } from "../lib/format";
import { Notice } from "./common";

export const ROUTES = [
  ["markets", "Markets"],
  ["position", "Position"],
  ["liquidations", "Liquidations"],
  ["activity", "Activity"],
  ["admin", "Protocol"],
] as const;
export type Route = (typeof ROUTES)[number][0];

export function Header({ route }: { route: Route }) {
  return (
    <header className="header">
      <a className="brand" href="#/markets">
        VaultX
      </a>
      <nav aria-label="Main">
        {ROUTES.map(([id, label]) => (
          <a key={id} href={`#/${id}`} aria-current={route === id ? "page" : undefined}>
            {label}
          </a>
        ))}
      </nav>
      <Wallet />
    </header>
  );
}

function Wallet() {
  const { chain } = useApp();
  const conn = useConnection();
  const connectors = useConnectors();
  const connect = useConnect();
  const disconnect = useDisconnect();
  if (conn.status === "connected") {
    return (
      <div className="wallet">
        <span className="badge" title={conn.address}>
          {shortAddress(conn.address)}
        </span>
        <span className={`badge ${conn.chainId === chain.id ? "" : "badge-stale"}`}>chain {conn.chainId}</span>
        <button type="button" className="secondary" onClick={() => disconnect.mutate()}>
          Disconnect
        </button>
      </div>
    );
  }
  return (
    <div className="wallet">
      {connectors.length === 0 ? <span className="muted">No wallet found</span> : null}
      {connectors.map((c) => (
        <button key={c.uid} type="button" disabled={connect.isPending} onClick={() => connect.mutate({ connector: c, chainId: chain.id })}>
          {connect.isPending ? "Connecting…" : `Connect ${c.name === "Injected" ? "wallet" : c.name}`}
        </button>
      ))}
      {connect.error ? <span className="error-text">{describeError(connect.error).kind === "rejected" ? "Connection rejected" : "Could not connect"}</span> : null}
    </div>
  );
}

/** Shown when the wallet is on another network: every write is disabled until it switches. */
export function ChainGuard() {
  const { chain } = useApp();
  const conn = useConnection();
  const switchChain = useSwitchChain();
  if (conn.status !== "connected" || conn.chainId === chain.id) return null;
  return (
    <Notice tone="warn">
      Your wallet is on chain {conn.chainId}. VaultX is deployed on {chain.name} ({chain.id}); transactions are disabled until
      you switch.{" "}
      <button type="button" onClick={() => switchChain.mutate({ chainId: chain.id })} disabled={switchChain.isPending}>
        Switch to {chain.name}
      </button>
      {switchChain.error ? <span className="error-text"> Switching failed; change the network in your wallet.</span> : null}
    </Notice>
  );
}

/** The connected account when it is on the right chain; otherwise undefined (writes disabled). */
export function useWriter(): `0x${string}` | undefined {
  const { chain } = useApp();
  const conn = useConnection();
  return conn.status === "connected" && conn.chainId === chain.id ? conn.address : undefined;
}
