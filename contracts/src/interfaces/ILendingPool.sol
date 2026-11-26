// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Market} from "../libraries/InterestLib.sol";
import {IAccrualHook} from "./IRiskManager.sol";

interface ILendingPool is IAccrualHook {
    struct Position {
        uint256 supplyShares;
        uint256 debtShares;
        uint256 collateral;
    }

    event Supply(address indexed user, address indexed asset, uint256 amount, uint256 shares);
    event Withdraw(address indexed user, address indexed asset, uint256 amount, uint256 shares);
    event Accrued(
        address indexed asset,
        uint256 borrowIndex,
        uint256 supplyIndex,
        uint256 interest,
        uint256 reserveCut,
        uint256 borrowRate
    );

    function supply(address asset, uint256 amount) external returns (uint256 shares);

    function withdraw(address asset, uint256 amount) external returns (uint256 withdrawn);

    function getMarket(address asset) external view returns (Market memory);

    function previewMarket(address asset) external view returns (Market memory);

    function getPosition(address user, address asset) external view returns (Position memory);

    function supplyBalanceOf(address user, address asset) external view returns (uint256);
}
