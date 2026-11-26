// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IInterestRateModel} from "./interfaces/IInterestRateModel.sol";
import {ILendingPool} from "./interfaces/ILendingPool.sol";
import {IOracleAdapter} from "./interfaces/IOracleAdapter.sol";
import {IRiskManager} from "./interfaces/IRiskManager.sol";
import {InterestLib, Market} from "./libraries/InterestLib.sol";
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
/// Milestone status: M3 implements supply, withdraw and accrual. Collateral, borrowing (M4) and liquidation
/// and reserves (M5) extend this contract.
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
            emit Accrued(asset, next.borrowIndex, next.supplyIndex, a.interest, a.reserveCut, a.rate);
        }
    }

    // ================================================================== views

    function getMarket(address asset) external view returns (Market memory) {
        return _markets[asset];
    }

    /// @notice Market state as it would be after accruing to the current block (no state change).
    function previewMarket(address asset) public view returns (Market memory m) {
        IRiskManager.AssetConfig memory cfg = _config(asset);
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

    function getPosition(address user, address asset) external view returns (Position memory) {
        return _positions[user][asset];
    }

    /// @notice Current supplier claim including accrued interest.
    function supplyBalanceOf(address user, address asset) external view returns (uint256) {
        return _positions[user][asset].supplyShares.toSupplyAssetsDown(previewMarket(asset).supplyIndex);
    }

    // ================================================================== internal

    function _config(address asset) internal view returns (IRiskManager.AssetConfig memory cfg) {
        cfg = RISK_MANAGER.getAssetConfig(asset);
        if (!cfg.listed) revert AssetNotListed(asset);
    }
}
