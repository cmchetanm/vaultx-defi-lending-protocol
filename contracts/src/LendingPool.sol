// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IInterestRateModel} from "./interfaces/IInterestRateModel.sol";
import {ILendingPool} from "./interfaces/ILendingPool.sol";
import {IOracleAdapter} from "./interfaces/IOracleAdapter.sol";
import {IRiskManager} from "./interfaces/IRiskManager.sol";
import {HealthLib} from "./libraries/HealthLib.sol";
import {InterestLib, Market} from "./libraries/InterestLib.sol";
import {LiquidationLib} from "./libraries/LiquidationLib.sol";
import {MathLib} from "./libraries/MathLib.sol";
import {SharesLib} from "./libraries/SharesLib.sol";
import {TokenLib} from "./libraries/TokenLib.sol";
import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

/// @title LendingPool
/// @notice The only VaultX contract that holds user funds (ADR-0001). Owns all market and position accounting.
///         Accounting follows docs/financial-model.md and is differential-tested against the Python model.
///
/// Every state-changing entry point: nonReentrant -> validate -> accrue -> compute shares with explicit rounding
/// -> write state -> move tokens -> emit. Liquidity is the internal `cash` counter, never balanceOf.
///
/// Health checks loop over RiskManager.listedAssets() (at most 8) and price only assets the account actually
/// uses, so an outage on an unrelated feed never blocks a user.
///
/// Liquidation (M5) is permissionless, stays open while the protocol is paused (ADR-0006) and only stops on the
/// separate liquidation pause. Reserves leave the pool only to the immutable TREASURY.
contract LendingPool is ILendingPool, AccessManaged, ReentrancyGuardTransient {
    using InterestLib for Market;
    using SharesLib for uint256;

    IRiskManager public immutable RISK_MANAGER;
    IOracleAdapter public immutable ORACLE;
    address public immutable TREASURY;

    mapping(address asset => Market) internal _markets;
    mapping(address user => mapping(address asset => Position)) internal _positions;

    error ZeroAddress();
    error ZeroAmount();
    error ZeroShares();
    error AssetNotListed(address asset);
    error NotBorrowable(address asset);
    error ProtocolPaused();
    error SupplyPaused(address asset);
    error SupplyCapExceeded(address asset);
    error InsufficientBalance();
    error InsufficientLiquidity(address asset);
    error NotCollateral(address asset);
    error CollateralCapExceeded(address asset);
    error InsufficientCollateral();
    error InsufficientCollateralValue();
    error BorrowPaused(address asset);
    error BorrowCapExceeded(address asset);
    error NoDebt();
    error LiquidationPaused();
    error PositionHealthy();
    error BorrowerHasCollateral();
    error InsufficientReserves();

    constructor(address authority, IRiskManager riskManager, IOracleAdapter oracle, address treasury)
        AccessManaged(authority)
    {
        if (address(riskManager) == address(0) || address(oracle) == address(0) || treasury == address(0)) {
            revert ZeroAddress();
        }
        RISK_MANAGER = riskManager;
        ORACLE = oracle;
        TREASURY = treasury;
    }

    // ================================================================== supply side

    /// @notice Supply `amount` of `asset` to the lending market and receive interest-bearing shares.
    function supply(address asset, uint256 amount) external nonReentrant returns (uint256 shares) {
        IRiskManager.AssetConfig memory cfg = _config(asset);
        if (RISK_MANAGER.paused()) revert ProtocolPaused();
        if (RISK_MANAGER.supplyPaused(asset)) revert SupplyPaused(asset);
        if (!cfg.borrowable) revert NotBorrowable(asset);
        if (amount == 0) revert ZeroAmount();

        Market storage m = _accrue(asset, cfg);
        shares = amount.toSupplySharesDown(m.supplyIndex);
        if (shares == 0) revert ZeroShares();
        m.totalSupplyShares += shares;
        m.cash += amount;
        if (m.totalSupplyShares.toSupplyAssetsDown(m.supplyIndex) > cfg.supplyCap) {
            revert SupplyCapExceeded(asset);
        }
        _positions[msg.sender][asset].supplyShares += shares;

        TokenLib.pullExact(asset, amount);
        emit Supply(msg.sender, asset, amount, shares);
    }

    /// @notice Withdraw supplied assets. `type(uint256).max` withdraws the full balance. Needs no price data:
    ///         supplied assets are never collateral (ADR-0005), so suppliers can exit during an oracle outage.
    function withdraw(address asset, uint256 amount) external nonReentrant returns (uint256 withdrawn) {
        IRiskManager.AssetConfig memory cfg = _config(asset);
        if (RISK_MANAGER.paused()) revert ProtocolPaused();
        if (amount == 0) revert ZeroAmount();

        Market storage m = _accrue(asset, cfg);
        Position storage p = _positions[msg.sender][asset];
        uint256 shares;
        if (amount == type(uint256).max) {
            shares = p.supplyShares;
            amount = shares.toSupplyAssetsDown(m.supplyIndex);
            if (amount == 0) revert ZeroAmount();
        } else {
            shares = amount.toSupplySharesUp(m.supplyIndex);
        }
        if (shares > p.supplyShares) revert InsufficientBalance();
        if (amount > m.cash) revert InsufficientLiquidity(asset);

        p.supplyShares -= shares;
        m.totalSupplyShares -= shares;
        m.cash -= amount;

        TokenLib.push(asset, msg.sender, amount);
        emit Withdraw(msg.sender, asset, amount, shares);
        return amount;
    }

    // ================================================================== collateral

    /// @notice Deposit `amount` of `asset` as collateral for `onBehalfOf`. Collateral is held idle (never lent)
    ///         and earns no interest (ADR-0005). Allowed while paused: adding collateral only reduces risk.
    function depositCollateral(address asset, uint256 amount, address onBehalfOf) external nonReentrant {
        IRiskManager.AssetConfig memory cfg = _config(asset);
        if (!cfg.collateralEnabled) revert NotCollateral(asset);
        if (amount == 0) revert ZeroAmount();
        if (onBehalfOf == address(0)) revert ZeroAddress();

        Market storage m = _markets[asset];
        m.totalCollateral += amount;
        if (m.totalCollateral > cfg.collateralCap) revert CollateralCapExceeded(asset);
        _positions[onBehalfOf][asset].collateral += amount;

        TokenLib.pullExact(asset, amount);
        emit CollateralDeposited(msg.sender, onBehalfOf, asset, amount);
    }

    /// @notice Withdraw collateral. `type(uint256).max` withdraws all of it. If the account has any debt it must
    ///         stay within its borrow limit (LTV) afterwards; debt-free accounts need no prices.
    function withdrawCollateral(address asset, uint256 amount) external nonReentrant returns (uint256) {
        _config(asset);
        if (RISK_MANAGER.paused()) revert ProtocolPaused();
        Position storage p = _positions[msg.sender][asset];
        if (amount == type(uint256).max) amount = p.collateral;
        if (amount == 0) revert ZeroAmount();
        if (amount > p.collateral) revert InsufficientCollateral();

        p.collateral -= amount;
        _markets[asset].totalCollateral -= amount;
        if (_hasDebt(msg.sender)) _requireWithinBorrowLimit(msg.sender);

        TokenLib.push(asset, msg.sender, amount);
        emit CollateralWithdrawn(msg.sender, asset, amount);
        return amount;
    }

    // ================================================================== debt

    /// @notice Borrow `amount` of `asset` against the account's collateral across all listed assets.
    function borrow(address asset, uint256 amount) external nonReentrant returns (uint256 shares) {
        IRiskManager.AssetConfig memory cfg = _config(asset);
        if (RISK_MANAGER.paused()) revert ProtocolPaused();
        if (RISK_MANAGER.borrowPaused(asset)) revert BorrowPaused(asset);
        if (!cfg.borrowable) revert NotBorrowable(asset);
        if (amount == 0) revert ZeroAmount();

        Market storage m = _accrue(asset, cfg);
        if (amount > m.cash) revert InsufficientLiquidity(asset);
        shares = amount.toDebtSharesUp(m.borrowIndex);
        m.totalDebtShares += shares;
        m.cash -= amount;
        if (m.totalDebtShares.toDebtAssetsUp(m.borrowIndex) > cfg.borrowCap) revert BorrowCapExceeded(asset);
        _positions[msg.sender][asset].debtShares += shares;
        _requireWithinBorrowLimit(msg.sender);

        TokenLib.push(asset, msg.sender, amount);
        emit Borrow(msg.sender, asset, amount, shares);
    }

    /// @notice Repay debt of `onBehalfOf` from the caller's tokens. Any `amount` at or above the current debt
    ///         (e.g. type(uint256).max) repays exactly the debt, rounded up. Allowed while paused.
    function repay(address asset, uint256 amount, address onBehalfOf)
        external
        nonReentrant
        returns (uint256)
    {
        IRiskManager.AssetConfig memory cfg = _config(asset);
        if (amount == 0) revert ZeroAmount();

        Market storage m = _accrue(asset, cfg);
        Position storage p = _positions[onBehalfOf][asset];
        uint256 debt = p.debtShares.toDebtAssetsUp(m.borrowIndex);
        if (debt == 0) revert NoDebt();
        uint256 shares;
        if (amount >= debt) {
            amount = debt;
            shares = p.debtShares;
        } else {
            shares = amount.toDebtSharesDown(m.borrowIndex);
            if (shares == 0) revert ZeroShares();
        }
        p.debtShares -= shares;
        m.totalDebtShares -= shares;
        m.cash += amount;

        TokenLib.pullExact(asset, amount);
        emit Repay(msg.sender, onBehalfOf, asset, amount, shares);
        return amount;
    }

    // ================================================================== liquidation

    /// @notice Repay up to `amount` of `borrower`'s `debtAsset` debt and seize `collateralAsset` at the
    ///         configured bonus. Requires the borrower to be liquidatable (liquidation-adjusted collateral strictly
    ///         below debt). The repay is capped by the close factor, except that a position whose debt value is at
    ///         most the dust threshold may be closed in full. Self-liquidation is allowed and never profitable.
    /// @return repaid debt-asset units taken from the caller
    /// @return seized collateral units removed from the borrower (the caller receives seized - protocol fee)
    function liquidate(address borrower, address debtAsset, address collateralAsset, uint256 amount)
        external
        nonReentrant
        returns (uint256 repaid, uint256 seized)
    {
        IRiskManager.AssetConfig memory dcfg = _config(debtAsset);
        IRiskManager.AssetConfig memory ccfg = _config(collateralAsset);
        if (RISK_MANAGER.liquidationPaused()) revert LiquidationPaused();
        if (amount == 0) revert ZeroAmount();

        Market storage m = _accrue(debtAsset, dcfg);
        if (!HealthLib.isLiquidatable(accountHealth(borrower))) revert PositionHealthy();
        uint256 held = _positions[borrower][debtAsset].debtShares;
        uint256 debt = held.toDebtAssetsUp(m.borrowIndex);
        if (debt == 0) revert NoDebt();

        LiquidationLib.Amounts memory a =
            _quoteLiquidation(borrower, debtAsset, collateralAsset, amount, debt, dcfg, ccfg);
        uint256 shares;
        if (a.repay == debt) {
            shares = held;
        } else {
            shares = a.repay.toDebtSharesDown(m.borrowIndex);
            if (shares == 0) revert ZeroShares();
        }

        _positions[borrower][debtAsset].debtShares = held - shares;
        m.totalDebtShares -= shares;
        m.cash += a.repay;
        _positions[borrower][collateralAsset].collateral -= a.seize;
        _markets[collateralAsset].totalCollateral -= a.seize;

        TokenLib.pullExact(debtAsset, a.repay);
        TokenLib.push(collateralAsset, msg.sender, a.liquidatorCollateral);
        if (a.protocolFee != 0) TokenLib.push(collateralAsset, TREASURY, a.protocolFee);
        emit Liquidation(
            msg.sender, borrower, debtAsset, collateralAsset, a.repay, shares, a.seize, a.protocolFee
        );
        if (!_hasCollateral(borrower) && _hasDebt(borrower)) emit UnbackedDebt(borrower);
        return (a.repay, a.seize);
    }

    // ================================================================== reserves (TREASURER)

    /// @notice Move `amount` of accrued reserves of `asset` to the treasury. Only cash can be swept.
    function sweepReserves(address asset, uint256 amount) external nonReentrant restricted {
        IRiskManager.AssetConfig memory cfg = _config(asset);
        if (amount == 0) revert ZeroAmount();
        Market storage m = _accrue(asset, cfg);
        if (amount > m.reserves) revert InsufficientReserves();
        if (amount > m.cash) revert InsufficientLiquidity(asset);
        m.reserves -= amount;
        m.cash -= amount;

        TokenLib.push(asset, TREASURY, amount);
        // forge-lint: disable-next-line(reentrancy-events) -- only prior calls: AccessManager.canCall (restricted), views, and the transfer to the immutable treasury (F-015)
        emit ReservesSwept(asset, amount);
    }

    /// @notice Write off `borrower`'s `asset` debt against reserves, up to the reserves available. Only for an
    ///         account with no collateral left (bad debt, signalled by UnbackedDebt). Moves no tokens: the debt
    ///         claim and the reserves claim on the pool shrink together, so suppliers are unaffected.
    function coverBadDebt(address asset, address borrower)
        external
        nonReentrant
        restricted
        returns (uint256 covered)
    {
        IRiskManager.AssetConfig memory cfg = _config(asset);
        Market storage m = _accrue(asset, cfg);
        if (_hasCollateral(borrower)) revert BorrowerHasCollateral();
        Position storage p = _positions[borrower][asset];
        uint256 held = p.debtShares;
        uint256 debt = held.toDebtAssetsUp(m.borrowIndex);
        if (debt == 0) revert NoDebt();
        covered = debt < m.reserves ? debt : m.reserves;
        uint256 shares = covered == debt ? held : covered.toDebtSharesDown(m.borrowIndex);
        if (shares == 0) revert InsufficientReserves();

        p.debtShares = held - shares;
        m.totalDebtShares -= shares;
        m.reserves -= covered;
        // forge-lint: disable-next-line(reentrancy-events) -- the only prior external calls are AccessManager.canCall and views (F-015)
        emit BadDebtCovered(asset, borrower, covered, shares);
    }

    // ================================================================== accrual

    /// @notice Settle interest for `asset` up to now. Permissionless; RiskManager calls it before IRM or
    ///         reserve-factor changes (ADR-0010).
    function accrue(address asset) external nonReentrant {
        _accrue(asset, _config(asset));
    }

    // slither-disable-next-line timestamp -- interest is a function of elapsed block time by design (F-004)
    function _accrue(address asset, IRiskManager.AssetConfig memory cfg) internal returns (Market storage m) {
        m = _markets[asset];
        if (m.supplyIndex == 0) {
            // lazy initialisation on first touch; no debt can exist before it
            m.supplyIndex = MathLib.RAY;
            m.borrowIndex = MathLib.RAY;
            m.lastAccrual = block.timestamp;
            return m;
        }
        (Market memory next, InterestLib.Accrual memory a) = InterestLib.accrue(
            m, IInterestRateModel(cfg.interestRateModel), cfg.reserveFactorBps, block.timestamp
        );
        m.borrowIndex = next.borrowIndex;
        m.supplyIndex = next.supplyIndex;
        m.reserves = next.reserves;
        m.lastAccrual = next.lastAccrual;
        if (a.interest != 0) {
            // forge-lint: disable-next-line(reentrancy-events) -- prior calls are views (RiskManager, IRM) or AccessManager.canCall (F-015)
            emit Accrued(asset, next.borrowIndex, next.supplyIndex, a.interest, a.reserveCut, a.rate);
        }
    }

    // ================================================================== views

    function getMarket(address asset) external view returns (Market memory) {
        return _markets[asset];
    }

    /// @notice Market state as it would be after accruing to the current block (no state change).
    function previewMarket(address asset) public view returns (Market memory) {
        return _previewMarket(asset, _config(asset));
    }

    function getPosition(address user, address asset) external view returns (Position memory) {
        return _positions[user][asset];
    }

    /// @notice Current supplier claim including accrued interest.
    function supplyBalanceOf(address user, address asset) external view returns (uint256) {
        return _positions[user][asset].supplyShares.toSupplyAssetsDown(previewMarket(asset).supplyIndex);
    }

    /// @notice Current debt of `user` in `asset` including accrued interest (rounded up).
    function debtBalanceOf(address user, address asset) external view returns (uint256) {
        return _positions[user][asset].debtShares.toDebtAssetsUp(previewMarket(asset).borrowIndex);
    }

    /// @notice Valuation of `user`'s whole account at current oracle prices. Reverts if a needed price is invalid.
    // forge-lint: disable-next-item(calls-loop) -- bounded (<= 8 listed assets) calls to the protocol's own
    // RiskManager, OracleAdapter and rate models; failing closed when a needed price is invalid is intended
    // slither-disable-next-line calls-loop
    function accountHealth(address user) public view returns (HealthLib.AccountHealth memory h) {
        address[] memory assets = RISK_MANAGER.listedAssets();
        for (uint256 i; i < assets.length; ++i) {
            address asset = assets[i];
            Position memory p = _positions[user][asset];
            if (p.collateral == 0 && p.debtShares == 0) continue; // unused assets are never priced
            IRiskManager.AssetConfig memory cfg = RISK_MANAGER.getAssetConfig(asset);
            uint256 debt =
                p.debtShares == 0 ? 0 : p.debtShares.toDebtAssetsUp(_previewMarket(asset, cfg).borrowIndex);
            HealthLib.add(
                h, p.collateral, debt, ORACLE.getPrice(asset), cfg.decimals, cfg.ltvBps, cfg.liqThresholdBps
            );
        }
    }

    /// @notice Health factor (WAD). type(uint256).max without debt (no prices needed); below 1e18 means
    ///         liquidatable.
    function healthFactor(address user) external view returns (uint256) {
        if (!_hasDebt(user)) return type(uint256).max;
        return HealthLib.healthFactor(accountHealth(user));
    }

    // ================================================================== internal

    // slither-disable-next-line timestamp,incorrect-equality -- supplyIndex == 0 is the lazy-init sentinel, not a balance (F-012)
    function _previewMarket(address asset, IRiskManager.AssetConfig memory cfg)
        internal
        view
        returns (Market memory m)
    {
        m = _markets[asset];
        if (m.supplyIndex == 0) {
            m.supplyIndex = MathLib.RAY;
            m.borrowIndex = MathLib.RAY;
            m.lastAccrual = block.timestamp;
            return m;
        }
        // slither-disable-next-line unused-return -- the view needs only the advanced market, not the deltas
        (m,) = InterestLib.accrue(
            m, IInterestRateModel(cfg.interestRateModel), cfg.reserveFactorBps, block.timestamp
        );
    }

    function _hasDebt(address user) internal view returns (bool) {
        address[] memory assets = RISK_MANAGER.listedAssets();
        for (uint256 i; i < assets.length; ++i) {
            if (_positions[user][assets[i]].debtShares != 0) return true;
        }
        return false;
    }

    function _quoteLiquidation(
        address borrower,
        address debtAsset,
        address collateralAsset,
        uint256 amount,
        uint256 debt,
        IRiskManager.AssetConfig memory dcfg,
        IRiskManager.AssetConfig memory ccfg
    ) internal view returns (LiquidationLib.Amounts memory) {
        return LiquidationLib.compute(
            LiquidationLib.Params({
                debt: debt,
                requestedRepay: amount,
                priceDebt: ORACLE.getPrice(debtAsset),
                decimalsDebt: dcfg.decimals,
                priceCollateral: ORACLE.getPrice(collateralAsset),
                decimalsCollateral: ccfg.decimals,
                collateralBalance: _positions[borrower][collateralAsset].collateral,
                bonusBps: ccfg.liqBonusBps,
                protocolFeeBps: ccfg.liqProtocolFeeBps,
                closeFactorBps: RISK_MANAGER.closeFactorBps(),
                dustUsd: RISK_MANAGER.liquidationDustUsd()
            })
        );
    }

    function _hasCollateral(address user) internal view returns (bool) {
        address[] memory assets = RISK_MANAGER.listedAssets();
        for (uint256 i; i < assets.length; ++i) {
            if (_positions[user][assets[i]].collateral != 0) return true;
        }
        return false;
    }

    function _requireWithinBorrowLimit(address user) internal view {
        if (!HealthLib.isWithinBorrowLimit(accountHealth(user))) revert InsufficientCollateralValue();
    }

    function _config(address asset) internal view returns (IRiskManager.AssetConfig memory cfg) {
        cfg = RISK_MANAGER.getAssetConfig(asset);
        if (!cfg.listed) revert AssetNotListed(asset);
    }
}
