// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {LendingPool} from "src/LendingPool.sol";
import {OracleAdapter} from "src/OracleAdapter.sol";
import {ProtocolTreasury} from "src/ProtocolTreasury.sol";
import {RiskManager} from "src/RiskManager.sol";
import {ILendingPool} from "src/interfaces/ILendingPool.sol";
import {IRiskManager} from "src/interfaces/IRiskManager.sol";
import {HealthLib} from "src/libraries/HealthLib.sol";
import {Market} from "src/libraries/InterestLib.sol";
import {MathLib} from "src/libraries/MathLib.sol";
import {MockAggregatorV3} from "src/mocks/MockAggregatorV3.sol";
import {MockERC20} from "src/mocks/MockERC20.sol";

/// @notice Stateful fuzzing handler for LendingPool (docs/testing/invariants.md).
///
/// Ghost accounting is independent of pool storage: every token that enters or leaves the pool through the
/// handler is added up here from call arguments and return values, never from the totals being checked.
/// Per-call properties (INV-6 to INV-13) are checked inline and counted in `violations`; the invariant test
/// requires that count to stay zero, and `lastViolation` names the first broken rule.
contract Handler is Test {
    LendingPool internal immutable POOL;
    RiskManager internal immutable RISK;
    OracleAdapter internal immutable ORACLE;
    ProtocolTreasury internal immutable TREASURY;

    MockERC20[3] internal tokens;
    MockAggregatorV3[3] internal feeds;
    int256[3] internal basePrice; // 8-decimal feed answers
    address[3] public actors;
    address internal liquidator = makeAddr("inv-liquidator");
    address internal treasurer;
    address internal stranger = makeAddr("inv-stranger");
    /// Holds a single WETH collateral position that no other actor tops up, so deep price drops produce real
    /// bad debt (an account with debt and no collateral at all) for liquidation and coverBadDebt to act on.
    address public risky = makeAddr("inv-risky");

    // ghost token flows per asset, from the pool's point of view
    uint256[3] public ghostIn;
    uint256[3] public ghostOut;
    uint256[3] public ghostCollateralIn;
    uint256[3] public ghostCollateralOut;
    uint256[3] internal lastBorrowIndex;
    uint256[3] internal lastSupplyIndex;

    uint256 public violations;
    string public lastViolation;

    enum Action {
        Supply,
        Withdraw,
        Deposit,
        WithdrawCollateral,
        Borrow,
        Repay,
        Liquidate,
        Warp,
        Price,
        Sweep,
        Cover,
        Unauthorized,
        OpenRisky
    }

    uint256[13] public ok; // successful calls per Action
    mapping(bytes4 => uint256) public coverReverts; // diagnostics: why bad-debt cover attempts failed

    constructor(
        LendingPool pool,
        RiskManager risk,
        OracleAdapter oracle,
        ProtocolTreasury treasury,
        MockERC20[3] memory tokens_,
        MockAggregatorV3[3] memory feeds_,
        address[3] memory actors_,
        address treasurer_
    ) {
        POOL = pool;
        RISK = risk;
        ORACLE = oracle;
        TREASURY = treasury;
        tokens = tokens_;
        feeds = feeds_;
        actors = actors_;
        treasurer = treasurer_;
        for (uint256 k; k < 3; ++k) {
            (, basePrice[k],,,) = feeds_[k].latestRoundData();
            lastBorrowIndex[k] = MathLib.RAY;
            lastSupplyIndex[k] = MathLib.RAY;
        }
    }

    // ================================================================== actions

    function supply(uint256 actorSeed, uint256 assetSeed, uint256 amount) external {
        (address user, uint256 k) = (_actor(actorSeed), assetSeed % 3);
        amount = bound(amount, 1, 1e6 * _unit(k));
        _fund(k, user, amount);
        vm.prank(user);
        try POOL.supply(address(tokens[k]), amount) {
            ghostIn[k] += amount;
            ++ok[uint256(Action.Supply)];
        } catch {}
        _afterAction();
    }

    function withdraw(uint256 actorSeed, uint256 assetSeed, uint256 amount) external {
        (address user, uint256 k) = (_actor(actorSeed), assetSeed % 3);
        uint256 bal = POOL.supplyBalanceOf(user, address(tokens[k]));
        amount = amount % 5 == 0 ? type(uint256).max : bound(amount, 1, bal + 1);
        vm.prank(user);
        try POOL.withdraw(address(tokens[k]), amount) returns (uint256 out) {
            ghostOut[k] += out;
            ++ok[uint256(Action.Withdraw)];
        } catch {}
        _afterAction();
    }

    function depositCollateral(uint256 actorSeed, uint256 onBehalfSeed, uint256 assetSeed, uint256 amount)
        external
    {
        (address user, address onBehalf, uint256 k) = (_actor(actorSeed), _actor(onBehalfSeed), assetSeed % 3);
        amount = bound(amount, 1, 1e3 * _unit(k) * (k == 0 ? 1000 : 1));
        _fund(k, user, amount);
        vm.prank(user);
        try POOL.depositCollateral(address(tokens[k]), amount, onBehalf) {
            ghostIn[k] += amount;
            ghostCollateralIn[k] += amount;
            ++ok[uint256(Action.Deposit)];
        } catch {}
        _afterAction();
    }

    function withdrawCollateral(uint256 actorSeed, uint256 assetSeed, uint256 amount) external {
        (address user, uint256 k) = (_actor(actorSeed), assetSeed % 3);
        uint256 held = POOL.getPosition(user, address(tokens[k])).collateral;
        amount = amount % 5 == 0 ? type(uint256).max : bound(amount, 1, held + 1);
        vm.prank(user);
        try POOL.withdrawCollateral(address(tokens[k]), amount) returns (uint256 out) {
            ghostOut[k] += out;
            ghostCollateralOut[k] += out;
            ++ok[uint256(Action.WithdrawCollateral)];
            _requireWithinLimit(user, "INV-7 withdrawCollateral left the account over its borrow limit");
        } catch {}
        _afterAction();
    }

    /// Borrows a random fraction (up to 105%) of the account's remaining capacity, so the LTV boundary is hit.
    function borrow(uint256 actorSeed, uint256 assetSeed, uint256 fraction) external {
        (address user, uint256 k) = (_actor(actorSeed), assetSeed % 3);
        HealthLib.AccountHealth memory h = POOL.accountHealth(user);
        uint256 room = h.borrowLimit > h.debtValue ? h.borrowLimit - h.debtValue : 0;
        uint256 amount = room * bound(fraction, 1, 105) / 100 * _unit(k) / _priceWad(k);
        if (amount == 0) amount = 1;
        vm.prank(user);
        try POOL.borrow(address(tokens[k]), amount) {
            ghostOut[k] += amount;
            ++ok[uint256(Action.Borrow)];
            _requireWithinLimit(user, "INV-7 borrow left the account over its borrow limit");
        } catch {}
        _afterAction();
    }

    function repay(uint256 actorSeed, uint256 onBehalfSeed, uint256 assetSeed, uint256 amount) external {
        (address user, address onBehalf, uint256 k) = (_actor(actorSeed), _actor(onBehalfSeed), assetSeed % 3);
        uint256 debt = POOL.debtBalanceOf(onBehalf, address(tokens[k]));
        amount = amount % 4 == 0 ? type(uint256).max : bound(amount, 1, debt + 1);
        _fund(k, user, amount < debt ? amount : debt);
        vm.prank(user);
        try POOL.repay(address(tokens[k]), amount, onBehalf) returns (uint256 paid) {
            ghostIn[k] += paid;
            ++ok[uint256(Action.Repay)];
        } catch {}
        _afterAction();
    }

    struct Before {
        bool liquidatable;
        uint256 debt;
        uint256 collateral;
        uint256 treasury;
    }

    function liquidate(uint256 borrowerSeed, uint256 debtSeed, uint256 collSeed, uint256 amount) external {
        address borrower = _anyAccount(borrowerSeed);
        // the risky account only ever holds WETH collateral against USDC debt
        (uint256 d, uint256 c) = borrower == risky ? (0, 1) : (debtSeed % 3, collSeed % 3);
        Before memory b;
        b.liquidatable = HealthLib.isLiquidatable(POOL.accountHealth(borrower));
        b.debt = POOL.debtBalanceOf(borrower, address(tokens[d]));
        b.collateral = POOL.getPosition(borrower, address(tokens[c])).collateral;
        b.treasury = tokens[c].balanceOf(address(TREASURY));
        amount = amount % 3 == 0 ? type(uint256).max : bound(amount, 1, b.debt + 1);
        _fund(d, liquidator, amount < b.debt ? amount : b.debt);

        vm.prank(liquidator);
        try POOL.liquidate(borrower, address(tokens[d]), address(tokens[c]), amount) returns (
            uint256 repaid, uint256 seized
        ) {
            ghostIn[d] += repaid;
            ghostOut[c] += seized;
            ghostCollateralOut[c] += seized;
            ++ok[uint256(Action.Liquidate)];
            _checkLiquidation(borrower, d, c, repaid, seized, b);
        } catch {}
        _afterAction();
    }

    function warp(uint256 secs) external {
        vm.warp(vm.getBlockTimestamp() + bound(secs, 1, 30 days));
        for (uint256 k; k < 3; ++k) {
            (, int256 answer,,,) = feeds[k].latestRoundData();
            feeds[k].setPrice(answer); // keep feeds fresh; oracle failures are covered by adversarial tests
        }
        ++ok[uint256(Action.Warp)];
        _afterAction();
    }

    /// Moves WETH or WBTC to 10%..160% of its starting price (deep drops create bad debt to cover).
    function setPrice(uint256 assetSeed, uint256 pct) external {
        uint256 k = 1 + assetSeed % 2;
        feeds[k].setPrice(basePrice[k] * int256(bound(pct, 10, 160)) / 100);
        ++ok[uint256(Action.Price)];
        _afterAction();
    }

    function sweepReserves(uint256 assetSeed, uint256 fraction) external {
        uint256 k = assetSeed % 3;
        Market memory m = POOL.previewMarket(address(tokens[k]));
        uint256 amount = m.reserves * bound(fraction, 0, 110) / 100;
        vm.prank(treasurer);
        try POOL.sweepReserves(address(tokens[k]), amount) {
            ghostOut[k] += amount;
            ++ok[uint256(Action.Sweep)];
        } catch {}
        _afterAction();
    }

    function coverBadDebt(uint256 assetSeed, uint256 borrowerSeed) external {
        vm.prank(treasurer);
        try POOL.coverBadDebt(address(tokens[assetSeed % 3]), _anyAccount(borrowerSeed)) {
            ++ok[uint256(Action.Cover)];
        } catch (bytes memory err) {
            ++coverReverts[bytes4(err)];
        }
        _afterAction();
    }

    /// INV-12: an account without roles can never change configuration or move protocol funds.
    function unauthorized(uint256 which) external {
        address t = address(tokens[which % 3]);
        bytes memory call;
        address target;
        uint256 w = which % 8;
        if (w == 0) {
            (target, call) = (address(RISK), abi.encodeCall(RISK.setCloseFactor, (10_000)));
        } else if (w == 1) {
            (target, call) = (address(RISK), abi.encodeCall(RISK.pause, ()));
        } else if (w == 2) {
            (target, call) = (address(RISK), abi.encodeCall(RISK.setLiquidationDust, (1e30)));
        } else if (w == 3) {
            (target, call) = (address(RISK), abi.encodeCall(RISK.setAssetFlags, (t, false, false)));
        } else if (w == 4) {
            (target, call) = (address(POOL), abi.encodeCall(POOL.sweepReserves, (t, 1)));
        } else if (w == 5) {
            (target, call) = (address(POOL), abi.encodeCall(POOL.coverBadDebt, (t, actors[0])));
        } else if (w == 6) {
            (target, call) = (address(TREASURY), abi.encodeCall(TREASURY.withdraw, (t, stranger, 1)));
        } else {
            (target, call) = (address(ORACLE), abi.encodeCall(ORACLE.setFeed, (t, feeds[0], 1)));
        }
        vm.prank(stranger);
        (bool success,) = target.call(call);
        if (success) _violate("INV-12 an unprivileged account changed configuration or moved funds");
        ++ok[uint256(Action.Unauthorized)];
        _afterAction();
    }

    /// Opens the risky account's position when it has none: WETH collateral, USDC debt at 90-100% of its limit.
    function openRisky(uint256 amount, uint256 fraction) external {
        if (_hasAnything(risky)) return;
        amount = bound(amount, 0.1e18, 10e18);
        IRiskManager.AssetConfig memory wcfg = RISK.getAssetConfig(address(tokens[1]));
        uint256 limit = HealthLib.valueDown(amount, _priceWad(1), 18) * wcfg.ltvBps / MathLib.BPS;
        uint256 borrowAmt = limit * bound(fraction, 90, 100) / 100 * _unit(0) / _priceWad(0);
        if (borrowAmt == 0 || borrowAmt > POOL.getMarket(address(tokens[0])).cash) return;

        _fund(1, risky, amount);
        vm.startPrank(risky);
        POOL.depositCollateral(address(tokens[1]), amount, risky);
        ghostIn[1] += amount;
        ghostCollateralIn[1] += amount;
        try POOL.borrow(address(tokens[0]), borrowAmt) {
            ghostOut[0] += borrowAmt;
            ++ok[uint256(Action.OpenRisky)];
        } catch {
            // e.g. borrow paused or cap reached: unwind so the account can be reopened later
            POOL.withdrawCollateral(address(tokens[1]), amount);
            ghostOut[1] += amount;
            ghostCollateralOut[1] += amount;
        }
        vm.stopPrank();
        _requireWithinLimit(risky, "INV-7 borrow left the account over its borrow limit");
        _afterAction();
    }

    // ================================================================== inline properties

    function _checkLiquidation(
        address borrower,
        uint256 d,
        uint256 c,
        uint256 repaid,
        uint256 seized,
        Before memory b
    ) internal {
        if (!b.liquidatable) {
            _violate("INV-8 liquidated an account that was not liquidatable");
        }
        if (seized > b.collateral) _violate("INV-9 seized more than the borrower's collateral");
        uint256 cf = MathLib.mulDivDown(b.debt, RISK.closeFactorBps(), MathLib.BPS);
        if (repaid > cf && HealthLib.valueUp(b.debt, _priceWad(d), _dec(d)) > RISK.liquidationDustUsd()) {
            _violate("INV-10 repaid more than the close factor allows");
        }
        // INV-11: seized * pColl * 10^dDebt * BPS <= repaid * pDebt * (BPS + bonus) * 10^dColl
        IRiskManager.AssetConfig memory cc = RISK.getAssetConfig(address(tokens[c]));
        uint256 lhs = seized * (_priceWad(c) * 10 ** _dec(d) * MathLib.BPS);
        uint256 rhs = repaid * (_priceWad(d) * (MathLib.BPS + cc.liqBonusBps) * 10 ** _dec(c));
        if (lhs > rhs) _violate("INV-11 liquidator received more than the configured bonus");
        uint256 fee = tokens[c].balanceOf(address(TREASURY)) - b.treasury;
        if (fee > seized) _violate("protocol fee exceeds the seized collateral");

        // INV-13: once healthy again, a second liquidation in the same block must fail
        if (!HealthLib.isLiquidatable(POOL.accountHealth(borrower))) {
            uint256 debtNow = POOL.debtBalanceOf(borrower, address(tokens[d]));
            if (debtNow != 0 && POOL.getPosition(borrower, address(tokens[c])).collateral != 0) {
                _fund(d, liquidator, debtNow);
                vm.prank(liquidator);
                try POOL.liquidate(borrower, address(tokens[d]), address(tokens[c]), debtNow) returns (
                    uint256 r2, uint256 s2
                ) {
                    ghostIn[d] += r2;
                    ghostOut[c] += s2;
                    ghostCollateralOut[c] += s2;
                    _violate("INV-13 liquidated a position that the previous liquidation made healthy");
                } catch {}
            }
        }
    }

    function _requireWithinLimit(address user, string memory rule) internal {
        if (!HealthLib.isWithinBorrowLimit(POOL.accountHealth(user))) _violate(rule);
    }

    /// INV-6: indices never decrease. Checked after every action against the last observed values.
    function _afterAction() internal {
        for (uint256 k; k < 3; ++k) {
            Market memory m = POOL.previewMarket(address(tokens[k]));
            if (m.borrowIndex < lastBorrowIndex[k] || m.supplyIndex < lastSupplyIndex[k]) {
                _violate("INV-6 an index decreased");
            }
            lastBorrowIndex[k] = m.borrowIndex;
            lastSupplyIndex[k] = m.supplyIndex;
        }
    }

    function _violate(string memory rule) internal {
        if (violations == 0) lastViolation = rule;
        ++violations;
    }

    // ================================================================== helpers

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % 3];
    }

    function _anyAccount(uint256 seed) internal view returns (address) {
        return seed % 4 == 3 ? risky : actors[seed % 3];
    }

    function accounts() external view returns (address[4] memory) {
        return [actors[0], actors[1], actors[2], risky];
    }

    function _hasAnything(address user) internal view returns (bool) {
        for (uint256 k; k < 3; ++k) {
            ILendingPool.Position memory p = POOL.getPosition(user, address(tokens[k]));
            if (p.collateral != 0 || p.debtShares != 0) return true;
        }
        return false;
    }

    function _fund(uint256 k, address who, uint256 amount) internal {
        if (amount != 0 && amount != type(uint256).max) tokens[k].mint(who, amount);
        vm.prank(who);
        tokens[k].approve(address(POOL), type(uint256).max);
    }

    function _dec(uint256 k) internal view returns (uint8) {
        return tokens[k].decimals();
    }

    function _unit(uint256 k) internal view returns (uint256) {
        return 10 ** _dec(k);
    }

    function _priceWad(uint256 k) internal view returns (uint256) {
        return ORACLE.getPrice(address(tokens[k]));
    }

    function allTokens() external view returns (MockERC20[3] memory) {
        return tokens;
    }
}
