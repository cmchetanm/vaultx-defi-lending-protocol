// The roadmap's end-to-end scenario against the whole local stack (run.sh with E2E_STACK=full): Anvil, a fresh
// deployment, the real indexer, job worker and read API on their own Postgres database, and the web app.
// Three people use the UI in separate browser contexts, each with its own mock wallet (Anvil accounts 2, 3, 4):
// a supplier, a borrower and a liquidator. Account 0 is the operator (oracle admin, guardian, risk manager); its
// actions go straight to the RPC, as they would from a multisig or script. Every transaction is real and mined
// by Anvil; chain manipulation (time, reorgs, mempool ordering) uses Anvil's test RPC methods.
//
// The tests run in order and share state. Failure cases follow the happy path; the backend outage is last
// because it stops the indexer for good.

import { expect, test, type Browser, type Locator, type Page } from "@playwright/test";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { createPublicClient, createTestClient, createWalletClient, http, parseGwei, type Abi, type Address } from "viem";
import { foundry } from "viem/chains";
import { erc20Abi, lendingPoolAbi, mockFeedAbi, riskManagerAbi } from "../src/generated/abis";
import { formatAmount } from "../src/lib/format";

const RPC = process.env.E2E_RPC_URL ?? "http://127.0.0.1:8546";
const client = createPublicClient({ chain: foundry, transport: http(RPC) });
const anvil = createTestClient({ chain: foundry, mode: "anvil", transport: http(RPC) });
const manifest = JSON.parse(readFileSync(process.env.E2E_MANIFEST ?? "e2e/.run/deployment.json", "utf8")) as {
  lendingPool: Address;
  riskManager: Address;
  assets: Record<string, { token: Address; feed: Address }>;
};
const pool = manifest.lendingPool;
function asset(symbol: string) {
  const a = manifest.assets[symbol];
  if (!a) throw new Error(`${symbol} missing from the deployment manifest`);
  return a;
}
// Anvil's well-known dev accounts (public test mnemonic; the same list as src/wagmi.ts, which needs Vite to load)
const OPERATOR: Address = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"; // 0
const SUPPLIER: Address = "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC"; // 2
const BORROWER: Address = "0x90F79bf6EB2c4f870365E785982E1f101E93b906"; // 3
const LIQUIDATOR: Address = "0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65"; // 4
const USD8 = (usd: bigint) => usd * 10n ** 8n; // mock feeds have 8 decimals

/** Operator transaction straight to the RPC. With automine off it only enters the mempool. */
async function operator(address: Address, abi: Abi, functionName: string, args: readonly unknown[], opts: { wait?: boolean; tip?: bigint } = {}) {
  const w = createWalletClient({ account: OPERATOR, chain: foundry, transport: http(RPC) });
  const fees = opts.tip ? { maxPriorityFeePerGas: opts.tip, maxFeePerGas: opts.tip + parseGwei("50") } : {};
  // eslint-disable-next-line @typescript-eslint/no-explicit-any -- test helper over several ABIs
  const hash = await w.writeContract({ address, abi, functionName, args, ...fees } as any);
  if (opts.wait === false) return hash;
  const r = await client.waitForTransactionReceipt({ hash });
  expect(r.status, `${functionName} by the operator`).toBe("success");
  return hash;
}
const setPrice = (symbol: string, usd: bigint) => operator(asset(symbol).feed, mockFeedAbi, "setPrice", [USD8(usd)]);

let supplier: Page;
let borrower: Page;
let liquidator: Page;

async function open(browser: Browser, n: number): Promise<Page> {
  const ctx = await browser.newContext();
  const page = await ctx.newPage();
  await page.goto(`/?e2eAccount=${n}#/markets`);
  await page.getByRole("button", { name: "Connect Mock Connector" }).click();
  await expect(page.getByRole("button", { name: "Disconnect" })).toBeVisible();
  return page;
}

/** Switch route in place: a full navigation would reload the app and drop the wallet chosen by ?e2eAccount. */
async function go(page: Page, route: string) {
  await page.evaluate((r) => {
    window.location.hash = `#/${r}`;
  }, route);
  await expect(page.locator("main")).toBeVisible();
}

/** The value next to a label in the Protocol page's key-value list. */
const kv = (page: Page, label: string): Locator => page.locator("dl.kv > div", { has: page.locator("dt", { hasText: label }) }).locator("dd");

const panel = (page: Page, symbol: string): Locator => page.getByRole("region", { name: `${symbol} actions` });

async function settled(p: Locator, status: "confirmed" | "failed" = "confirmed") {
  const s = p.getByTestId("tx-status");
  await expect(s).toHaveAttribute("data-status", status);
  await expect(s).toContainText(/0x[0-9a-f]{64}/); // the hash is always shown
}

async function openMarket(page: Page, symbol: string, action: "Supply" | "Borrow") {
  await go(page, "markets");
  await page.getByTestId(`market-${symbol}`).getByRole("button", { name: action }).click();
  await expect(panel(page, symbol)).toBeVisible();
}

async function faucet(page: Page, symbol: string) {
  await panel(page, symbol).getByRole("button", { name: `Get test ${symbol}` }).click();
  await settled(panel(page, symbol));
}

async function act(page: Page, symbol: string, tab: string, amount: string, approve: boolean) {
  const p = panel(page, symbol);
  await p.getByRole("tab", { name: tab, exact: true }).click();
  await p.getByLabel(`Amount in ${symbol}`).fill(amount);
  if (approve) {
    await p.getByRole("button", { name: /^Approve/ }).click();
    await settled(p);
  }
  await p.locator(".actions").getByRole("button", { name: tab, exact: true }).click();
  await settled(p);
}

const debtOf = (user: Address, symbol: string) =>
  client.readContract({ address: pool, abi: lendingPoolAbi, functionName: "debtBalanceOf", args: [user, asset(symbol).token] });
const suppliedOf = (user: Address, symbol: string) =>
  client.readContract({ address: pool, abi: lendingPoolAbi, functionName: "supplyBalanceOf", args: [user, asset(symbol).token] });

test.describe.configure({ mode: "serial" });

test.beforeAll(async ({ browser }) => {
  supplier = await open(browser, 2);
  borrower = await open(browser, 3);
  liquidator = await open(browser, 4);
});

test.afterAll(async () => {
  await anvil.setAutomine(true).catch(() => undefined); // never leave the chain stalled for a later run
});

// --------------------------------------------------------------------------------------------- happy path

test("1. markets come from the deployment and are read live from the chain", async () => {
  for (const s of ["USDC", "WBTC", "WETH"]) await expect(supplier.getByTestId(`market-${s}`)).toBeVisible();
  await expect(supplier.getByTestId("market-WETH")).toContainText("$2,000");
  await expect(supplier.locator(".badge-live").first()).toContainText(/on-chain · block \d+/);
  await expect(supplier.getByRole("button", { name: "Disconnect" })).toBeVisible();
});

test("2. the supplier supplies 10,000 USDC", async () => {
  await openMarket(supplier, "USDC", "Supply");
  await faucet(supplier, "USDC");
  await act(supplier, "USDC", "Supply", "10000", true);
  expect(await suppliedOf(SUPPLIER, "USDC")).toBeGreaterThanOrEqual(9_999_999_999n); // rounding favours the pool
});

test("3. the borrower deposits 5 WETH and borrows 7,000 USDC (limit 7,500)", async () => {
  await openMarket(borrower, "WETH", "Supply");
  await faucet(borrower, "WETH");
  await act(borrower, "WETH", "Deposit collateral", "5", true);
  await openMarket(borrower, "USDC", "Borrow");
  await act(borrower, "USDC", "Borrow", "7000", false);
  expect(await debtOf(BORROWER, "USDC")).toBeGreaterThanOrEqual(7_000_000_000n);
});

test("4. after 90 days, debt and supply have grown and the UI shows the on-chain values", async () => {
  const debtBefore = await debtOf(BORROWER, "USDC");
  const supplyBefore = await suppliedOf(SUPPLIER, "USDC");
  await anvil.increaseTime({ seconds: 90 * 24 * 3600 });
  await anvil.mine({ blocks: 1 });
  // feeds would be stale after the jump: the operator pushes fresh prices, as a keeper would
  await setPrice("USDC", 1n);
  await setPrice("WETH", 2_000n);
  await setPrice("WBTC", 60_000n);

  const debt = await debtOf(BORROWER, "USDC");
  const supplied = await suppliedOf(SUPPLIER, "USDC");
  expect(debt).toBeGreaterThan(debtBefore + 50_000_000n); // ~3.5% APR on 7,000 for a quarter: ~60 USDC
  expect(supplied).toBeGreaterThan(supplyBefore + 40_000_000n); // the same interest less the reserve factor
  expect(supplied - supplyBefore).toBeLessThan(debt - debtBefore); // reserves take their cut

  // no new blocks are mined between the reads above and the pages below, so the values must match exactly
  await go(borrower, "position");
  await expect(borrower.getByTestId("position-USDC")).toContainText(formatAmount(debt, 6));
  await go(supplier, "position");
  await expect(supplier.getByTestId("position-USDC")).toContainText(formatAmount(supplied, 6));
});

test("5. WETH falls to $1,700 and the borrower's position becomes liquidatable", async () => {
  await setPrice("WETH", 1_700n); // 5 x 1,700 x 80% = 6,800 < ~7,060 of debt
  const hf = await client.readContract({ address: pool, abi: lendingPoolAbi, functionName: "healthFactor", args: [BORROWER] });
  expect(hf).toBeLessThan(10n ** 18n);
  await go(borrower, "position");
  await expect(borrower.getByTestId("health-card").locator(".hf-error")).toBeVisible();
});

test("6. the liquidator repays half the debt through the UI and receives WETH with the bonus", async () => {
  await openMarket(liquidator, "USDC", "Supply");
  await faucet(liquidator, "USDC");
  await go(liquidator, "liquidations");
  await liquidator.getByLabel("Borrower address").fill(BORROWER);
  await expect(liquidator.locator(".hf-error").first()).toBeVisible();
  await liquidator.getByRole("button", { name: "Max" }).click(); // close factor: 50%
  await expect(liquidator.getByText("Token allowance too low. Approve first.")).toBeVisible();
  await liquidator.getByRole("button", { name: "Approve USDC" }).click();
  await expect(liquidator.getByTestId("tx-status")).toHaveAttribute("data-status", "confirmed");
  await expect(liquidator.getByTestId("liq-quote")).toContainText("receive");
  const before = await debtOf(BORROWER, "USDC");
  const wethOf = (a: Address) => client.readContract({ address: asset("WETH").token, abi: erc20Abi, functionName: "balanceOf", args: [a] });
  const wethBefore = await wethOf(LIQUIDATOR);
  await liquidator.getByRole("button", { name: "Liquidate", exact: true }).click();
  await expect(liquidator.getByTestId("tx-status")).toHaveAttribute("data-status", "confirmed");
  const after = await debtOf(BORROWER, "USDC");
  expect(after).toBeLessThan(before / 2n + 1_000_000n); // about half repaid (plus a block of interest)
  const repaidUsd = (before - after) / 10n ** 6n;
  const seized = (await wethOf(LIQUIDATOR)) - wethBefore; // the protocol fee comes out of the bonus
  expect(seized * 1_700n / 10n ** 18n).toBeGreaterThan(repaidUsd); // more value received than repaid
  expect(seized * 1_700n / 10n ** 18n).toBeLessThanOrEqual(repaidUsd * 105n / 100n); // at most the 5% bonus
  const hf = await client.readContract({ address: pool, abi: lendingPoolAbi, functionName: "healthFactor", args: [BORROWER] });
  expect(hf).toBeGreaterThan(10n ** 18n); // the bonus is below the margin, so liquidation restored health
});

test("7. the indexer records it all: activity, the liquidation, and a clean reconciliation", async () => {
  await go(borrower, "activity");
  const rows = borrower.getByTestId("activity-row");
  for (const label of ["Deposited collateral", "Borrowed", "Liquidated: debt repaid", "Liquidated: collateral seized"]) {
    await expect(rows.filter({ hasText: label }).first()).toBeVisible({ timeout: 30_000 });
  }
  await expect(borrower.locator(".badge-fresh")).toContainText(/indexed · block \d+/);

  await go(liquidator, "liquidations");
  const recent = liquidator.locator("section", { has: liquidator.getByRole("heading", { name: "Recent liquidations" }) });
  await expect(recent.locator("tbody tr")).toHaveCount(1, { timeout: 30_000 });

  // the worker reconciles on a schedule (every 3 s here): projections must match the contract views
  await go(liquidator, "admin");
  await expect(liquidator.getByText(/matches chain at block \d+/)).toBeVisible({ timeout: 30_000 });
  await expect(kv(liquidator, "Reorgs handled")).toHaveText("0");
});

// ------------------------------------------------------------------------------------------- failure cases

test("8. RPC outage: the UI says so, keeps the last values, and recovers by itself", async () => {
  const rpcHost = new URL(RPC).host;
  const isRpc = (url: URL) => url.host === rpcHost;
  await go(supplier, "markets");
  await expect(supplier.getByTestId("market-USDC")).toBeVisible();
  await supplier.route(isRpc, (route) => route.abort("connectionrefused"));
  await expect(supplier.getByText("The chain RPC is not responding.")).toBeVisible();
  await expect(supplier.getByText(/Values shown are from block \d+/)).toBeVisible();
  await expect(supplier.getByTestId("market-USDC")).toBeVisible(); // last good values stay on screen
  await supplier.unroute(isRpc);
  await expect(supplier.getByText("The chain RPC is not responding.")).toBeHidden({ timeout: 30_000 });
});

test("9. oracle outage: price-dependent actions stop with an explanation; price-free ones still work", async () => {
  await operator(asset("WETH").feed, mockFeedAbi, "setShouldRevert", [true]);
  try {
    await openMarket(borrower, "USDC", "Borrow");
    await expect(borrower.getByTestId("market-WETH")).toContainText("unavailable");
    await panel(borrower, "USDC").getByLabel("Amount in USDC").fill("10");
    await expect(panel(borrower, "USDC").getByText(/A price your account needs is unavailable/)).toBeVisible();
    // withdrawing supply needs no price (collateral is separate from supply, ADR-0005)
    await go(supplier, "position");
    await supplier.getByTestId("position-USDC").getByRole("button", { name: "Withdraw" }).click();
    await act(supplier, "USDC", "Withdraw", "100", false);
  } finally {
    await operator(asset("WETH").feed, mockFeedAbi, "setShouldRevert", [false]);
  }
  await go(borrower, "markets");
  await expect(borrower.getByTestId("market-WETH")).toContainText("$1,700");
});

test("10. pause during a borrow: the guardian's pause is mined first and the borrow reverts on-chain", async () => {
  await openMarket(supplier, "WETH", "Supply");
  await faucet(supplier, "WETH");
  await act(supplier, "WETH", "Deposit collateral", "1", true);
  await openMarket(supplier, "USDC", "Borrow");
  const p = panel(supplier, "USDC");
  await p.getByLabel("Amount in USDC").fill("100");
  const usdc = asset("USDC").token;

  await anvil.setAutomine(false);
  try {
    await p.locator(".actions").getByRole("button", { name: "Borrow", exact: true }).click(); // simulation passes
    await expect(p.getByTestId("tx-status")).toHaveAttribute("data-status", "pending");
    // the guardian reacts with a higher tip; Anvil orders the block by fee, like a real builder
    await operator(manifest.riskManager, riskManagerAbi, "pauseBorrow", [usdc], { wait: false, tip: parseGwei("20") });
    await anvil.mine({ blocks: 1 });
  } finally {
    await anvil.setAutomine(true);
  }
  await settled(p, "failed");
  await expect(p.getByTestId("tx-status")).toContainText("Mined but reverted.");
  expect(await debtOf(SUPPLIER, "USDC")).toBe(0n);
  expect(await client.readContract({ address: manifest.riskManager, abi: riskManagerAbi, functionName: "borrowPaused", args: [usdc] })).toBe(true);

  // the UI now refuses before signing, then works again once the risk manager unpauses
  await p.getByLabel("Amount in USDC").fill("101");
  await expect(p.getByText(/paused/i).first()).toBeVisible();
  await operator(manifest.riskManager, riskManagerAbi, "unpauseBorrow", [usdc]);
  await openMarket(supplier, "USDC", "Borrow");
  await act(supplier, "USDC", "Borrow", "100", false);
  expect(await debtOf(SUPPLIER, "USDC")).toBeGreaterThanOrEqual(100_000_000n);
});

test("11. a reorg removes an indexed transaction from history, and the indexer counts it", async () => {
  await go(supplier, "activity");
  const rows = supplier.getByTestId("activity-row");
  await expect(rows.filter({ hasText: "Borrowed" })).toHaveCount(1, { timeout: 30_000 }); // caught up with test 10
  const before = await rows.count();

  const snapshot = await anvil.snapshot();
  await openMarket(supplier, "USDC", "Supply");
  await act(supplier, "USDC", "Supply", "100", true);
  await go(supplier, "activity");
  await expect(rows).toHaveCount(before + 1, { timeout: 30_000 }); // indexed (0 confirmations locally)

  await anvil.revert({ id: snapshot }); // drop those blocks...
  await anvil.mine({ blocks: 5 }); // ...and build a longer chain without them
  await expect(rows).toHaveCount(before, { timeout: 30_000 });
  await go(supplier, "admin");
  await expect(kv(supplier, "Reorgs handled")).toHaveText("1", { timeout: 30_000 });
  await expect(supplier.getByText(/matches chain at block \d+/)).toBeVisible({ timeout: 30_000 });
});

test("12. backend outage: history is marked stale while balances and actions stay live", async () => {
  writeFileSync("e2e/.run/stop-indexer", ""); // run.sh stops the indexer process (the API stays up)
  await expect.poll(() => existsSync("e2e/.run/stop-indexer"), { timeout: 10_000 }).toBe(false);
  await anvil.mine({ blocks: 1 });
  await go(borrower, "activity");
  await expect(borrower.locator(".badge-stale")).toContainText("stale", { timeout: 30_000 });
  await expect(borrower.getByText(/The indexer is behind the chain/)).toBeVisible();
  await expect(borrower.getByTestId("activity-row").first()).toBeVisible(); // the last indexed history is still shown
  // the chain-backed pages are unaffected: a repay goes through
  await go(borrower, "position");
  await expect(borrower.locator(".badge-live")).toContainText(/on-chain · block \d+/);
  await borrower.getByTestId("position-USDC").getByRole("button", { name: "Repay" }).click();
  await act(borrower, "USDC", "Repay", "100", true);
});
