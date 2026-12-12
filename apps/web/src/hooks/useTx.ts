import { useQueryClient } from "@tanstack/react-query";
import { useCallback, useReducer } from "react";
import type { Abi, Address, ReplacementReturnType } from "viem";
import { waitForTransactionReceipt } from "viem/actions";
import { useConfig } from "wagmi";
import { getClient, simulateContract, writeContract } from "wagmi/actions";
import { describeError } from "../lib/errors";
import { need } from "./useProtocol";
import { idle, isBusy, txReducer } from "../lib/tx";

export interface WriteRequest {
  address: Address;
  abi: Abi;
  functionName: string;
  args: readonly unknown[];
}

/**
 * Runs one contract write through the state machine in lib/tx.ts:
 * simulate (a revert is shown and nothing is sent) -> sign -> pending -> confirmed / failed / replaced.
 * Resolves to true only when the transaction (or its repriced replacement) succeeded on-chain.
 */
export function useTx() {
  const config = useConfig();
  const queryClient = useQueryClient();
  const [state, dispatch] = useReducer(txReducer, idle);

  const run = useCallback(
    async (label: string, account: Address, req: WriteRequest): Promise<boolean> => {
      dispatch({ type: "start", label });
      // The generic request type cannot be inferred from a runtime-chosen ABI; the ABI itself is still
      // used for encoding, decoding and error names.
      const call = { ...req, account } as unknown as Parameters<typeof simulateContract>[1];
      let request: Parameters<typeof writeContract>[1];
      try {
        request = (await simulateContract(config, call)).request as Parameters<typeof writeContract>[1];
      } catch (e) {
        const d = describeError(e);
        dispatch({ type: "error", message: d.kind === "rejected" ? "Rejected" : d.message });
        return false;
      }
      dispatch({ type: "simulated" });
      let hash: `0x${string}`;
      try {
        hash = await writeContract(config, request);
      } catch (e) {
        const d = describeError(e);
        dispatch(d.kind === "rejected" ? { type: "rejected" } : { type: "error", message: d.message });
        return false;
      }
      dispatch({ type: "submitted", hash });
      try {
        let replaced: ReplacementReturnType | undefined;
        // viem's action, not wagmi's: wagmi's throws on a reverted receipt, which would hide a revert as "outcome
        // unknown" (found by the pause-during-borrow scenario, F-027)
        const receipt = await waitForTransactionReceipt(need(getClient(config), "chain client"), {
          hash,
          onReplaced: (r) => {
            replaced = r;
          },
        });
        const success = receipt.status === "success";
        if (replaced) {
          dispatch({ type: "replacement", oldHash: hash, newHash: receipt.transactionHash, reason: replaced.reason, success, blockNumber: receipt.blockNumber });
          return replaced.reason === "repriced" && success;
        }
        dispatch({ type: "mined", hash, success, blockNumber: receipt.blockNumber });
        return success;
      } catch (e) {
        dispatch({ type: "error", message: describeError(e).kind === "other" ? "Could not confirm the transaction. Check the explorer before retrying." : "Error" });
        return false;
      } finally {
        await queryClient.invalidateQueries();
      }
    },
    [config, queryClient],
  );

  const reset = useCallback(() => dispatch({ type: "reset" }), []);
  return { state, run, reset, busy: isBusy(state) };
}
