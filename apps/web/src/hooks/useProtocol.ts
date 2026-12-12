import { useQuery } from "@tanstack/react-query";
import type { Address } from "viem";
import { useConfig } from "wagmi";
import { getBlockNumber, readContract } from "wagmi/actions";
import type { Deployment } from "../env";
import { erc20Abi, interestRateModelAbi, lendingPoolAbi, oracleAdapterAbi, riskManagerAbi } from "../lib/abi";
import type { AccountHealth, AssetPosition } from "../lib/health";
import { debtAssetsUp, supplyAssetsDown, utilization } from "../lib/math";

// All reads of one refresh are pinned to the same block, so the screen never mixes two chain states.

type Config = ReturnType<typeof useConfig>;

export interface MarketView {
  symbol: string;
  token: Address;
  decimals: number;
  config: {
    listed: boolean;
    borrowable: boolean;
    collateralEnabled: boolean;
    ltvBps: bigint;
    ltBps: bigint;
    liqBonusBps: bigint;
    reserveFactorBps: bigint;
    liqProtocolFeeBps: bigint;
    interestRateModel: Address;
    supplyCap: bigint;
    borrowCap: bigint;
    collateralCap: bigint;
  };
  totalSupplyAssets: bigint;
  totalDebtAssets: bigint;
  cash: bigint;
  reserves: bigint;
  totalCollateral: bigint;
  utilizationRay: bigint;
  borrowRateRay: bigint;
  supplyRateRay: bigint;
  /** null when the oracle adapter rejects the feed at this block */
  priceWad: bigint | null;
  supplyPaused: boolean;
  borrowPaused: boolean;
}

export interface ProtocolState {
  blockNumber: bigint;
  paused: boolean;
  liquidationPaused: boolean;
  closeFactorBps: bigint;
  liquidationDustUsd: bigint;
  markets: MarketView[];
}

export async function loadProtocol(config: Config, d: Deployment, blockNumber: bigint): Promise<ProtocolState> {
  const rm = { address: d.riskManager, abi: riskManagerAbi, blockNumber } as const;
  const [paused, liquidationPaused, closeFactorBps, liquidationDustUsd] = await Promise.all([
    readContract(config, { ...rm, functionName: "paused" }),
    readContract(config, { ...rm, functionName: "liquidationPaused" }),
    readContract(config, { ...rm, functionName: "closeFactorBps" }),
    readContract(config, { ...rm, functionName: "liquidationDustUsd" }),
  ]);
  const markets = await Promise.all(
    d.assets.map(async (a): Promise<MarketView> => {
      const [cfg, m, price, supplyPaused, borrowPaused] = await Promise.all([
        readContract(config, { ...rm, functionName: "getAssetConfig", args: [a.token] }),
        readContract(config, { address: d.lendingPool, abi: lendingPoolAbi, functionName: "previewMarket", args: [a.token], blockNumber }),
        readContract(config, { address: d.oracleAdapter, abi: oracleAdapterAbi, functionName: "getPrice", args: [a.token], blockNumber }).then(
          (p) => p,
          () => null, // stale / invalid / unavailable: shown as "price unavailable", never guessed
        ),
        readContract(config, { ...rm, functionName: "supplyPaused", args: [a.token] }),
        readContract(config, { ...rm, functionName: "borrowPaused", args: [a.token] }),
      ]);
      const totalDebtAssets = debtAssetsUp(m.totalDebtShares, m.borrowIndex);
      const util = utilization(m.cash, totalDebtAssets);
      const irm = { address: cfg.interestRateModel, abi: interestRateModelAbi, blockNumber } as const;
      const [borrowRateRay, supplyRateRay] = await Promise.all([
        readContract(config, { ...irm, functionName: "borrowRate", args: [util] }),
        readContract(config, { ...irm, functionName: "supplyRate", args: [util, BigInt(cfg.reserveFactorBps)] }),
      ]);
      return {
        symbol: a.symbol,
        token: a.token,
        decimals: cfg.decimals,
        config: {
          listed: cfg.listed,
          borrowable: cfg.borrowable,
          collateralEnabled: cfg.collateralEnabled,
          ltvBps: BigInt(cfg.ltvBps),
          ltBps: BigInt(cfg.liqThresholdBps),
          liqBonusBps: BigInt(cfg.liqBonusBps),
          reserveFactorBps: BigInt(cfg.reserveFactorBps),
          liqProtocolFeeBps: BigInt(cfg.liqProtocolFeeBps),
          interestRateModel: cfg.interestRateModel,
          supplyCap: cfg.supplyCap,
          borrowCap: cfg.borrowCap,
          collateralCap: cfg.collateralCap,
        },
        totalSupplyAssets: supplyAssetsDown(m.totalSupplyShares, m.supplyIndex),
        totalDebtAssets,
        cash: m.cash,
        reserves: m.reserves,
        totalCollateral: m.totalCollateral,
        utilizationRay: util,
        borrowRateRay,
        supplyRateRay,
        priceWad: price,
        supplyPaused,
        borrowPaused,
      };
    }),
  );
  return { blockNumber, paused, liquidationPaused, closeFactorBps: BigInt(closeFactorBps), liquidationDustUsd, markets };
}

export interface AccountAsset {
  symbol: string;
  token: Address;
  decimals: number;
  supplied: bigint;
  supplyShares: bigint;
  debt: bigint;
  collateral: bigint;
  wallet: bigint;
  allowance: bigint;
}

export interface AccountState {
  blockNumber: bigint;
  user: Address;
  assets: AccountAsset[];
  /** on-chain accountHealth; null when a price the account needs is unavailable (the call reverts) */
  health: AccountHealth | null;
  healthFactor: bigint | null;
}

export async function loadAccount(config: Config, d: Deployment, user: Address, blockNumber: bigint): Promise<AccountState> {
  const pool = { address: d.lendingPool, abi: lendingPoolAbi, blockNumber } as const;
  const assets = await Promise.all(
    d.assets.map(async (a): Promise<AccountAsset> => {
      const token = { address: a.token, abi: erc20Abi, blockNumber } as const;
      const [pos, supplied, debt, wallet, allowance] = await Promise.all([
        readContract(config, { ...pool, functionName: "getPosition", args: [user, a.token] }),
        readContract(config, { ...pool, functionName: "supplyBalanceOf", args: [user, a.token] }),
        readContract(config, { ...pool, functionName: "debtBalanceOf", args: [user, a.token] }),
        readContract(config, { ...token, functionName: "balanceOf", args: [user] }),
        readContract(config, { ...token, functionName: "allowance", args: [user, d.lendingPool] }),
      ]);
      return { symbol: a.symbol, token: a.token, decimals: a.decimals, supplied, supplyShares: pos.supplyShares, debt, collateral: pos.collateral, wallet, allowance };
    }),
  );
  const [health, healthFactor] = await Promise.all([
    readContract(config, { ...pool, functionName: "accountHealth", args: [user] }).then((h) => h, () => null),
    readContract(config, { ...pool, functionName: "healthFactor", args: [user] }).then((h) => h, () => null),
  ]);
  return { blockNumber, user, assets, health, healthFactor };
}

/** Inputs for the health preview: the account's positions with current prices and risk parameters. */
export function toPositions(protocol: ProtocolState, account: AccountState): AssetPosition[] {
  return account.assets.map((a) => {
    const m = protocol.markets.find((x) => x.token === a.token);
    return {
      asset: a.token,
      decimals: a.decimals,
      ltvBps: m?.config.ltvBps ?? 0n,
      ltBps: m?.config.ltBps ?? 0n,
      priceWad: m?.priceWad ?? null,
      collateral: a.collateral,
      debt: a.debt,
    };
  });
}

/** For query functions that only run once `enabled` guarantees their inputs. */
export function need<T>(value: T | undefined | null, what: string): T {
  if (value === undefined || value === null) throw new Error(`missing ${what}`);
  return value;
}

/**
 * The chain head, polled. Unlike a block watcher, a failing RPC surfaces as `isError` (RPC outage banner, and
 * pages report the error instead of waiting forever); the last good block stays in `data`.
 */
export function useChainHead() {
  const config = useConfig();
  return useQuery({
    queryKey: ["chain-head"],
    queryFn: () => getBlockNumber(config, { cacheTime: 0 }),
    refetchInterval: 2_000,
    retry: 1,
    retryDelay: 500,
  });
}

/** Re-reads on every new block (a new block number is a new query key). `rpcDown`: the head poll is failing. */
export function useProtocol(d: Deployment) {
  const config = useConfig();
  const head = useChainHead();
  const block = head.data;
  const q = useQuery({
    queryKey: ["protocol", d.lendingPool, block?.toString()],
    queryFn: () => loadProtocol(config, d, need(block, "block")),
    enabled: block !== undefined,
    placeholderData: (prev) => prev,
  });
  return { ...q, rpcDown: head.isError };
}

export function useAccountState(d: Deployment, user: Address | undefined) {
  const config = useConfig();
  const head = useChainHead();
  const block = head.data;
  const q = useQuery({
    queryKey: ["account", d.lendingPool, user, block?.toString()],
    queryFn: () => loadAccount(config, d, need(user, "user"), need(block, "block")),
    enabled: block !== undefined && user !== undefined,
    placeholderData: (prev) => (prev?.user === user ? prev : undefined),
  });
  return { ...q, rpcDown: head.isError };
}
