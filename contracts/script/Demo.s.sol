// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Script, console2} from "forge-std/Script.sol";
import {LendingPool} from "src/LendingPool.sol";
import {OracleAdapter} from "src/OracleAdapter.sol";
import {RiskManager} from "src/RiskManager.sol";
import {MockAggregatorV3} from "src/mocks/MockAggregatorV3.sol";

interface IMintable {
    function mint(address to, uint256 amount) external;
}

/// @notice The recorded demo, in phases, against an existing deployment manifest (deployments/<chainId>.json or
///         DEPLOYMENT_FILE). Three actors and the oracle admin act with their own keys:
///           PHASE=open       supplier supplies 20,000 USDC; borrower deposits 5 WETH and borrows 7,000 USDC;
///                            the liquidator mints USDC for later
///           PHASE=crash      the oracle admin pushes fresh prices with WETH at CRASH_PRICE_USD (default 1,700):
///                            the borrower's health factor falls below 1
///           PHASE=liquidate  the liquidator repays the largest amount the close factor allows and seizes WETH
///           PHASE=restore    fresh prices with WETH back at 2,000
///           PHASE=unwind     the borrower repays all its USDC debt and withdraws all its WETH collateral, so the
///                            next open-crash-liquidate run starts from an empty position (needs no fresh price)
///           PHASE=refresh    re-push every current price (no change): resets feed staleness before a session
///           PHASE=fund       top up the four demo accounts with gas money from the default sender
///           PHASE=status     read-only readiness check (make presenter-check): gas money, fresh prices, feed
///                            ownership and the borrower's position; reverts with NotReady if a demo would fail
///         Time between phases (interest accrual) is the caller's business: `make demo-local` warps Anvil.
/// @dev Keys: on a real network, SUPPLIER_KEY, BORROWER_KEY, LIQUIDATOR_KEY, ORACLE_KEY from the environment
///      (required). On the local chain (31337) they are always derived from Anvil's published development mnemonic
///      (accounts 0, 2, 3, 4: the same accounts as the web E2E scenario) and the environment is ignored, so testnet
///      keys in .env never leak into local runs. No key is stored in this repository.
///      Mock tokens and feeds only: this script mints test tokens and moves mock prices.
contract Demo is Script {
    /// Anvil's default, publicly documented test mnemonic. It protects nothing and is only used on chain 31337.
    string internal constant ANVIL_MNEMONIC = "test test test test test test test test test test test junk";

    struct Deployment {
        LendingPool pool;
        RiskManager risk;
        OracleAdapter oracle;
        address usdc;
        address weth;
        address wbtc;
        MockAggregatorV3 usdcFeed;
        MockAggregatorV3 wethFeed;
        MockAggregatorV3 wbtcFeed;
    }

    struct Keys {
        uint256 supplier;
        uint256 borrower;
        uint256 liquidator;
        uint256 oracle;
    }

    uint256 internal constant SUPPLY_USDC = 20_000e6;
    uint256 internal constant COLLATERAL_WETH = 5e18;
    uint256 internal constant BORROW_USDC = 7000e6;
    uint256 internal constant LIQUIDATOR_USDC = 10_000e6;

    error UnknownPhase(string phase);
    error NotLiquidatable(uint256 healthFactor);
    error MissingKey(string name);
    error NotReady(uint256 problems);

    function run() external {
        runPhase(vm.envString("PHASE"), loadDeployment(), loadKeys());
    }

    function runPhase(string memory phase, Deployment memory d, Keys memory k) public {
        bytes32 p = keccak256(bytes(phase));
        if (p == keccak256("open")) open(d, k);
        else if (p == keccak256("crash")) setPrices(d, k, vm.envOr("CRASH_PRICE_USD", uint256(1700)));
        else if (p == keccak256("liquidate")) liquidate(d, k);
        else if (p == keccak256("restore")) setPrices(d, k, 2000);
        else if (p == keccak256("unwind")) unwind(d, k);
        else if (p == keccak256("refresh")) refreshPrices(d, k);
        else if (p == keccak256("fund")) fund(k);
        else if (p == keccak256("status")) status(d, k);
        else revert UnknownPhase(phase);
        report(d, vm.addr(k.borrower));
    }

    function open(Deployment memory d, Keys memory k) public {
        address supplier = vm.addr(k.supplier);
        address borrower = vm.addr(k.borrower);

        vm.startBroadcast(k.supplier);
        IMintable(d.usdc).mint(supplier, SUPPLY_USDC);
        IERC20(d.usdc).approve(address(d.pool), SUPPLY_USDC);
        d.pool.supply(d.usdc, SUPPLY_USDC);
        vm.stopBroadcast();

        vm.startBroadcast(k.borrower);
        IMintable(d.weth).mint(borrower, COLLATERAL_WETH);
        IERC20(d.weth).approve(address(d.pool), COLLATERAL_WETH);
        d.pool.depositCollateral(d.weth, COLLATERAL_WETH, borrower);
        d.pool.borrow(d.usdc, BORROW_USDC); // limit: 5 x $2,000 x 75% = $7,500
        vm.stopBroadcast();

        vm.startBroadcast(k.liquidator);
        IMintable(d.usdc).mint(vm.addr(k.liquidator), LIQUIDATOR_USDC);
        vm.stopBroadcast();
    }

    /// Pushes a fresh round to every feed (feeds go stale after their heartbeat, e.g. after a time warp), with WETH
    /// at `wethUsd`.
    function setPrices(Deployment memory d, Keys memory k, uint256 wethUsd) public {
        (, int256 wbtc,,,) = d.wbtcFeed.latestRoundData();
        vm.startBroadcast(k.oracle);
        d.usdcFeed.setPrice(1e8);
        d.wbtcFeed.setPrice(wbtc);
        d.wethFeed.setPrice(int256(wethUsd * 1e8));
        vm.stopBroadcast();
    }

    /// Re-pushes every feed's current answer as a new round: prices unchanged, staleness reset. On a testnet the
    /// feeds go stale one hour (WETH, WBTC) or one day (USDC) after the last push; run this before a demo session.
    function refreshPrices(Deployment memory d, Keys memory k) public {
        (, int256 usdc,,,) = d.usdcFeed.latestRoundData();
        (, int256 weth,,,) = d.wethFeed.latestRoundData();
        (, int256 wbtc,,,) = d.wbtcFeed.latestRoundData();
        vm.startBroadcast(k.oracle);
        d.usdcFeed.setPrice(usdc);
        d.wethFeed.setPrice(weth);
        d.wbtcFeed.setPrice(wbtc);
        vm.stopBroadcast();
    }

    /// Tops up each demo account to DEMO_FUND_WEI (default 0.005 ETH) of gas money. Sent by the script's default
    /// sender (on Sepolia: the deployer keystore, one password prompt). Accounts already funded are skipped.
    function fund(Keys memory k) public {
        uint256 target = vm.envOr("DEMO_FUND_WEI", uint256(0.005 ether));
        address[4] memory accounts =
            [vm.addr(k.oracle), vm.addr(k.supplier), vm.addr(k.borrower), vm.addr(k.liquidator)];
        vm.startBroadcast();
        for (uint256 i; i < accounts.length; ++i) {
            uint256 balance = accounts[i].balance;
            if (balance < target) {
                (bool ok,) = payable(accounts[i]).call{value: target - balance}("");
                require(ok, "transfer failed");
            }
        }
        vm.stopBroadcast();
        for (uint256 i; i < accounts.length; ++i) {
            console2.log("demo account", accounts[i], "balance (wei)", accounts[i].balance);
        }
    }

    function liquidate(Deployment memory d, Keys memory k) public {
        address borrower = vm.addr(k.borrower);
        uint256 hf = d.pool.healthFactor(borrower);
        if (hf >= 1e18) revert NotLiquidatable(hf);
        // debt only grows, so the close-factor cap when the transaction executes is at least this amount
        uint256 repay = d.pool.debtBalanceOf(borrower, d.usdc) * d.risk.closeFactorBps() / 10_000;
        vm.startBroadcast(k.liquidator);
        IERC20(d.usdc).approve(address(d.pool), repay);
        d.pool.liquidate(borrower, d.usdc, d.weth, repay);
        vm.stopBroadcast();
    }

    /// Closes the borrower's position so the demo can run again. Without it a second `open` adds to the old
    /// position, and the crash no longer takes the health factor below 1. Mints the USDC shortfall (mock token).
    function unwind(Deployment memory d, Keys memory k) public {
        address borrower = vm.addr(k.borrower);
        uint256 debt = d.pool.debtBalanceOf(borrower, d.usdc);
        uint256 collateral = d.pool.getPosition(borrower, d.weth).collateral;
        vm.startBroadcast(k.borrower);
        if (debt > 0) {
            // interest accrues until the transaction executes; repay(max) charges exactly the debt at that time
            uint256 allowance = debt + debt / 1000 + 1;
            uint256 balance = IERC20(d.usdc).balanceOf(borrower);
            if (balance < allowance) IMintable(d.usdc).mint(borrower, allowance - balance);
            IERC20(d.usdc).approve(address(d.pool), allowance);
            d.pool.repay(d.usdc, type(uint256).max, borrower);
        }
        if (collateral > 0) d.pool.withdrawCollateral(d.weth, type(uint256).max);
        vm.stopBroadcast();
    }

    /// Read-only. One line per item; a PROBLEM is something that would make a demo step fail, a NOTE is not.
    function status(Deployment memory d, Keys memory k) public view {
        uint256 problems;
        uint256 minWei = vm.envOr("DEMO_MIN_WEI", uint256(0.001 ether));
        address[4] memory accounts =
            [vm.addr(k.oracle), vm.addr(k.supplier), vm.addr(k.borrower), vm.addr(k.liquidator)];
        string[4] memory names = ["oracle    ", "supplier  ", "borrower  ", "liquidator"];
        for (uint256 i; i < 4; ++i) {
            bool low = accounts[i].balance < minWei;
            if (low) ++problems;
            console2.log(
                string.concat(low ? "PROBLEM " : "ok      ", names[i], " ", vm.toString(accounts[i])),
                "balance (wei)",
                accounts[i].balance
            );
        }
        if (problems > 0) console2.log("        top up with: make fund-demo-sepolia (deployer keystore)");

        if (d.wethFeed.owner() != vm.addr(k.oracle)) {
            ++problems;
            console2.log(
                "PROBLEM ORACLE_KEY does not own the price feeds: crash, restore and refresh would fail"
            );
        } else {
            console2.log("ok      ORACLE_KEY owns the price feeds");
        }

        address[3] memory tokens = [d.usdc, d.weth, d.wbtc];
        string[3] memory symbols = ["USDC", "WETH", "WBTC"];
        for (uint256 i; i < 3; ++i) {
            OracleAdapter.FeedConfig memory cfg = d.oracle.feedConfig(tokens[i]);
            (,,, uint256 updatedAt,) = cfg.feed.latestRoundData();
            uint256 age = block.timestamp - updatedAt;
            try d.oracle.getPrice(tokens[i]) returns (uint256) {
                uint256 left = cfg.heartbeat - age;
                console2.log(
                    string.concat(
                        left < 15 minutes ? "NOTE    " : "ok      ", symbols[i], " price fresh; minutes left"
                    ),
                    left / 60
                );
            } catch {
                ++problems;
                console2.log(
                    string.concat("PROBLEM ", symbols[i], " price refused (stale); minutes old"), age / 60
                );
            }
        }
        if (problems > 0) console2.log("        stale prices: make refresh-prices-sepolia");

        address borrower = accounts[2];
        if (d.pool.debtBalanceOf(borrower, d.usdc) > 0 || d.pool.getPosition(borrower, d.weth).collateral > 0)
        {
            console2.log(
                "NOTE    the borrower has a position from an earlier run: make demo-sepolia STEP=unwind"
            );
        } else {
            console2.log("ok      the borrower starts with an empty position");
        }
        if (problems > 0) revert NotReady(problems);
        console2.log("READY");
    }

    function report(Deployment memory d, address borrower) public view {
        uint256 hf = d.pool.healthFactor(borrower);
        console2.log("borrower", borrower);
        console2.log("  debt (USDC, 6 decimals)", d.pool.debtBalanceOf(borrower, d.usdc));
        if (hf == type(uint256).max) console2.log("  health factor: no debt");
        else console2.log("  health factor (1e18 = 1.0)", hf);
    }

    function loadDeployment() public view returns (Deployment memory d) {
        string memory file = vm.envOr("DEPLOYMENT_FILE", string.concat(vm.toString(block.chainid), ".json"));
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/deployments/", file));
        d.pool = LendingPool(vm.parseJsonAddress(json, ".lendingPool"));
        d.risk = RiskManager(vm.parseJsonAddress(json, ".riskManager"));
        d.oracle = OracleAdapter(vm.parseJsonAddress(json, ".oracleAdapter"));
        d.usdc = vm.parseJsonAddress(json, ".assets.USDC.token");
        d.weth = vm.parseJsonAddress(json, ".assets.WETH.token");
        d.wbtc = vm.parseJsonAddress(json, ".assets.WBTC.token");
        d.usdcFeed = MockAggregatorV3(vm.parseJsonAddress(json, ".assets.USDC.feed"));
        d.wethFeed = MockAggregatorV3(vm.parseJsonAddress(json, ".assets.WETH.feed"));
        d.wbtcFeed = MockAggregatorV3(vm.parseJsonAddress(json, ".assets.WBTC.feed"));
    }

    function loadKeys() public view returns (Keys memory k) {
        k.oracle = _key("ORACLE_KEY", 0);
        k.supplier = _key("SUPPLIER_KEY", 2);
        k.borrower = _key("BORROWER_KEY", 3);
        k.liquidator = _key("LIQUIDATOR_KEY", 4);
    }

    function _key(string memory name, uint32 anvilIndex) internal view returns (uint256) {
        if (block.chainid == 31_337) return vm.deriveKey(ANVIL_MNEMONIC, anvilIndex);
        uint256 key = vm.envOr(name, uint256(0));
        if (key == 0) revert MissingKey(name);
        return key;
    }
}
