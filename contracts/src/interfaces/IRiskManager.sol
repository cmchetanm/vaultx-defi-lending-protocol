// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

interface IRiskManager {
    /// @notice Per-asset configuration. Caps are in token units; type(uint128).max means "no cap".
    struct AssetConfig {
        bool listed;
        bool borrowable; // can be supplied and borrowed
        bool collateralEnabled; // accepts new collateral deposits
        uint8 decimals;
        uint16 ltvBps; // borrow limit weight
        uint16 liqThresholdBps; // liquidation boundary weight
        uint16 liqBonusBps; // liquidator bonus when this asset is seized
        uint16 reserveFactorBps; // share of interest to reserves
        uint16 liqProtocolFeeBps; // share of the seize bonus to the treasury
        address interestRateModel;
        uint128 supplyCap;
        uint128 borrowCap;
        uint128 collateralCap;
    }

    /// @notice Parameters accepted when listing an asset (decimals are read from the token).
    struct ListingParams {
        bool borrowable;
        bool collateralEnabled;
        uint16 ltvBps;
        uint16 liqThresholdBps;
        uint16 liqBonusBps;
        uint16 reserveFactorBps;
        uint16 liqProtocolFeeBps;
        address interestRateModel;
        uint128 supplyCap;
        uint128 borrowCap;
        uint128 collateralCap;
    }

    function getAssetConfig(address asset) external view returns (AssetConfig memory);

    function listedAssets() external view returns (address[] memory);

    function closeFactorBps() external view returns (uint16);

    function liquidationDustUsd() external view returns (uint128);

    function paused() external view returns (bool);

    function liquidationPaused() external view returns (bool);

    function supplyPaused(address asset) external view returns (bool);

    function borrowPaused(address asset) external view returns (bool);
}

/// @notice Implemented by the LendingPool: settle interest under the current parameters.
interface IAccrualHook {
    function accrue(address asset) external;
}
