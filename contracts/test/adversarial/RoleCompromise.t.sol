// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AdversarialBase} from "./AdversarialBase.sol";
import {LendingPool} from "src/LendingPool.sol";
import {OracleAdapter} from "src/OracleAdapter.sol";
import {ProtocolTreasury} from "src/ProtocolTreasury.sol";
import {RiskManager} from "src/RiskManager.sol";

/// @notice T12-T15 (compromised role keys). For each non-admin role, every privileged entry point is tried and
///         only the ones the role is meant to have may succeed (docs/requirements.md, "Roles"). ADMIN compromise
///         is total by design and is mitigated off-chain (Safe, 24h delay on Sepolia).
contract RoleCompromiseTest is AdversarialBase {
    struct Call {
        string name;
        address target;
        bytes data;
    }

    function _calls() internal view returns (Call[] memory c) {
        address t = address(usdc);
        c = new Call[](14);
        c[0] = Call(
            "setRiskParams",
            address(risk),
            abi.encodeCall(RiskManager.setRiskParams, (t, 7000, 7500, 500, 1000))
        );
        c[1] =
            Call("setReserveFactor", address(risk), abi.encodeCall(RiskManager.setReserveFactor, (t, 2000)));
        c[2] = Call("setCaps", address(risk), abi.encodeCall(RiskManager.setCaps, (t, 1e12, 1e12, 1e12)));
        c[3] = Call("setCloseFactor", address(risk), abi.encodeCall(RiskManager.setCloseFactor, (10_000)));
        c[4] = Call("pause", address(risk), abi.encodeCall(RiskManager.pause, ()));
        c[5] = Call("unpause", address(risk), abi.encodeCall(RiskManager.unpause, ()));
        c[6] = Call("pauseLiquidations", address(risk), abi.encodeCall(RiskManager.pauseLiquidations, ()));
        c[7] = Call("unpauseLiquidations", address(risk), abi.encodeCall(RiskManager.unpauseLiquidations, ()));
        c[8] = Call(
            "setInterestRateModel",
            address(risk),
            abi.encodeCall(RiskManager.setInterestRateModel, (t, address(wethIrm)))
        );
        c[9] = Call("setFeed", address(oracle), abi.encodeCall(OracleAdapter.setFeed, (t, wethFeed, 1 hours)));
        c[10] = Call("sweepReserves", address(pool), abi.encodeCall(LendingPool.sweepReserves, (t, 1)));
        c[11] = Call("coverBadDebt", address(pool), abi.encodeCall(LendingPool.coverBadDebt, (t, alice)));
        c[12] = Call(
            "treasuryWithdraw",
            address(treasuryContract),
            abi.encodeCall(ProtocolTreasury.withdraw, (t, stranger, 1))
        );
        c[13] = Call(
            "listAsset",
            address(risk),
            abi.encodeCall(RiskManager.listAsset, (t, params(7000, 7500, 500, 1000, address(usdcIrm))))
        );
    }

    /// Runs every call as `who` (each from the same snapshot) and returns which ones got past access control.
    function _authorized(address who) internal returns (bool[] memory ok) {
        Call[] memory c = _calls();
        ok = new bool[](c.length);
        for (uint256 i; i < c.length; ++i) {
            uint256 snap = vm.snapshotState();
            vm.prank(who);
            (bool success, bytes memory ret) = c[i].target.call(c[i].data);
            // a business-rule revert (e.g. InsufficientReserves) still means access control let the call through
            ok[i] = success || bytes4(ret) != bytes4(keccak256("AccessManagedUnauthorized(address)"));
            vm.revertToState(snap);
        }
    }

    function _expect(address who, string[] memory allowed) internal {
        Call[] memory c = _calls();
        bool[] memory ok = _authorized(who);
        for (uint256 i; i < c.length; ++i) {
            bool shouldPass;
            for (uint256 j; j < allowed.length; ++j) {
                if (keccak256(bytes(allowed[j])) == keccak256(bytes(c[i].name))) shouldPass = true;
            }
            assertEq(ok[i], shouldPass, c[i].name);
        }
    }

    function test_StrangerHasNoPrivileges() public {
        _expect(stranger, new string[](0));
    }

    function test_GuardianCanOnlyPause() public {
        string[] memory a = new string[](2);
        (a[0], a[1]) = ("pause", "pauseLiquidations");
        _expect(guardian, a);
    }

    function test_RiskManagerCanOnlyTuneRiskParameters() public {
        string[] memory a = new string[](4);
        (a[0], a[1], a[2], a[3]) = ("setRiskParams", "setReserveFactor", "setCaps", "setCloseFactor");
        _expect(riskAdmin, a);
    }

    function test_TreasurerCanOnlyMoveReserves() public {
        string[] memory a = new string[](3);
        (a[0], a[1], a[2]) = ("sweepReserves", "coverBadDebt", "treasuryWithdraw");
        _expect(treasurer, a);
    }

    /// A compromised TREASURER cannot reach user money: reserves are bounded by what accrued, and coverBadDebt
    /// only shrinks a collateral-less borrower's debt against reserves (it moves no tokens).
    function test_CompromisedTreasurerCannotTakeUserFunds() public {
        aliceAtLimit();
        vm.warp(vm.getBlockTimestamp() + 365 days);
        refreshFeeds();
        uint256 reserves = pool.previewMarket(address(usdc)).reserves;
        uint256 cashBefore = pool.previewMarket(address(usdc)).cash;

        vm.startPrank(treasurer);
        vm.expectRevert(LendingPool.InsufficientReserves.selector);
        pool.sweepReserves(address(usdc), reserves + 1);
        vm.expectRevert(LendingPool.BorrowerHasCollateral.selector);
        pool.coverBadDebt(address(usdc), alice);
        pool.sweepReserves(address(usdc), reserves);
        vm.stopPrank();

        assertEq(pool.getMarket(address(usdc)).cash, cashBefore - reserves, "only reserves left the pool");
        uint256 bobClaim = pool.supplyBalanceOf(bob, address(usdc));
        assertGe(bobClaim, 100_000e6, "suppliers keep principal plus their share of interest");
        assertSound(address(usdc));
    }

    /// A compromised RISK_MANAGER is bounded by on-chain validation: it cannot set LTV >= LT, LT >= 100%,
    /// or a bonus that makes liquidation worsen health (LT * (1 + bonus) >= 100%).
    function test_CompromisedRiskManagerIsBoundedByValidation() public {
        vm.startPrank(riskAdmin);
        vm.expectRevert(RiskManager.InvalidRiskParameters.selector);
        risk.setRiskParams(address(usdc), 8500, 8500, 400, 1000);
        vm.expectRevert(RiskManager.InvalidRiskParameters.selector);
        risk.setRiskParams(address(usdc), 9000, 10_000, 0, 1000);
        vm.expectRevert(RiskManager.InvalidRiskParameters.selector);
        risk.setRiskParams(address(usdc), 8000, 9500, 600, 1000); // 0.95 * 1.06 > 1
        vm.stopPrank();
    }
}
