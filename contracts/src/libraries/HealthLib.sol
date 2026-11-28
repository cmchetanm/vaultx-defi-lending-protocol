// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {MathLib} from "./MathLib.sol";

/// @title HealthLib (the proposal's HealthFactorCalculator)
/// @notice Pure position valuation. Mirrors vaultx_model/health.py (verified by test vectors).
///
///   collValue_i = floor(collateral_i * P_i / 10^d_i)     debtValue_i = ceil(debt_i * P_i / 10^d_i)
///   borrowLimit = Σ floor(collValue_i * LTV_i / BPS)      liqAdjusted = Σ floor(collValue_i * LT_i / BPS)
///   HF = debtValue == 0 ? max : floor(liqAdjusted * WAD / debtValue)
///
/// Borrow capacity (LTV) and liquidation eligibility (LT) are distinct checks:
///   - new borrows / collateral withdrawals require debtValue <= borrowLimit
///   - liquidation requires liqAdjusted < debtValue (strict: HF == 1 is safe)
library HealthLib {
    using MathLib for uint256;

    struct AccountHealth {
        uint256 collateralValue; // WAD USD
        uint256 borrowLimit; // WAD USD
        uint256 liqAdjustedCollateral; // WAD USD
        uint256 debtValue; // WAD USD
    }

    function valueDown(uint256 amount, uint256 priceWad, uint8 decimals) internal pure returns (uint256) {
        return amount.mulDivDown(priceWad, 10 ** decimals);
    }

    function valueUp(uint256 amount, uint256 priceWad, uint8 decimals) internal pure returns (uint256) {
        return amount.mulDivUp(priceWad, 10 ** decimals);
    }

    /// @notice Add one asset's collateral and debt (token units) to the running account totals.
    function add(
        AccountHealth memory h,
        uint256 collateral,
        uint256 debt,
        uint256 priceWad,
        uint8 decimals,
        uint16 ltvBps,
        uint16 ltBps
    ) internal pure {
        if (collateral != 0) {
            uint256 cv = valueDown(collateral, priceWad, decimals);
            h.collateralValue += cv;
            h.borrowLimit += cv.mulDivDown(ltvBps, MathLib.BPS);
            h.liqAdjustedCollateral += cv.mulDivDown(ltBps, MathLib.BPS);
        }
        if (debt != 0) h.debtValue += valueUp(debt, priceWad, decimals);
    }

    function healthFactor(AccountHealth memory h) internal pure returns (uint256) {
        if (h.debtValue == 0) return type(uint256).max;
        return h.liqAdjustedCollateral.mulDivDown(MathLib.WAD, h.debtValue);
    }

    function isLiquidatable(AccountHealth memory h) internal pure returns (bool) {
        return h.liqAdjustedCollateral < h.debtValue;
    }

    function isWithinBorrowLimit(AccountHealth memory h) internal pure returns (bool) {
        return h.debtValue <= h.borrowLimit;
    }
}
