import { getAddress, type Address } from "viem";

/** Shape of contracts/deployments/<chainId>.json (Deploy.s.sol). */
export interface DeploymentManifest {
  chainId: number;
  startBlock: number;
  admin: string;
  governor: string;
  riskManager: string;
  oracleAdapter: string;
  treasury: string;
  lendingPool: string;
  assets: Record<string, { token: string; feed: string; decimals: number }>;
  abiVersion: string;
}

export interface Deployment {
  chainId: number;
  governor: Address;
  riskManager: Address;
  oracleAdapter: Address;
  treasury: Address;
  lendingPool: Address;
  assets: { symbol: string; token: Address; feed: Address; decimals: number }[];
}

declare const __VAULTX_DEPLOYMENT__: DeploymentManifest | null;

export function parseDeployment(m: DeploymentManifest | null): Deployment | null {
  if (!m) return null;
  return {
    chainId: m.chainId,
    governor: getAddress(m.governor),
    riskManager: getAddress(m.riskManager),
    oracleAdapter: getAddress(m.oracleAdapter),
    treasury: getAddress(m.treasury),
    lendingPool: getAddress(m.lendingPool),
    assets: Object.entries(m.assets)
      .map(([symbol, a]) => ({ symbol, token: getAddress(a.token), feed: getAddress(a.feed), decimals: a.decimals }))
      .sort((a, b) => a.symbol.localeCompare(b.symbol)),
  };
}

export const deployment: Deployment | null = parseDeployment(
  typeof __VAULTX_DEPLOYMENT__ === "undefined" ? null : __VAULTX_DEPLOYMENT__,
);

const env = import.meta.env;
export const RPC_URL: string | undefined = env.VITE_RPC_URL || undefined;
/** Base URL of the indexer API; default is same-origin `/api` (proxied in dev and preview). */
export const API_URL: string = (env.VITE_API_URL ?? "").replace(/\/$/, "");
