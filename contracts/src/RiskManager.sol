// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IAccrualHook, IRiskManager} from "./interfaces/IRiskManager.sol";
import {MathLib} from "./libraries/MathLib.sol";
import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

/// @title RiskManager
/// @notice Asset registry and risk configuration (absorbs the roadmap's MarketRegistry). Every setter is
///         `restricted`; which role may call it, and with what delay, is configured on VaultXGovernor.
///
/// Validation (financial-model §6, docs/requirements.md):
///   collateral asset : 0 < LTV < LT < 100%, 0 < bonus <= 20%, LT * (1 + bonus) < 100%
///   non-collateral   : LTV = LT = bonus = 0 (an asset that once was collateral keeps valid params when frozen)
///   reserve factor, liquidation protocol fee <= 50%; caps > 0; close factor in (0, 100%]; dust <= $1,000
///
/// Pause semantics (ADR-0006): GUARDIAN-mapped `pause*` functions only set flags; ADMIN-mapped `unpause*`
/// functions clear them. Which pool actions honour which flag is enforced by the LendingPool.
contract RiskManager is IRiskManager, AccessManaged {
    uint256 public constant MAX_ASSETS = 8;
    uint256 public constant MAX_LIQ_BONUS_BPS = 2000;
    uint256 public constant MAX_FEE_BPS = 5000;
    uint256 public constant MAX_DUST_USD = 1000e18;

    mapping(address asset => AssetConfig) internal _configs;
    address[] internal _assets;

    uint16 public closeFactorBps;
    uint128 public liquidationDustUsd;
    bool public paused;
    bool public liquidationPaused;
    mapping(address asset => bool) public supplyPaused;
    mapping(address asset => bool) public borrowPaused;

    /// @notice Pool notified to accrue before rate-affecting changes. Set once.
    address public pool;

    event PoolSet(address indexed pool);
    event AssetListed(address indexed asset, uint8 decimals, AssetConfig config);
    event RiskParamsUpdated(
        address indexed asset,
        uint16 ltvBps,
        uint16 liqThresholdBps,
        uint16 liqBonusBps,
        uint16 liqProtocolFeeBps
    );
    event ReserveFactorUpdated(address indexed asset, uint16 reserveFactorBps);
    event InterestRateModelUpdated(address indexed asset, address interestRateModel);
    event CapsUpdated(address indexed asset, uint128 supplyCap, uint128 borrowCap, uint128 collateralCap);
    event AssetFlagsUpdated(address indexed asset, bool borrowable, bool collateralEnabled);
    event CloseFactorUpdated(uint16 closeFactorBps);
    event LiquidationDustUpdated(uint128 dustUsd);
    event PauseUpdated(bool paused);
    event LiquidationPauseUpdated(bool paused);
    event SupplyPauseUpdated(address indexed asset, bool paused);
    event BorrowPauseUpdated(address indexed asset, bool paused);

    error ZeroAddress();
    error PoolAlreadySet();
    error AssetNotListed(address asset);
    error AssetAlreadyListed(address asset);
    error TooManyAssets();
    error InvalidDecimals(uint8 decimals);
    error InvalidRiskParameters();
    error InvalidCap();
    error InvalidInterestRateModel();
    error InvalidCloseFactor();
    error InvalidDust();

    constructor(address authority, uint16 closeFactorBps_, uint128 liquidationDustUsd_)
        AccessManaged(authority)
    {
        _setCloseFactor(closeFactorBps_);
        _setDust(liquidationDustUsd_);
    }

    // forge-lint: disable-start(reentrancy-events) -- every function below is `restricted`: its first external
    // call is the AccessManager authority check; the others are to the token being listed (decimals) and to
    // the configured pool's permissionless `accrue`. No untrusted caller can reach these paths.

    // ------------------------------------------------------------------ admin

    function setPool(address pool_) external restricted {
        if (pool_ == address(0)) revert ZeroAddress();
        if (pool != address(0)) revert PoolAlreadySet();
        pool = pool_;
        emit PoolSet(pool_);
    }

    function listAsset(address asset, ListingParams calldata p) external restricted {
        if (asset == address(0)) revert ZeroAddress();
        if (_configs[asset].listed) revert AssetAlreadyListed(asset);
        if (_assets.length >= MAX_ASSETS) revert TooManyAssets();
        uint8 dec = IERC20Metadata(asset).decimals();
        if (dec == 0 || dec > 18) revert InvalidDecimals(dec);

        AssetConfig memory c = AssetConfig({
            listed: true,
            borrowable: p.borrowable,
            collateralEnabled: p.collateralEnabled,
            decimals: dec,
            ltvBps: p.ltvBps,
            liqThresholdBps: p.liqThresholdBps,
            liqBonusBps: p.liqBonusBps,
            reserveFactorBps: p.reserveFactorBps,
            liqProtocolFeeBps: p.liqProtocolFeeBps,
            interestRateModel: p.interestRateModel,
            supplyCap: p.supplyCap,
            borrowCap: p.borrowCap,
            collateralCap: p.collateralCap
        });
        _validate(c);
        _configs[asset] = c;
        _assets.push(asset);
        emit AssetListed(asset, dec, c);
    }

    function setInterestRateModel(address asset, address irm) external restricted {
        AssetConfig storage c = _listed(asset);
        // always require a contract: debt may remain on an asset that is no longer borrowable
        if (irm.code.length == 0) revert InvalidInterestRateModel();
        _accrue(asset); // settle elapsed interest under the old curve first
        c.interestRateModel = irm;
        _validate(c);
        emit InterestRateModelUpdated(asset, irm);
    }

    // ------------------------------------------------------------------ risk manager

    function setRiskParams(
        address asset,
        uint16 ltvBps,
        uint16 liqThresholdBps,
        uint16 liqBonusBps,
        uint16 liqProtocolFeeBps
    ) external restricted {
        AssetConfig storage c = _listed(asset);
        c.ltvBps = ltvBps;
        c.liqThresholdBps = liqThresholdBps;
        c.liqBonusBps = liqBonusBps;
        c.liqProtocolFeeBps = liqProtocolFeeBps;
        _validate(c);
        emit RiskParamsUpdated(asset, ltvBps, liqThresholdBps, liqBonusBps, liqProtocolFeeBps);
    }

    function setReserveFactor(address asset, uint16 reserveFactorBps) external restricted {
        AssetConfig storage c = _listed(asset);
        _accrue(asset); // settle elapsed interest under the old reserve factor first
        c.reserveFactorBps = reserveFactorBps;
        _validate(c);
        emit ReserveFactorUpdated(asset, reserveFactorBps);
    }

    function setCaps(address asset, uint128 supplyCap, uint128 borrowCap, uint128 collateralCap)
        external
        restricted
    {
        AssetConfig storage c = _listed(asset);
        (c.supplyCap, c.borrowCap, c.collateralCap) = (supplyCap, borrowCap, collateralCap);
        _validate(c);
        emit CapsUpdated(asset, supplyCap, borrowCap, collateralCap);
    }

    function setAssetFlags(address asset, bool borrowable, bool collateralEnabled) external restricted {
        AssetConfig storage c = _listed(asset);
        (c.borrowable, c.collateralEnabled) = (borrowable, collateralEnabled);
        _validate(c);
        emit AssetFlagsUpdated(asset, borrowable, collateralEnabled);
    }

    function setCloseFactor(uint16 closeFactorBps_) external restricted {
        _setCloseFactor(closeFactorBps_);
    }

    function setLiquidationDust(uint128 dustUsd) external restricted {
        _setDust(dustUsd);
    }

    // ------------------------------------------------------------------ guardian (pause) / admin (unpause)

    function pause() external restricted {
        paused = true;
        emit PauseUpdated(true);
    }

    function unpause() external restricted {
        paused = false;
        emit PauseUpdated(false);
    }

    function pauseLiquidations() external restricted {
        liquidationPaused = true;
        emit LiquidationPauseUpdated(true);
    }

    function unpauseLiquidations() external restricted {
        liquidationPaused = false;
        emit LiquidationPauseUpdated(false);
    }

    function pauseSupply(address asset) external restricted {
        _listed(asset);
        supplyPaused[asset] = true;
        emit SupplyPauseUpdated(asset, true);
    }

    function unpauseSupply(address asset) external restricted {
        _listed(asset);
        supplyPaused[asset] = false;
        emit SupplyPauseUpdated(asset, false);
    }

    function pauseBorrow(address asset) external restricted {
        _listed(asset);
        borrowPaused[asset] = true;
        emit BorrowPauseUpdated(asset, true);
    }

    function unpauseBorrow(address asset) external restricted {
        _listed(asset);
        borrowPaused[asset] = false;
        emit BorrowPauseUpdated(asset, false);
    }

    // forge-lint: disable-end(reentrancy-events)

    // ------------------------------------------------------------------ views

    function getAssetConfig(address asset) external view returns (AssetConfig memory) {
        return _configs[asset];
    }

    function listedAssets() external view returns (address[] memory) {
        return _assets;
    }

    // ------------------------------------------------------------------ internal

    function _listed(address asset) internal view returns (AssetConfig storage c) {
        c = _configs[asset];
        if (!c.listed) revert AssetNotListed(asset);
    }

    function _accrue(address asset) internal {
        if (pool != address(0)) IAccrualHook(pool).accrue(asset);
    }

    function _validate(AssetConfig memory c) internal view {
        if (c.collateralEnabled || c.liqThresholdBps != 0) {
            if (c.ltvBps == 0 || c.ltvBps >= c.liqThresholdBps || c.liqThresholdBps >= MathLib.BPS) {
                revert InvalidRiskParameters();
            }
            if (c.liqBonusBps == 0 || c.liqBonusBps > MAX_LIQ_BONUS_BPS) revert InvalidRiskParameters();
            // a liquidation at HF just below 1 must not remove more adjusted collateral than the debt it clears
            if (uint256(c.liqThresholdBps) * (MathLib.BPS + c.liqBonusBps) >= MathLib.BPS * MathLib.BPS) {
                revert InvalidRiskParameters();
            }
        } else if (c.ltvBps != 0 || c.liqBonusBps != 0) {
            revert InvalidRiskParameters();
        }
        if (c.reserveFactorBps > MAX_FEE_BPS || c.liqProtocolFeeBps > MAX_FEE_BPS) {
            revert InvalidRiskParameters();
        }
        if (c.supplyCap == 0 || c.borrowCap == 0 || c.collateralCap == 0) revert InvalidCap();
        if (c.borrowable && c.interestRateModel.code.length == 0) revert InvalidInterestRateModel();
    }

    // forge-lint: disable-next-item(reentrancy-events) -- called from restricted setters and the constructor
    function _setCloseFactor(uint16 cf) internal {
        if (cf == 0 || cf > MathLib.BPS) revert InvalidCloseFactor();
        closeFactorBps = cf;
        emit CloseFactorUpdated(cf);
    }

    // forge-lint: disable-next-item(reentrancy-events) -- called from restricted setters and the constructor
    function _setDust(uint128 dust) internal {
        if (dust > MAX_DUST_USD) revert InvalidDust();
        liquidationDustUsd = dust;
        emit LiquidationDustUpdated(dust);
    }
}
