import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useEffect, useMemo, useState } from "react";
import { WagmiProvider } from "wagmi";
import { Notice } from "./components/common";
import { ChainGuard, Header, ROUTES, type Route } from "./components/Header";
import { useChainHead } from "./hooks/useProtocol";
import { Ctx } from "./context";
import { deployment as builtIn, type Deployment } from "./env";
import { ActivityPage } from "./pages/Activity";
import { AdminPage } from "./pages/Admin";
import { LiquidationsPage } from "./pages/Liquidations";
import { MarketsPage } from "./pages/Markets";
import { PositionPage } from "./pages/Position";
import { chainFor, makeConfig } from "./wagmi";

export function TestnetBanner() {
  return (
    <p className="banner" role="alert">
      Testnet demo only. Not audited. Do not use real funds.
    </p>
  );
}

function routeFromHash(hash: string): Route {
  const id = hash.replace(/^#\/?/, "");
  return (ROUTES.find(([r]) => r === id)?.[0] ?? "markets") as Route;
}

function useRoute(): Route {
  const [route, setRoute] = useState(() => routeFromHash(window.location.hash));
  useEffect(() => {
    const on = () => setRoute(routeFromHash(window.location.hash));
    window.addEventListener("hashchange", on);
    return () => window.removeEventListener("hashchange", on);
  }, []);
  return route;
}

function NotConfigured() {
  return (
    <main className="page">
      <TestnetBanner />
      <h1>VaultX</h1>
      <p>No deployment is configured for this build.</p>
      <p className="muted">
        Locally: <code>make anvil</code>, then <code>make deploy-local</code>, then restart the dev server. Other networks: set{" "}
        <code>VITE_DEPLOYMENT_MANIFEST</code> to a <code>contracts/deployments/&lt;chainId&gt;.json</code> file at build time.
      </p>
    </main>
  );
}

export function App({ deployment = builtIn }: { deployment?: Deployment | null }) {
  const setup = useMemo(() => {
    if (!deployment) return null;
    return {
      ctx: { deployment, chain: chainFor(deployment) },
      wagmi: makeConfig(deployment),
      query: new QueryClient({ defaultOptions: { queries: { refetchOnWindowFocus: false } } }),
    };
  }, [deployment]);
  if (!setup) return <NotConfigured />;
  return (
    <WagmiProvider config={setup.wagmi}>
      <QueryClientProvider client={setup.query}>
        <Ctx.Provider value={setup.ctx}>
          <Shell />
        </Ctx.Provider>
      </QueryClientProvider>
    </WagmiProvider>
  );
}

/** Shown while the chain RPC fails: what is on screen is from the last block read. */
function RpcStatus() {
  const head = useChainHead();
  if (!head.isError) return null;
  return (
    <Notice tone="error">
      The chain RPC is not responding.{" "}
      {head.data !== undefined
        ? `Values shown are from block ${head.data.toString()} and may be out of date; transactions are not possible until it recovers.`
        : "On-chain data cannot be read right now."}
    </Notice>
  );
}

function Shell() {
  const route = useRoute();
  return (
    <>
      <TestnetBanner />
      <Header route={route} />
      <main>
        <RpcStatus />
        <ChainGuard />
        {route === "markets" ? <MarketsPage /> : null}
        {route === "position" ? <PositionPage /> : null}
        {route === "liquidations" ? <LiquidationsPage /> : null}
        {route === "activity" ? <ActivityPage /> : null}
        {route === "admin" ? <AdminPage /> : null}
      </main>
      <footer className="muted small">
        Balances, health and markets are read from the chain. History comes from the indexer and is labelled with the block it
        reflects.
      </footer>
    </>
  );
}
