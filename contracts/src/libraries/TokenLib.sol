// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title TokenLib
/// @notice Token movements, kept apart from accounting. SafeERC20 handles false/no-return tokens; inbound
///         transfers additionally verify the received amount, which rejects fee-on-transfer tokens.
library TokenLib {
    using SafeERC20 for IERC20;

    error FeeOnTransferNotSupported(address token, uint256 expected, uint256 received);

    /// @dev Pull exactly `amount` from the caller (`msg.sender` of the pool call). Never takes a `from`
    ///      argument, so no code path can pull from an account that merely approved the pool (F-009).
    ///      Reverts unless the pool's balance grows by exactly `amount`.
    function pullExact(address token, uint256 amount) internal {
        uint256 before = IERC20(token).balanceOf(address(this));
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = IERC20(token).balanceOf(address(this)) - before;
        if (received != amount) revert FeeOnTransferNotSupported(token, amount, received);
    }

    function push(address token, address to, uint256 amount) internal {
        IERC20(token).safeTransfer(to, amount);
    }
}
