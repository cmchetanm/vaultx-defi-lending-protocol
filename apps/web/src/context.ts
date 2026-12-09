import { createContext, useContext } from "react";
import type { Chain } from "viem";
import type { Deployment } from "./env";

export interface AppContext {
  deployment: Deployment;
  chain: Chain;
}

export const Ctx = createContext<AppContext | null>(null);

export function useApp(): AppContext {
  const c = useContext(Ctx);
  if (!c) throw new Error("useApp outside the app provider");
  return c;
}
