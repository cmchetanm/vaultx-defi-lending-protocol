import type { Abi } from "viem";
import {
  erc20Abi,
  interestRateModelAbi,
  lendingPoolAbi,
  mockWethAbi,
  oracleAdapterAbi,
  riskManagerAbi,
} from "../generated/abis";

type AbiError = Extract<Abi[number], { type: "error" }>;

export { erc20Abi, interestRateModelAbi, lendingPoolAbi, mockWethAbi, oracleAdapterAbi, riskManagerAbi };

/**
 * Every custom error of every protocol contract, deduplicated by signature. A revert raised by a contract the
 * pool calls (OracleAdapter.StalePrice, a token's ERC20InsufficientAllowance, ...) bubbles up through the pool,
 * so calls are made with these errors appended for viem to decode the reason.
 */
export const protocolErrors: readonly AbiError[] = (() => {
  const seen = new Map<string, AbiError>();
  const all = [lendingPoolAbi, riskManagerAbi, oracleAdapterAbi, interestRateModelAbi, erc20Abi, mockWethAbi] as const;
  for (const abi of all as readonly Abi[]) {
    for (const item of abi) {
      if (item.type !== "error") continue;
      const sig = `${item.name}(${item.inputs.map((i) => i.type).join(",")})`;
      if (!seen.has(sig)) seen.set(sig, item);
    }
  }
  return [...seen.values()];
})();

export const poolWithErrors = [...lendingPoolAbi, ...protocolErrors] as const;
export const tokenWithErrors = [...erc20Abi, ...protocolErrors] as const;
