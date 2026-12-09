import { render, screen } from "@testing-library/react";
import { describe, expect, test } from "vitest";
import { App } from "./App";
import { TxStatus } from "./components/common";
import { Ctx } from "./context";
import { parseDeployment } from "./env";
import type { TxState } from "./lib/tx";
import type { Chain } from "viem";
import { foundry, sepolia } from "viem/chains";

const fixture = parseDeployment({
  chainId: 31337,
  startBlock: 0,
  admin: "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266",
  governor: "0x0165878A594ca255338adfa4d48449f69242Eb8F",
  riskManager: "0xa513E6E4b8f2a923D98304ec87F64353C4D5C853",
  oracleAdapter: "0x2279B7A0a67DB372996a5FaB50D91eAA73d2eBe6",
  treasury: "0x8A791620dd6260079BF849Dc5567aDC3F2FdC318",
  lendingPool: "0x610178dA211FEF7D417bC0e6FeD39F05609AD788",
  assets: {
    WETH: { token: "0x9fE46736679d2D9a65F0992F2272dE9f3c7fa6e0", feed: "0x5FC8d32690cc91D4c39d9d3abcBD16989F875707", decimals: 18 },
    USDC: { token: "0x5FbDB2315678afecb367f032d93F642f64180aa3", feed: "0xCf7Ed3AccA5a467e9e704C703E8D87F634fB0Fc9", decimals: 6 },
  },
  abiVersion: "1",
});

describe("app shell", () => {
  test("without a deployment it explains how to configure one, still warning about testnet", () => {
    render(<App deployment={null} />);
    expect(screen.getByRole("alert").textContent).toContain("Not audited");
    expect(screen.getByText(/No deployment is configured/)).toBeTruthy();
  });

  test("with a deployment it renders navigation and the testnet warning", () => {
    render(<App deployment={fixture} />);
    expect(screen.getAllByRole("alert")[0]?.textContent).toContain("Do not use real funds");
    for (const name of ["Markets", "Position", "Liquidations", "Activity", "Protocol"]) {
      expect(screen.getByRole("link", { name })).toBeTruthy();
    }
  });

  test("parseDeployment checksums addresses and sorts assets", () => {
    expect(fixture?.assets.map((a) => a.symbol)).toEqual(["USDC", "WETH"]);
    expect(fixture?.lendingPool).toBe("0x610178dA211FEF7D417bC0e6FeD39F05609AD788");
  });
});

const HASH = `0x${"ab".repeat(32)}` as const;

function renderTx(state: TxState, chain: Chain = foundry) {
  if (!fixture) throw new Error("fixture");
  return render(
    <Ctx.Provider value={{ deployment: fixture, chain }}>
      <TxStatus state={state} />
    </Ctx.Provider>,
  );
}

describe("transaction status", () => {
  test("every state says what happened and whether anything was sent", () => {
    const cases: [TxState, RegExp][] = [
      [{ status: "simulating", label: "Supply 1 USDC" }, /Checking/],
      [{ status: "signing", label: "x" }, /Confirm the transaction in your wallet/],
      [{ status: "pending", label: "x", hash: HASH }, /waiting to be mined/],
      [{ status: "confirmed", label: "x", hash: HASH, blockNumber: 42n }, /Confirmed in block 42/],
      [{ status: "rejected", label: "x" }, /Nothing was sent/],
      [{ status: "failed", label: "x", stage: "simulation", message: "Your debt would exceed your borrow limit." }, /Not sent: the chain would reject it\. Your debt would exceed/],
      [{ status: "failed", label: "x", stage: "reverted", message: "Reverted on-chain", hash: HASH }, /Mined but reverted/],
      [{ status: "failed", label: "x", stage: "rpc", message: "m", hash: HASH }, /Check the transaction before retrying/],
      [{ status: "replaced", label: "x", hash: HASH, replacedHash: HASH, reason: "cancelled" }, /cancelled this transaction/],
    ];
    for (const [state, text] of cases) {
      const { unmount } = renderTx(state);
      expect(screen.getByTestId("tx-status").textContent).toMatch(text);
      unmount();
    }
  });

  test("hash is always shown once sent; explorer link only where an explorer exists", () => {
    const { unmount } = renderTx({ status: "pending", label: "x", hash: HASH });
    expect(screen.getByText(HASH)).toBeTruthy();
    expect(screen.getByText("local chain: no explorer")).toBeTruthy();
    unmount();
    renderTx({ status: "pending", label: "x", hash: HASH }, sepolia);
    const link = screen.getByRole("link", { name: "View on explorer" });
    expect(link.getAttribute("href")).toBe(`https://sepolia.etherscan.io/tx/${HASH}`);
    expect(link.getAttribute("rel")).toContain("noopener");
  });
});
