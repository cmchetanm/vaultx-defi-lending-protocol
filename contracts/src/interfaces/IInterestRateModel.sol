// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

interface IInterestRateModel {
    /// @notice Borrow rate per second (RAY) at utilization `utilRay` (RAY, within [0, 1e27]).
    function borrowRate(uint256 utilRay) external view returns (uint256);
}
