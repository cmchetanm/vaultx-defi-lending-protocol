// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {MathLib} from "./MathLib.sol";

/// @title SharesLib
/// @notice Share <-> asset conversions with the protocol's rounding policy (financial-model §1).
///         Mirrors vaultx_model/market.py. Whatever the protocol owes rounds down; whatever users owe rounds up.
library SharesLib {
    using MathLib for uint256;

    /// @dev Shares minted for a deposit: down (a deposit cannot create value).
    function toSupplySharesDown(uint256 assets, uint256 supplyIndex) internal pure returns (uint256) {
        return assets.mulDivDown(MathLib.RAY, supplyIndex);
    }

    /// @dev Shares burned for a withdrawal: up (cannot withdraw more than the shares are worth).
    function toSupplySharesUp(uint256 assets, uint256 supplyIndex) internal pure returns (uint256) {
        return assets.mulDivUp(MathLib.RAY, supplyIndex);
    }

    /// @dev Supplier claim: down.
    function toSupplyAssetsDown(uint256 shares, uint256 supplyIndex) internal pure returns (uint256) {
        return shares.mulDivDown(supplyIndex, MathLib.RAY);
    }

    /// @dev Debt shares minted for a borrow: up (debt is never understated).
    function toDebtSharesUp(uint256 assets, uint256 borrowIndex) internal pure returns (uint256) {
        return assets.mulDivUp(MathLib.RAY, borrowIndex);
    }

    /// @dev Debt shares burned for a repayment: down (repaying cannot erase more than was paid).
    function toDebtSharesDown(uint256 assets, uint256 borrowIndex) internal pure returns (uint256) {
        return assets.mulDivDown(MathLib.RAY, borrowIndex);
    }

    /// @dev Borrower debt: up.
    function toDebtAssetsUp(uint256 shares, uint256 borrowIndex) internal pure returns (uint256) {
        return shares.mulDivUp(borrowIndex, MathLib.RAY);
    }
}
