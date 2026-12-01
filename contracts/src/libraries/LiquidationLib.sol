// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {HealthLib} from "./HealthLib.sol";
import {MathLib} from "./MathLib.sol";

/// @title LiquidationLib
/// @notice Liquidation amounts (docs/financial-model.md, "Liquidation"). Pure; mirrors
///         research/reference-model/vaultx_model/liquidation.py bit for bit (test/unit/LiquidationLib.t.sol).
///
///   maxRepay = debt                              if value(debt) <= dust (full close allowed)
///            = floor(debt * closeFactor / BPS)   otherwise
///   repay    = min(requested, maxRepay)
///   seize    = floor(repay * pDebt * (BPS + bonus) * 10^dColl / (pColl * 10^dDebt * BPS))
///   if seize > collateral: seize = collateral; repay = ceil(collateral * pColl * 10^dDebt * BPS
///                                                         / (pDebt * (BPS + bonus) * 10^dColl))
///   fee      = floor((seize - ceil(seize * BPS / (BPS + bonus))) * protocolFee / BPS)   (bonus portion only)
///
/// Rounding always favours the borrower and the protocol over the liquidator: seize rounds down and a
/// recomputed repay rounds up, so the liquidator never receives more than the configured bonus.
library LiquidationLib {
    struct Params {
        uint256 debt; // borrower's current debt in the debt asset (rounded up)
        uint256 requestedRepay;
        uint256 priceDebt; // WAD USD
        uint8 decimalsDebt;
        uint256 priceCollateral; // WAD USD
        uint8 decimalsCollateral;
        uint256 collateralBalance; // borrower's collateral in the seized asset
        uint256 bonusBps;
        uint256 protocolFeeBps;
        uint256 closeFactorBps;
        uint256 dustUsd; // WAD USD
    }

    struct Amounts {
        uint256 repay; // debt-asset units taken from the liquidator
        uint256 seize; // collateral units removed from the borrower
        uint256 protocolFee; // collateral units to the treasury
        uint256 liquidatorCollateral; // seize - protocolFee
        bool cappedByCollateral;
    }

    error NoCollateral();
    error ZeroAmount();
    error ZeroSeize();

    function maxRepay(
        uint256 debt,
        uint256 priceDebt,
        uint8 decimalsDebt,
        uint256 closeFactorBps,
        uint256 dustUsd
    ) internal pure returns (uint256) {
        if (HealthLib.valueUp(debt, priceDebt, decimalsDebt) <= dustUsd) return debt;
        return MathLib.mulDivDown(debt, closeFactorBps, MathLib.BPS);
    }

    function compute(Params memory p) internal pure returns (Amounts memory a) {
        if (p.collateralBalance == 0) revert NoCollateral();
        uint256 cap = maxRepay(p.debt, p.priceDebt, p.decimalsDebt, p.closeFactorBps, p.dustUsd);
        a.repay = p.requestedRepay < cap ? p.requestedRepay : cap;
        if (a.repay == 0) revert ZeroAmount();

        // numerator and denominator stay far below 2^256 for prices <= uint128 max and decimals <= 18
        uint256 num = p.priceDebt * (MathLib.BPS + p.bonusBps) * 10 ** p.decimalsCollateral;
        uint256 den = p.priceCollateral * 10 ** p.decimalsDebt * MathLib.BPS;
        a.seize = MathLib.mulDivDown(a.repay, num, den);
        if (a.seize > p.collateralBalance) {
            a.cappedByCollateral = true;
            a.seize = p.collateralBalance;
            a.repay = MathLib.mulDivUp(p.collateralBalance, den, num); // <= the original repay
        }
        if (a.seize == 0) revert ZeroSeize();

        uint256 base = MathLib.mulDivUp(a.seize, MathLib.BPS, MathLib.BPS + p.bonusBps);
        a.protocolFee = MathLib.mulDivDown(a.seize - base, p.protocolFeeBps, MathLib.BPS);
        a.liquidatorCollateral = a.seize - a.protocolFee;
    }
}
