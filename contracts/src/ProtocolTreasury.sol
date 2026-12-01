// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title ProtocolTreasury
/// @notice Receives swept reserves and liquidation protocol fees from the LendingPool. Holds no user funds and
///         has no accounting of its own: its balance is simply whatever it has received. Outflows are restricted
///         to the TREASURER role (RoleConfig), with whatever execution delay governance assigns to that role.
contract ProtocolTreasury is AccessManaged {
    using SafeERC20 for IERC20;

    event TreasuryWithdrawal(address indexed token, address indexed to, uint256 amount);

    error ZeroAddress();
    error ZeroAmount();

    constructor(address authority) AccessManaged(authority) {}

    function withdraw(address token, address to, uint256 amount) external restricted {
        if (to == address(0) || token == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        // forge-lint: disable-next-line(reentrancy-events) -- the only prior external call is AccessManager.canCall (F-015)
        emit TreasuryWithdrawal(token, to, amount);
        IERC20(token).safeTransfer(to, amount);
    }

    function balanceOf(address token) external view returns (uint256) {
        return IERC20(token).balanceOf(address(this));
    }
}
