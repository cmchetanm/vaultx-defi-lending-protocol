// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

interface IOracleAdapter {
    /// @notice Validated price of one whole `asset` token in USD, WAD-scaled. Reverts on any invalid data.
    function getPrice(address asset) external view returns (uint256);
}
