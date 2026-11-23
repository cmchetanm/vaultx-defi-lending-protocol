// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title MathLib
/// @notice Fixed-point constants and explicitly-rounded mulDiv. Mirrors
///         research/reference-model/vaultx_model/mathlib.py. Every division in the protocol goes through
///         `mulDivDown` or `mulDivUp` so the rounding direction is visible at each call site.
library MathLib {
    uint256 internal constant WAD = 1e18; // prices and USD values
    uint256 internal constant RAY = 1e27; // indices, utilization, per-second rates
    uint256 internal constant BPS = 10_000; // risk parameters
    uint256 internal constant SECONDS_PER_YEAR = 365 days;

    /// @dev floor(a * b / c). 512-bit intermediate; reverts if c == 0 or the result overflows.
    function mulDivDown(uint256 a, uint256 b, uint256 c) internal pure returns (uint256) {
        return Math.mulDiv(a, b, c);
    }

    /// @dev ceil(a * b / c). 512-bit intermediate; reverts if c == 0 or the result overflows.
    function mulDivUp(uint256 a, uint256 b, uint256 c) internal pure returns (uint256) {
        return Math.mulDiv(a, b, c, Math.Rounding.Ceil);
    }
}
