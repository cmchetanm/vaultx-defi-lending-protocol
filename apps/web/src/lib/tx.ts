// Transaction lifecycle as a pure reducer (unit-tested); useTx drives it with wagmi actions.
//
//   idle -> simulating -> signing -> pending -> confirmed
//                 \           \          \--> failed (reverted on-chain)
//                  \           \          \-> replaced (wallet sped up / replaced / cancelled it)
//                   \           \-> rejected (user declined) | failed (wallet/RPC error)
//                    \-> failed (simulation: the chain would revert; nothing was sent)

export type FailStage = "simulation" | "wallet" | "reverted" | "rpc";

export type TxState =
  | { status: "idle" }
  | { status: "simulating"; label: string }
  | { status: "signing"; label: string }
  | { status: "pending"; label: string; hash: `0x${string}` }
  | { status: "confirmed"; label: string; hash: `0x${string}`; blockNumber: bigint; repricedFrom?: `0x${string}` }
  | {
      status: "replaced";
      label: string;
      hash: `0x${string}`;
      replacedHash: `0x${string}`;
      reason: "replaced" | "cancelled";
    }
  | { status: "rejected"; label: string }
  | { status: "failed"; label: string; stage: FailStage; message: string; hash?: `0x${string}` };

export type TxEvent =
  | { type: "start"; label: string }
  | { type: "simulated" }
  | { type: "submitted"; hash: `0x${string}` }
  | { type: "mined"; hash: `0x${string}`; success: boolean; blockNumber: bigint }
  | {
      type: "replacement";
      oldHash: `0x${string}`;
      newHash: `0x${string}`;
      reason: "replaced" | "repriced" | "cancelled";
      success: boolean;
      blockNumber: bigint;
    }
  | { type: "rejected" }
  | { type: "error"; message: string }
  | { type: "reset" };

export const idle: TxState = { status: "idle" };

export const isBusy = (s: TxState): boolean =>
  s.status === "simulating" || s.status === "signing" || s.status === "pending";

export function txReducer(state: TxState, ev: TxEvent): TxState {
  if (ev.type === "reset") return isBusy(state) ? state : idle; // never forget an in-flight transaction
  if (ev.type === "start") return isBusy(state) ? state : { status: "simulating", label: ev.label };
  switch (state.status) {
    case "simulating":
      if (ev.type === "simulated") return { status: "signing", label: state.label };
      if (ev.type === "error") return { status: "failed", label: state.label, stage: "simulation", message: ev.message };
      return state;
    case "signing":
      if (ev.type === "submitted") return { status: "pending", label: state.label, hash: ev.hash };
      if (ev.type === "rejected") return { status: "rejected", label: state.label };
      if (ev.type === "error") return { status: "failed", label: state.label, stage: "wallet", message: ev.message };
      return state;
    case "pending":
      if (ev.type === "mined" && ev.hash === state.hash) {
        return ev.success
          ? { status: "confirmed", label: state.label, hash: ev.hash, blockNumber: ev.blockNumber }
          : { status: "failed", label: state.label, stage: "reverted", message: "Reverted on-chain", hash: ev.hash };
      }
      if (ev.type === "replacement" && ev.oldHash === state.hash) {
        if (ev.reason === "repriced") {
          // same call with a different fee: its outcome is this call's outcome
          return ev.success
            ? { status: "confirmed", label: state.label, hash: ev.newHash, blockNumber: ev.blockNumber, repricedFrom: ev.oldHash }
            : { status: "failed", label: state.label, stage: "reverted", message: "Reverted on-chain", hash: ev.newHash };
        }
        return { status: "replaced", label: state.label, hash: ev.newHash, replacedHash: ev.oldHash, reason: ev.reason };
      }
      if (ev.type === "error") {
        // the receipt could not be fetched: the transaction may still be mined; keep its hash visible
        return { status: "failed", label: state.label, stage: "rpc", message: ev.message, hash: state.hash };
      }
      return state;
    default:
      return state;
  }
}
