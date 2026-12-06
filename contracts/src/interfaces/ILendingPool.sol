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
    event CollateralDeposited(
        address indexed sender, address indexed user, address indexed asset, uint256 amount
    );
    event CollateralWithdrawn(address indexed user, address indexed asset, uint256 amount);
    event Borrow(address indexed user, address indexed asset, uint256 amount, uint256 shares);
    event Repay(
        address indexed payer, address indexed user, address indexed asset, uint256 amount, uint256 shares
    );
    event Accrued(
        address indexed asset,
        uint256 borrowIndex,
        uint256 supplyIndex,
        uint256 interest,
        uint256 reserveCut,
        uint256 borrowRate
    );

    event Liquidation(
        address indexed liquidator,
        address indexed borrower,
        address indexed debtAsset,
        address collateralAsset,
        uint256 repaid,
        uint256 debtShares, // burned from the borrower; lets indexers rebuild positions from events alone
        uint256 seized,
        uint256 protocolFee
    );
    /// @notice The borrower has no collateral left but still owes debt (bad debt; see coverBadDebt).
    event UnbackedDebt(address indexed borrower);
    event ReservesSwept(address indexed asset, uint256 amount);
    event BadDebtCovered(address indexed asset, address indexed borrower, uint256 amount, uint256 shares);

    function supply(address asset, uint256 amount) external returns (uint256 shares);

    function withdraw(address asset, uint256 amount) external returns (uint256 withdrawn);

    function depositCollateral(address asset, uint256 amount, address onBehalfOf) external;

    function withdrawCollateral(address asset, uint256 amount) external returns (uint256);

    function borrow(address asset, uint256 amount) external returns (uint256 shares);

    function repay(address asset, uint256 amount, address onBehalfOf) external returns (uint256);

    function liquidate(address borrower, address debtAsset, address collateralAsset, uint256 amount)
        external
        returns (uint256 repaid, uint256 seized);

    function sweepReserves(address asset, uint256 amount) external;

    function coverBadDebt(address asset, address borrower) external returns (uint256 covered);

    function debtBalanceOf(address user, address asset) external view returns (uint256);

    function healthFactor(address user) external view returns (uint256);

    function getMarket(address asset) external view returns (Market memory);

    function previewMarket(address asset) external view returns (Market memory);

    function getPosition(address user, address asset) external view returns (Position memory);

    function supplyBalanceOf(address user, address asset) external view returns (uint256);
}
