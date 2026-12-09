// Client for the indexer read API (docs/api.md). Only history-style data comes from here; balances, health and
// anything a transaction depends on are read from the chain. The UI keeps working when the API is down.

import { API_URL } from "../env";

export interface Meta {
  chainId: number;
  blockNumber: number;
  indexedAt: string;
  headBlock: number | null;
  stale: boolean;
  nextCursor?: string | null;
}

export interface Envelope<T> {
  data: T;
  meta: Meta;
}

export class ApiError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

export interface HistoryItem {
  blockNumber: number;
  blockTimestamp: number;
  txHash: `0x${string}`;
  logIndex: number;
  leg: number;
  kind: string;
  asset: string;
  amount: string;
  supplySharesDelta: string;
  debtSharesDelta: string;
  collateralDelta: string;
}

export interface LiquidationItem {
  blockNumber: number;
  blockTimestamp: number;
  txHash: `0x${string}`;
  logIndex: number;
  liquidator: string;
  borrower: string;
  debtAsset: string;
  collateralAsset: string;
  repaid: string;
  debtShares: string;
  seized: string;
  protocolFee: string;
}

export interface IndexerStatus {
  lastBlock: number;
  headBlock: number | null;
  lagBlocks: number;
  finalizedBlock: number | null;
  reorgs: number;
  lastReorgDepth: number | null;
  updatedAt: string;
  lastReconciliation: { blockNumber: number; ok: boolean; mismatches: number; createdAt: string } | null;
  jobs: Record<string, number>;
}

function isEnvelope(x: unknown): x is Envelope<unknown> {
  if (typeof x !== "object" || x === null) return false;
  const meta = (x as { meta?: unknown }).meta;
  return "data" in x && typeof meta === "object" && meta !== null && typeof (meta as Meta).blockNumber === "number";
}

export async function apiGet<T>(path: string, params: Record<string, string | number | undefined> = {}, signal?: AbortSignal): Promise<Envelope<T>> {
  const qs = new URLSearchParams();
  for (const [k, v] of Object.entries(params)) if (v !== undefined && v !== "") qs.set(k, String(v));
  const url = `${API_URL}/api/v1${path}${qs.size ? `?${qs}` : ""}`;
  let res: Response;
  try {
    res = await fetch(url, { signal, headers: { Accept: "application/json" } });
  } catch {
    throw new ApiError(0, "UNREACHABLE", "The indexer API is unreachable.");
  }
  let body: unknown = null;
  try {
    body = await res.json();
  } catch {
    // fall through: non-JSON body
  }
  if (!res.ok) {
    const err = (body as { error?: { code?: string; message?: string } } | null)?.error;
    throw new ApiError(res.status, err?.code ?? "HTTP_ERROR", err?.message ?? `HTTP ${res.status}`);
  }
  if (!isEnvelope(body)) throw new ApiError(res.status, "BAD_RESPONSE", "Unexpected response from the indexer API.");
  return body as Envelope<T>;
}
