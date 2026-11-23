// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IInterestRateModel} from "./interfaces/IInterestRateModel.sol";
import {MathLib} from "./libraries/MathLib.sol";

/// @title InterestRateModel
/// @notice Immutable kink (piecewise-linear) borrow-rate curve. Mirrors vaultx_model/irm.py exactly.
///
///   U <= Uopt : r = base + slope1 * U / Uopt
///   U >  Uopt : r = base + slope1 + slope2 * (U - Uopt) / (1 - Uopt)
///   r = min(r, maxRate)
///
/// All rates are per second, RAY-scaled. Deployment converts APRs with floor(apr / SECONDS_PER_YEAR),
/// so the stored rate never overstates the configured APR. The curve is monotonic non-decreasing in U.
contract InterestRateModel is IInterestRateModel {
    using MathLib for uint256;

    /// @notice Hard ceiling for `maxRate`: 1000% APR. Bounds index growth (financial-model §4).
    uint256 public constant MAX_BORROW_RATE = 10 * MathLib.RAY / MathLib.SECONDS_PER_YEAR;

    uint256 public immutable baseRate;
    uint256 public immutable slope1;
    uint256 public immutable slope2;
    uint256 public immutable optimalUtilization;
    uint256 public immutable maxRate;

    error InvalidOptimalUtilization();
    error InvalidMaxRate();
    error UtilizationAboveOne();

    constructor(
        uint256 baseRate_,
        uint256 slope1_,
        uint256 slope2_,
        uint256 optimalUtilization_,
        uint256 maxRate_
    ) {
        if (optimalUtilization_ == 0 || optimalUtilization_ >= MathLib.RAY) {
            revert InvalidOptimalUtilization();
        }
        if (maxRate_ < baseRate_ || maxRate_ > MAX_BORROW_RATE) revert InvalidMaxRate();
        baseRate = baseRate_;
        slope1 = slope1_;
        slope2 = slope2_;
        optimalUtilization = optimalUtilization_;
        maxRate = maxRate_;
    }

    /// @inheritdoc IInterestRateModel
    function borrowRate(uint256 utilRay) public view returns (uint256 rate) {
        if (utilRay > MathLib.RAY) revert UtilizationAboveOne();
        if (utilRay <= optimalUtilization) {
            rate = baseRate + slope1.mulDivDown(utilRay, optimalUtilization);
        } else {
            rate = baseRate + slope1
                + slope2.mulDivDown(utilRay - optimalUtilization, MathLib.RAY - optimalUtilization);
        }
        if (rate > maxRate) rate = maxRate;
    }

    /// @notice Informational supplier rate per second (RAY): r * U * (1 - reserveFactor).
    function supplyRate(uint256 utilRay, uint256 reserveFactorBps) external view returns (uint256) {
        uint256 gross = borrowRate(utilRay).mulDivDown(utilRay, MathLib.RAY);
        return gross.mulDivDown(MathLib.BPS - reserveFactorBps, MathLib.BPS);
    }

    /// @notice U = debt / (cash + debt), RAY; zero when there is no debt. Always within [0, RAY].
    function utilization(uint256 cash, uint256 debt) external pure returns (uint256) {
        if (debt == 0) return 0;
        return debt.mulDivDown(MathLib.RAY, cash + debt);
    }
}
