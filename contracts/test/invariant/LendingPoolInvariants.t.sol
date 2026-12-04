// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {PoolFixture} from "../utils/PoolFixture.sol";
import {Handler} from "./Handler.sol";
import {LendingPool} from "src/LendingPool.sol";
import {Market} from "src/libraries/InterestLib.sol";
import {SharesLib} from "src/libraries/SharesLib.sol";
import {MockERC20} from "src/mocks/MockERC20.sol";

/// @notice Stateful invariants (docs/testing/invariants.md). Foundry calls random Handler actions with random
///         arguments; after every call the global invariants below must hold. Per-call properties are checked
///         inside the Handler and surface through `invariant_NoPerCallViolation`.
contract LendingPoolInvariantsTest is PoolFixture {
    using SharesLib for uint256;

    Handler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new Handler(
            pool,
            risk,
            oracle,
            treasuryContract,
            [usdc, weth, wbtc],
            [usdcFeed, wethFeed, wbtcFeed],
            [alice, bob, carol],
            treasurer
        );
        // feeds and tokens are owned by this test; the handler moves prices through them
        usdcFeed.transferOwnership(address(handler));
        wethFeed.transferOwnership(address(handler));
        wbtcFeed.transferOwnership(address(handler));
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](13);
        selectors[0] = Handler.supply.selector;
        selectors[1] = Handler.withdraw.selector;
        selectors[2] = Handler.depositCollateral.selector;
        selectors[3] = Handler.withdrawCollateral.selector;
        selectors[4] = Handler.borrow.selector;
        selectors[5] = Handler.repay.selector;
        selectors[6] = Handler.liquidate.selector;
        selectors[7] = Handler.warp.selector;
        selectors[8] = Handler.setPrice.selector;
        selectors[9] = Handler.sweepReserves.selector;
        selectors[10] = Handler.coverBadDebt.selector;
        selectors[11] = Handler.unauthorized.selector;
        selectors[12] = Handler.openRisky.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    // ---------------------------------------------------------------- global invariants

    /// INV-1: custody. The pool's token balance equals internal cash plus collateral, and equals the ghost
    /// sum of every inflow minus every outflow (computed from call arguments, not from storage).
    function invariant_Custody() public view {
        MockERC20[3] memory t = handler.allTokens();
        for (uint256 k; k < 3; ++k) {
            Market memory m = pool.getMarket(address(t[k]));
            uint256 bal = t[k].balanceOf(address(pool));
            assertEq(bal, m.cash + m.totalCollateral, "INV-1 balance == cash + collateral");
            assertEq(bal, handler.ghostIn(k) - handler.ghostOut(k), "INV-1 balance == ghost in - out");
        }
    }

    /// INV-2, INV-3, INV-4: per-user shares and collateral sum to the market totals; collateral also equals
    /// the ghost collateral flows.
    function invariant_SumsMatchTotals() public view {
        MockERC20[3] memory t = handler.allTokens();
        for (uint256 k; k < 3; ++k) {
            Market memory m = pool.getMarket(address(t[k]));
            uint256 supplyShares;
            uint256 debtShares;
            uint256 collateral;
            address[4] memory accounts = handler.accounts();
            for (uint256 u; u < 4; ++u) {
                (uint256 s, uint256 d, uint256 c) = _unpack(accounts[u], address(t[k]));
                supplyShares += s;
                debtShares += d;
                collateral += c;
            }
            assertEq(supplyShares, m.totalSupplyShares, "INV-2 supply shares");
            assertEq(debtShares, m.totalDebtShares, "INV-3 debt shares");
            assertEq(collateral, m.totalCollateral, "INV-4 collateral");
            assertEq(
                collateral,
                handler.ghostCollateralIn(k) - handler.ghostCollateralOut(k),
                "INV-4 ghost collateral"
            );
        }
    }

    /// INV-5: solvency. What the pool holds and is owed covers what it owes suppliers plus reserves.
    function invariant_Solvency() public view {
        MockERC20[3] memory t = handler.allTokens();
        for (uint256 k; k < 3; ++k) {
            Market memory m = pool.previewMarket(address(t[k]));
            assertGe(
                m.cash + m.totalDebtShares.toDebtAssetsUp(m.borrowIndex),
                m.totalSupplyShares.toSupplyAssetsDown(m.supplyIndex) + m.reserves,
                "INV-5 solvency"
            );
        }
    }

    /// INV-6 to INV-13 are checked per call inside the Handler.
    function invariant_NoPerCallViolation() public view {
        assertEq(handler.violations(), 0, handler.lastViolation());
    }

    // ---------------------------------------------------------------- the handler is not vacuous

    /// Drives the handler with a fixed pseudo-random sequence and requires every action to succeed at least
    /// once (including liquidations, sweeps and bad-debt cover), so the invariants above are exercised against
    /// meaningful states rather than a pool where every call reverts.
    function test_HandlerReachesEveryAction() public {
        for (uint256 i; i < 3000; ++i) {
            uint256 r = uint256(keccak256(abi.encode(i)));
            uint256 a = uint256(keccak256(abi.encode(r)));
            uint256 b = uint256(keccak256(abi.encode(a)));
            uint256 c = uint256(keccak256(abi.encode(b)));
            uint256 op = r % 42;
            if (op < 5) handler.supply(a, b, c);
            else if (op < 8) handler.withdraw(a, b, c);
            else if (op < 13) handler.depositCollateral(a, b, c, r);
            else if (op < 15) handler.withdrawCollateral(a, b, c);
            else if (op < 22) handler.borrow(a, b, c);
            else if (op < 25) handler.repay(a, b, c, r);
            else if (op < 31) handler.liquidate(a, b, c, r);
            else if (op < 33) handler.warp(a);
            else if (op < 37) handler.setPrice(a, b);
            else if (op < 38) handler.sweepReserves(a, b);
            else if (op < 39) handler.coverBadDebt(a, b);
            else if (op < 40) handler.unauthorized(a);
            else handler.openRisky(a, b);
        }
        string[13] memory names = [
            "supply",
            "withdraw",
            "deposit",
            "withdrawCollateral",
            "borrow",
            "repay",
            "liquidate",
            "warp",
            "price",
            "sweep",
            "cover",
            "unauthorized",
            "openRisky"
        ];
        emit log_named_uint(
            "cover: BorrowerHasCollateral", handler.coverReverts(LendingPool.BorrowerHasCollateral.selector)
        );
        emit log_named_uint("cover: NoDebt", handler.coverReverts(LendingPool.NoDebt.selector));
        emit log_named_uint(
            "cover: InsufficientReserves", handler.coverReverts(LendingPool.InsufficientReserves.selector)
        );
        emit log_named_uint("liquidations", handler.ok(6));
        emit log_named_uint("risky positions opened", handler.ok(12));
        for (uint256 i; i < 13; ++i) {
            assertGt(handler.ok(i), 0, string.concat("never succeeded: ", names[i]));
        }
        assertEq(handler.violations(), 0, handler.lastViolation());
        invariant_Custody();
        invariant_SumsMatchTotals();
        invariant_Solvency();
    }

    function _unpack(address user, address asset) internal view returns (uint256, uint256, uint256) {
        return (
            pool.getPosition(user, asset).supplyShares,
            pool.getPosition(user, asset).debtShares,
            pool.getPosition(user, asset).collateral
        );
    }
}
