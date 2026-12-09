import type { Address, Chain } from "viem";
import { foundry, sepolia } from "viem/chains";
import { createConfig, http, injected, mock, type CreateConnectorFn } from "wagmi";
import { RPC_URL, type Deployment } from "./env";

// Anvil's first default account (public test mnemonic). Used only by the E2E mock wallet on chain 31337.
const ANVIL_ACCOUNT_0: Address = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

const KNOWN: Record<number, Chain> = { [foundry.id]: foundry, [sepolia.id]: sepolia };

export function chainFor(d: Deployment): Chain {
  const base = KNOWN[d.chainId];
  if (!base) throw new Error(`Unsupported chain id ${d.chainId}`);
  if (!RPC_URL) return base;
  return { ...base, rpcUrls: { default: { http: [RPC_URL] } } };
}

export function explorerTxUrl(chain: Chain, hash: string): string | null {
  const url = chain.blockExplorers?.default.url;
  return url ? `${url}/tx/${hash}` : null;
}

export function explorerAddressUrl(chain: Chain, address: string): string | null {
  const url = chain.blockExplorers?.default.url;
  return url ? `${url}/address/${address}` : null;
}

export function makeConfig(d: Deployment) {
  const chain = chainFor(d);
  const connectors: CreateConnectorFn[] = [injected()];
  // Inline env check: Vite replaces it at build time, so production bundles drop the mock wallet entirely.
  if (import.meta.env.VITE_E2E_MOCK_WALLET === "true" && chain.id === foundry.id) {
    connectors.unshift(mock({ accounts: [ANVIL_ACCOUNT_0] }));
  }
  return createConfig({
    chains: [chain],
    connectors,
    transports: { [chain.id]: http(chain.rpcUrls.default.http[0]) },
  });
}
