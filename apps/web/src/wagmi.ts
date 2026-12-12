import type { Address, Chain } from "viem";
import { foundry, sepolia } from "viem/chains";
import { createConfig, http, injected, mock, type CreateConnectorFn } from "wagmi";
import { RPC_URL, type Deployment } from "./env";

// Anvil's default accounts (public test mnemonic). Used only by the E2E mock wallet on chain 31337.
const ANVIL_ACCOUNT_0: Address = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";
export const ANVIL_ACCOUNTS: readonly Address[] = [
  ANVIL_ACCOUNT_0,
  "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
  "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC",
  "0x90F79bf6EB2c4f870365E785982E1f101E93b906",
  "0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65",
];

/** E2E only: `?e2eAccount=N` picks the Anvil account the mock wallet uses (one per browser context). */
function e2eAccount(): Address {
  const n = Number(new URLSearchParams(window.location.search).get("e2eAccount") ?? "0");
  return ANVIL_ACCOUNTS[Number.isInteger(n) && n >= 0 ? n : 0] ?? ANVIL_ACCOUNT_0;
}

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
    connectors.unshift(mock({ accounts: [e2eAccount()] }));
  }
  return createConfig({
    chains: [chain],
    connectors,
    transports: { [chain.id]: http(chain.rpcUrls.default.http[0]) },
  });
}
