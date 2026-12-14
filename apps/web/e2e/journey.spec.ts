// One user's journey through the real UI against a fresh local deployment (see run.sh). The wallet is wagmi's
// mock connector backed by Anvil's unlocked account 0; every transaction is real and mined by Anvil.
// The indexer API is deliberately not running: on-chain features must work without it.

import { expect, test, type Locator, type Page } from "@playwright/test";
import { createPublicClient, createWalletClient, http, parseUnits, type Address } from "viem";
import { foundry } from "viem/chains";
import { readFileSync } from "node:fs";
import { formatHealth } from "../src/lib/format";
import { erc20Abi, lendingPoolAbi, mockFeedAbi } from "../src/generated/abis";

const ME: Address = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";
const RPC = process.env.E2E_RPC_URL ?? "http://127.0.0.1:8546";
const client = createPublicClient({ chain: foundry, transport: http(RPC) });
const manifest = JSON.parse(readFileSync(process.env.E2E_MANIFEST ?? "e2e/.run/deployment.json", "utf8")) as {
  lendingPool: Address;
  assets: Record<string, { token: Address; feed: Address }>;
};
const pool = manifest.lendingPool;
function asset(symbol: string) {
  const a = manifest.assets[symbol];
  if (!a) throw new Error(`${symbol} missing from the deployment manifest`);
  return a;
}

test.describe.configure({ mode: "serial" });
let page: Page;

test.beforeAll(async ({ browser }) => {
  page = await browser.newPage();
  await page.goto("/");
});

const panel = (symbol: string): Locator => page.getByRole("region", { name: `${symbol} actions` });

async function confirmed(p: Locator) {
  const status = p.getByTestId("tx-status");
  await expect(status).toHaveAttribute("data-status", "confirmed");
  await expect(status).toContainText(/0x[0-9a-f]{64}/); // the hash is always shown
}

async function openMarket(symbol: string, action: "Supply" | "Borrow") {
  await page.goto("/#/markets");
  await page.getByTestId(`market-${symbol}`).getByRole("button", { name: action }).click();
  await expect(panel(symbol)).toBeVisible();
}

async function act(symbol: string, tab: string, amount: string, approve: boolean) {
  const p = panel(symbol);
  await p.getByRole("tab", { name: tab, exact: true }).click();
  await p.getByLabel(`Amount in ${symbol}`).fill(amount);
  if (approve) {
    await p.getByRole("button", { name: /^Approve/ }).click();
    await confirmed(p);
  }
  await p.locator(".actions").getByRole("button", { name: tab, exact: true }).click();
  await confirmed(p);
}

test("shows the testnet warning and live markets read from the chain", async () => {
  await expect(page.getByRole("alert").first()).toContainText("Not audited");
  for (const s of ["USDC", "WBTC", "WETH"]) await expect(page.getByTestId(`market-${s}`)).toBeVisible();
  await expect(page.getByTestId("market-WETH")).toContainText("$2,000");
  await expect(page.locator(".badge-live").first()).toContainText(/on-chain · block \d+/);
});

test("connects the wallet", async () => {
  await page.getByRole("button", { name: "Connect Mock Connector" }).click();
  await expect(page.getByRole("button", { name: "Disconnect" })).toBeVisible();
});

test("faucet, approve exactly, then supply USDC", async () => {
  await openMarket("USDC", "Supply");
  await panel("USDC").getByRole("button", { name: "Get test USDC" }).click();
  await confirmed(panel("USDC"));
  await act("USDC", "Supply", "5000", true);
  const allowance = await client.readContract({
    address: asset("USDC").token,
    abi: [{ type: "function", name: "allowance", stateMutability: "view", inputs: [{ type: "address" }, { type: "address" }], outputs: [{ type: "uint256" }] }],
    functionName: "allowance",
    args: [ME, pool],
  });
  expect(allowance).toBe(0n); // the exact approval was fully used: no lingering allowance
});

test("deposits WETH collateral", async () => {
  await openMarket("WETH", "Supply");
  await panel("WETH").getByRole("button", { name: "Get test WETH" }).click();
  await confirmed(panel("WETH"));
  await act("WETH", "Deposit collateral", "5", true);
});

test("refuses an over-limit borrow before signing, then borrows with a health preview", async () => {
  await openMarket("USDC", "Borrow");
  const p = panel("USDC");
  await p.getByLabel("Amount in USDC").fill("6000"); // within the $7,500 limit (5 WETH x $2,000 x 75%), above 5,000 liquidity
  await expect(p.getByText("Not enough liquidity in the market.")).toBeVisible();
  await expect(p.locator(".actions").getByRole("button", { name: "Borrow", exact: true })).toBeDisabled();
  await p.getByLabel("Amount in USDC").fill("1000");
  await expect(p.getByTestId("hf-preview")).toContainText("∞ →");
  await expect(p.getByTestId("hf-preview")).toContainText("estimate");
  await p.locator(".actions").getByRole("button", { name: "Borrow", exact: true }).click();
  await confirmed(p);
});

test("position page shows the on-chain health factor", async () => {
  await page.goto("/#/position");
  const hf = await client.readContract({ address: pool, abi: lendingPoolAbi, functionName: "healthFactor", args: [ME] });
  await expect(page.getByTestId("health-card")).toContainText(formatHealth(hf));
  await expect(page.getByTestId("position-USDC")).toContainText("1,000");
  await expect(page.getByTestId("position-WETH")).toContainText("5");
});

test("borrow limit is enforced by the preview", async () => {
  await openMarket("USDC", "Borrow");
  const p = panel("USDC");
  await p.getByRole("tab", { name: "Withdraw collateral" }).click();
  await p.getByLabel("Amount in USDC").fill("1"); // USDC is not my collateral
  await expect(p.getByText("Amount exceeds your collateral.")).toBeVisible();
  await page.goto("/#/markets");
  await page.getByTestId("market-WETH").getByRole("button", { name: "Supply" }).click();
  const w = panel("WETH");
  await w.getByRole("tab", { name: "Withdraw collateral" }).click();
  await w.getByLabel("Amount in WETH").fill("4.5"); // leaves $1,000 collateral: limit $750 < $1,000 debt
  await expect(w.getByText("This would put your debt above your borrow limit.")).toBeVisible();
  await expect(w.locator(".actions").getByRole("button", { name: "Withdraw collateral", exact: true })).toBeDisabled();
});

test("repays all debt with Max (exact repayment, no dust left)", async () => {
  await page.goto("/#/position");
  await page.getByTestId("position-USDC").getByRole("button", { name: "Repay" }).click();
  const p = panel("USDC");
  await p.getByRole("button", { name: "Max" }).click();
  await expect(p.getByLabel("Amount in USDC")).toHaveValue("Max");
  await p.getByRole("button", { name: /^Approve/ }).click();
  await confirmed(p);
  await p.locator(".actions").getByRole("button", { name: "Repay", exact: true }).click();
  await confirmed(p);
  const debt = await client.readContract({ address: pool, abi: lendingPoolAbi, functionName: "debtBalanceOf", args: [ME, asset("USDC").token] });
  expect(debt).toBe(0n);
});

test("a healthy account cannot be liquidated", async () => {
  await page.goto("/#/liquidations");
  await page.getByLabel("Borrower address").fill(ME);
  await expect(page.getByText("healthy, cannot be liquidated")).toBeVisible();
});

test("liquidates an underwater account through the UI", async () => {
  // Borrower: Anvil account 1 (unlocked), set up directly over RPC
  const BORROWER: Address = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8";
  const send = async (account: Address, address: Address, abi: typeof erc20Abi | typeof lendingPoolAbi | typeof mockFeedAbi, functionName: string, args: readonly unknown[]) => {
    const w = createWalletClient({ account, chain: foundry, transport: http(RPC) });
    // eslint-disable-next-line @typescript-eslint/no-explicit-any -- test helper over several ABIs
    const hash = await w.writeContract({ address, abi, functionName, args } as any);
    const r = await client.waitForTransactionReceipt({ hash });
    expect(r.status).toBe("success");
  };
  const weth = asset("WETH");
  const usdc = asset("USDC");
  await send(BORROWER, weth.token, erc20Abi, "mint", [BORROWER, parseUnits("2", 18)]);
  await send(BORROWER, weth.token, erc20Abi, "approve", [pool, parseUnits("2", 18)]);
  await send(BORROWER, pool, lendingPoolAbi, "depositCollateral", [weth.token, parseUnits("2", 18), BORROWER]);
  await send(BORROWER, pool, lendingPoolAbi, "borrow", [usdc.token, parseUnits("2900", 6)]); // limit $3,000
  await send(ME, weth.feed, mockFeedAbi, "setPrice", [1_700n * 10n ** 8n]); // $3,400 x 80% = $2,720 < $2,900

  await page.goto("/#/liquidations");
  await page.getByLabel("Borrower address").fill(BORROWER);
  await expect(page.locator(".hf-error").first()).toBeVisible(); // health factor below 1
  await page.getByRole("button", { name: "Max" }).click(); // close factor: 50% of the debt
  await expect(page.getByLabel("Repay amount")).toHaveValue(/^1450(\.\d+)?$/); // plus a few seconds of interest
  await expect(page.getByText("Token allowance too low. Approve first.")).toBeVisible(); // simulation explains
  await page.getByRole("button", { name: "Approve USDC" }).click();
  await expect(page.getByTestId("tx-status")).toHaveAttribute("data-status", "confirmed");
  await expect(page.getByTestId("liq-quote")).toContainText("repay 1,450 USDC, receive");
  const before = await client.readContract({ address: pool, abi: lendingPoolAbi, functionName: "debtBalanceOf", args: [BORROWER, usdc.token] });
  await page.getByRole("button", { name: "Liquidate", exact: true }).click();
  await expect(page.getByTestId("tx-status")).toHaveAttribute("data-status", "confirmed");
  const after = await client.readContract({ address: pool, abi: lendingPoolAbi, functionName: "debtBalanceOf", args: [BORROWER, usdc.token] });
  expect(before - after).toBeGreaterThanOrEqual(1_449_999_999n); // ~1,450 USDC of debt repaid
  await send(ME, weth.feed, mockFeedAbi, "setPrice", [2_000n * 10n ** 8n]);
});

test("with the indexer API down, history explains itself and on-chain pages keep working", async () => {
  await page.goto("/#/activity");
  await expect(page.getByText(/Activity is unavailable/)).toBeVisible();
  await page.goto("/#/markets");
  await expect(page.getByTestId("market-USDC")).toBeVisible();
});

test("a stale oracle blocks price-dependent actions with an explanation", async () => {
  // WETH's feed heartbeat is 1 hour: move time past it without a price update
  await client.request({ method: "evm_increaseTime" as never, params: [3_700] as never });
  await client.request({ method: "evm_mine" as never, params: [] as never });
  await page.goto("/#/markets");
  await expect(page.getByTestId("market-WETH")).toContainText("unavailable");
  await expect(page.getByText(/A price is unavailable: its feed is stale or invalid/)).toBeVisible();
  await page.getByTestId("market-USDC").getByRole("button", { name: "Borrow" }).click();
  const p = panel("USDC");
  await p.getByLabel("Amount in USDC").fill("10");
  await expect(p.getByText(/A price your account needs is unavailable/)).toBeVisible();
});
