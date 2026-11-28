// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IInterestRateModel} from "../interfaces/IInterestRateModel.sol";
import {MathLib} from "./MathLib.sol";
import {SharesLib} from "./SharesLib.sol";

/// @notice Per-asset market accounting state (financial-model §2).
struct Market {
    uint256 totalSupplyShares;
    uint256 supplyIndex; // RAY; 0 = not yet initialised
    uint256 totalDebtShares;
    uint256 borrowIndex; // RAY
    uint256 cash; // internally tracked liquidity, never balanceOf (donations are ignored)
    uint256 reserves; // protocol claim, asset units
    uint256 totalCollateral; // idle collateral custody, never lent
    uint256 lastAccrual; // timestamp
}

/// @title InterestLib
/// @notice Interest accrual. Mirrors vaultx_model/market.py::accrue exactly (verified by test vectors).
///
///   debtOld      = ceil(totalDebtShares * borrowIndex / RAY)
///   r            = IRM.borrowRate(debtOld / (cash + debtOld))
///   borrowIndex' = borrowIndex + ceil(borrowIndex * r * dt / RAY)          (linear within one accrual)
///   interest     = ceil(totalDebtShares * borrowIndex' / RAY) - debtOld
///   reserveCut   = ceil(interest * RF / BPS)
///   supplyIndex' = supplyIndex + floor((interest - reserveCut) * RAY / totalSupplyShares)
library InterestLib {
    using MathLib for uint256;
    using SharesLib for uint256;

    struct Accrual {
        uint256 interest;
        uint256 reserveCut;
        uint256 rate;
    }

    function totalSupplyAssets(Market memory m) internal pure returns (uint256) {
        return m.totalSupplyShares.toSupplyAssetsDown(m.supplyIndex);
    }

    function totalDebtAssets(Market memory m) internal pure returns (uint256) {
        return m.totalDebtShares.toDebtAssetsUp(m.borrowIndex);
    }

    /// @dev U = debt / (cash + debt), RAY, zero without debt.
    function utilization(uint256 cash, uint256 debt) internal pure returns (uint256) {
        if (debt == 0) return 0;
        return debt.mulDivDown(MathLib.RAY, cash + debt);
    }

    /// @notice Returns `m` advanced to `timestamp`. Pure apart from the rate-model view call.
    /// @dev Caller guarantees m is initialised and timestamp >= m.lastAccrual.
    function accrue(Market memory m, IInterestRateModel irm, uint256 reserveFactorBps, uint256 timestamp)
        internal
        view
        returns (Market memory, Accrual memory a)
    {
        uint256 dt = timestamp - m.lastAccrual;
        if (dt == 0) return (m, a);
        m.lastAccrual = timestamp;
        if (m.totalDebtShares == 0) return (m, a);

        uint256 debtOld = totalDebtAssets(m);
        // forge-lint: disable-next-line(calls-loop) -- reached from the pool's bounded (<= 8) health loop
        a.rate = irm.borrowRate(utilization(m.cash, debtOld));
        m.borrowIndex += m.borrowIndex.mulDivUp(a.rate * dt, MathLib.RAY);
        a.interest = totalDebtAssets(m) - debtOld;

        if (m.totalSupplyShares > 0) {
            a.reserveCut = a.interest.mulDivUp(reserveFactorBps, MathLib.BPS);
            m.supplyIndex += (a.interest - a.reserveCut).mulDivDown(MathLib.RAY, m.totalSupplyShares);
        } else {
            a.reserveCut = a.interest; // unreachable in normal operation: no suppliers to credit
        }
        m.reserves += a.reserveCut;
        return (m, a);
    }
}
