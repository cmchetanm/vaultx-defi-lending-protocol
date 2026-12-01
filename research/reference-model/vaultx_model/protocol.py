"""Stateful reference simulator of the whole VaultX pool.

Independent of contract storage: it is used for worked examples, scenario vectors and
Python-side invariant checks. Error strings equal the Solidity custom-error names, so
differential tests can compare revert reasons.
"""

import copy
import functools
from dataclasses import dataclass, field, replace

from .health import AccountHealth, AssetPosition, account_health
from .irm import KinkRateModel
from .liquidation import LiquidationAmounts, LiquidationError, compute_liquidation
from .market import (
    MarketState,
    accrue,
    debt_assets_of,
    debt_shares_for_borrow,
    debt_shares_for_repay,
    supply_assets_of,
    supply_shares_for_deposit,
    supply_shares_for_withdraw,
)
from .mathlib import BPS, UINT256_MAX

MAX = UINT256_MAX  # "use the whole balance" sentinel, as type(uint256).max in Solidity
MAX_ASSETS = 8


class Revert(Exception):
    """A call that the Solidity contract must revert, named after its custom error."""


_STATE = ("markets", "users", "pool_balance", "treasury_balance", "events")


def atomic(fn):
    """EVM semantics: a reverting call leaves no trace, including accruals that ran before the revert."""

    @functools.wraps(fn)
    def wrapper(self, *args, **kwargs):
        saved = {k: copy.deepcopy(getattr(self, k)) for k in _STATE}
        try:
            return fn(self, *args, **kwargs)
        except Revert:
            for k, v in saved.items():
                setattr(self, k, v)
            raise

    return wrapper


@dataclass
class AssetConfig:
    symbol: str
    decimals: int
    irm: KinkRateModel
    ltv_bps: int
    lt_bps: int
    bonus_bps: int
    reserve_factor_bps: int
    liq_protocol_fee_bps: int
    supply_cap: int = MAX
    borrow_cap: int = MAX
    collateral_cap: int = MAX
    borrowable: bool = True
    collateral_enabled: bool = True


def validate_config(c: AssetConfig) -> None:
    """Mirrors RiskManager._validate (plus the decimals check done at listing)."""
    if not 0 < c.decimals <= 18:
        raise Revert("InvalidDecimals")
    if c.collateral_enabled or c.lt_bps != 0:
        if not (0 < c.ltv_bps < c.lt_bps < BPS):
            raise Revert("InvalidRiskParameters")
        if c.bonus_bps == 0 or c.bonus_bps > 2_000:
            raise Revert("InvalidRiskParameters")
        # liquidating a position at HF just under 1 must not seize more value than it repays
        if c.lt_bps * (BPS + c.bonus_bps) >= BPS * BPS:
            raise Revert("InvalidRiskParameters")
    elif c.ltv_bps != 0 or c.bonus_bps != 0:
        raise Revert("InvalidRiskParameters")
    if c.reserve_factor_bps > 5_000 or c.liq_protocol_fee_bps > 5_000:
        raise Revert("InvalidRiskParameters")
    if 0 in (c.supply_cap, c.borrow_cap, c.collateral_cap):
        raise Revert("InvalidCap")


@dataclass
class User:
    supply_shares: dict[str, int] = field(default_factory=dict)
    debt_shares: dict[str, int] = field(default_factory=dict)
    collateral: dict[str, int] = field(default_factory=dict)


@dataclass
class Event:
    name: str
    args: dict


class Protocol:
    def __init__(self, close_factor_bps: int = 5_000, dust_usd: int = 10 * 10**18, now: int = 0):
        if not 0 < close_factor_bps <= BPS:
            raise Revert("InvalidRiskParameters")
        self.close_factor_bps = close_factor_bps
        self.dust_usd = dust_usd
        self.now = now
        self.configs: dict[str, AssetConfig] = {}
        self.markets: dict[str, MarketState] = {}
        self.prices: dict[str, int | None] = {}
        self.users: dict[str, User] = {}
        self.pool_balance: dict[str, int] = {}
        self.treasury_balance: dict[str, int] = {}
        self.paused = False
        self.supply_paused: dict[str, bool] = {}
        self.borrow_paused: dict[str, bool] = {}
        self.liquidation_paused = False
        self.events: list[Event] = []

    # ---------------- admin ----------------
    def list_asset(self, cfg: AssetConfig, price_wad: int) -> None:
        if cfg.symbol in self.configs:
            raise Revert("AssetAlreadyListed")
        if len(self.configs) >= MAX_ASSETS:
            raise Revert("TooManyAssets")
        validate_config(cfg)
        self.configs[cfg.symbol] = cfg
        self.markets[cfg.symbol] = MarketState(last_accrual=self.now)
        self.prices[cfg.symbol] = price_wad
        self.pool_balance[cfg.symbol] = 0
        self.treasury_balance[cfg.symbol] = 0
        self.supply_paused[cfg.symbol] = False
        self.borrow_paused[cfg.symbol] = False

    def set_price(self, asset: str, price_wad: int | None) -> None:
        """None models an oracle failure (stale/invalid feed -> OracleAdapter reverts)."""
        self.prices[asset] = price_wad

    def warp(self, seconds: int) -> None:
        self.now += seconds

    # ---------------- helpers ----------------
    def _user(self, u: str) -> User:
        return self.users.setdefault(u, User())

    def _cfg(self, asset: str) -> AssetConfig:
        if asset not in self.configs:
            raise Revert("AssetNotListed")
        return self.configs[asset]

    def _accrue(self, asset: str) -> None:
        cfg = self._cfg(asset)
        r = accrue(self.markets[asset], cfg.irm, cfg.reserve_factor_bps, self.now)
        self.markets[asset] = r.market
        if r.interest:
            self.events.append(Event("Accrued", {"asset": asset, "interest": r.interest,
                                                 "reserveCut": r.reserve_cut}))

    def preview_market(self, asset: str) -> MarketState:
        cfg = self._cfg(asset)
        return accrue(self.markets[asset], cfg.irm, cfg.reserve_factor_bps, self.now).market

    def _price(self, asset: str) -> int:
        p = self.prices[asset]
        if p is None:
            raise Revert("OracleUnavailable")
        return p

    def debt_of(self, user: str, asset: str) -> int:
        return debt_assets_of(self._user(user).debt_shares.get(asset, 0),
                              self.preview_market(asset).borrow_index)

    def supply_balance_of(self, user: str, asset: str) -> int:
        return supply_assets_of(self._user(user).supply_shares.get(asset, 0),
                                self.preview_market(asset).supply_index)

    def health(self, user: str) -> AccountHealth:
        u = self._user(user)
        positions = []
        for a, cfg in self.configs.items():
            coll = u.collateral.get(a, 0)
            debt = self.debt_of(user, a)
            price = None
            if coll or debt:
                price = self._price(a)
            positions.append(AssetPosition(coll, debt, price, cfg.decimals, cfg.ltv_bps,
                                           cfg.lt_bps))
        return account_health(positions)

    def _require_active(self, asset: str) -> None:
        if self.paused:
            raise Revert("ProtocolPaused")

    # ---------------- supply side ----------------
    @atomic
    def supply(self, user: str, asset: str, amount: int) -> int:
        cfg = self._cfg(asset)
        self._require_active(asset)
        if self.supply_paused[asset]:
            raise Revert("SupplyPaused")
        if not cfg.borrowable:
            raise Revert("NotBorrowable")
        if amount == 0:
            raise Revert("ZeroAmount")
        self._accrue(asset)
        m = self.markets[asset]
        shares = supply_shares_for_deposit(amount, m.supply_index)
        if shares == 0:
            raise Revert("ZeroShares")
        nm = replace(m, total_supply_shares=m.total_supply_shares + shares, cash=m.cash + amount)
        if nm.total_supply_assets > cfg.supply_cap:
            raise Revert("SupplyCapExceeded")
        self.markets[asset] = nm
        u = self._user(user)
        u.supply_shares[asset] = u.supply_shares.get(asset, 0) + shares
        self.pool_balance[asset] += amount
        self.events.append(Event("Supply", {"user": user, "asset": asset, "amount": amount,
                                            "shares": shares}))
        return shares

    @atomic
    def withdraw(self, user: str, asset: str, amount: int) -> int:
        self._cfg(asset)
        self._require_active(asset)
        if amount == 0:
            raise Revert("ZeroAmount")
        self._accrue(asset)
        m = self.markets[asset]
        u = self._user(user)
        held = u.supply_shares.get(asset, 0)
        if amount == MAX:
            shares = held
            amount = supply_assets_of(shares, m.supply_index)
            if amount == 0:
                raise Revert("ZeroAmount")
        else:
            shares = supply_shares_for_withdraw(amount, m.supply_index)
        if shares > held:
            raise Revert("InsufficientBalance")
        if amount > m.cash:
            raise Revert("InsufficientLiquidity")
        self.markets[asset] = replace(m, total_supply_shares=m.total_supply_shares - shares,
                                      cash=m.cash - amount)
        u.supply_shares[asset] = held - shares
        self.pool_balance[asset] -= amount
        self.events.append(Event("Withdraw", {"user": user, "asset": asset, "amount": amount,
                                              "shares": shares}))
        return amount

    # ---------------- collateral ----------------
    @atomic
    def deposit_collateral(self, sender: str, on_behalf: str, asset: str, amount: int) -> None:
        cfg = self._cfg(asset)
        if not cfg.collateral_enabled:
            raise Revert("NotCollateral")
        if amount == 0:
            raise Revert("ZeroAmount")
        m = self.markets[asset]
        if m.total_collateral + amount > cfg.collateral_cap:
            raise Revert("CollateralCapExceeded")
        self.markets[asset] = replace(m, total_collateral=m.total_collateral + amount)
        u = self._user(on_behalf)
        u.collateral[asset] = u.collateral.get(asset, 0) + amount
        self.pool_balance[asset] += amount
        self.events.append(Event("CollateralDeposited", {"sender": sender, "user": on_behalf,
                                                         "asset": asset, "amount": amount}))

    @atomic
    def withdraw_collateral(self, user: str, asset: str, amount: int) -> int:
        self._cfg(asset)
        self._require_active(asset)
        u = self._user(user)
        bal = u.collateral.get(asset, 0)
        if amount == MAX:
            amount = bal
        if amount == 0:
            raise Revert("ZeroAmount")
        if amount > bal:
            raise Revert("InsufficientCollateral")
        u.collateral[asset] = bal - amount
        # a debt-free account can never become unhealthy: no prices needed (works during oracle outages)
        if any(s for s in u.debt_shares.values()) and not self.health(user).within_borrow_limit:
            raise Revert("InsufficientCollateralValue")
        m = self.markets[asset]
        self.markets[asset] = replace(m, total_collateral=m.total_collateral - amount)
        self.pool_balance[asset] -= amount
        self.events.append(Event("CollateralWithdrawn", {"user": user, "asset": asset,
                                                         "amount": amount}))
        return amount

    # ---------------- debt ----------------
    @atomic
    def borrow(self, user: str, asset: str, amount: int) -> int:
        cfg = self._cfg(asset)
        self._require_active(asset)
        if self.borrow_paused[asset]:
            raise Revert("BorrowPaused")
        if not cfg.borrowable:
            raise Revert("NotBorrowable")
        if amount == 0:
            raise Revert("ZeroAmount")
        self._accrue(asset)
        m = self.markets[asset]
        if amount > m.cash:
            raise Revert("InsufficientLiquidity")
        shares = debt_shares_for_borrow(amount, m.borrow_index)
        nm = replace(m, total_debt_shares=m.total_debt_shares + shares, cash=m.cash - amount)
        if nm.total_debt_assets > cfg.borrow_cap:
            raise Revert("BorrowCapExceeded")
        u = self._user(user)
        self.markets[asset] = nm
        u.debt_shares[asset] = u.debt_shares.get(asset, 0) + shares
        if not self.health(user).within_borrow_limit:
            raise Revert("InsufficientCollateralValue")
        self.pool_balance[asset] -= amount
        self.events.append(Event("Borrow", {"user": user, "asset": asset, "amount": amount,
                                            "shares": shares}))
        return shares

    @atomic
    def repay(self, payer: str, on_behalf: str, asset: str, amount: int) -> int:
        self._cfg(asset)
        if amount == 0:
            raise Revert("ZeroAmount")
        self._accrue(asset)
        m = self.markets[asset]
        u = self._user(on_behalf)
        held = u.debt_shares.get(asset, 0)
        debt = debt_assets_of(held, m.borrow_index)
        if debt == 0:
            raise Revert("NoDebt")
        if amount >= debt:
            amount, shares = debt, held
        else:
            shares = debt_shares_for_repay(amount, m.borrow_index)
            if shares == 0:
                raise Revert("ZeroShares")
        self.markets[asset] = replace(m, total_debt_shares=m.total_debt_shares - shares,
                                      cash=m.cash + amount)
        u.debt_shares[asset] = held - shares
        self.pool_balance[asset] += amount
        self.events.append(Event("Repay", {"payer": payer, "user": on_behalf, "asset": asset,
                                           "amount": amount, "shares": shares}))
        return amount

    # ---------------- liquidation ----------------
    @atomic
    def liquidate(self, liquidator: str, borrower: str, debt_asset: str, coll_asset: str,
                  amount: int) -> LiquidationAmounts:
        dcfg, ccfg = self._cfg(debt_asset), self._cfg(coll_asset)
        if self.liquidation_paused:
            raise Revert("LiquidationPaused")
        if liquidator == borrower:
            pass  # allowed; it is equivalent to repay + withdraw at a discount, never profitable
        if amount == 0:
            raise Revert("ZeroAmount")
        self._accrue(debt_asset)
        if not self.health(borrower).liquidatable:
            raise Revert("PositionHealthy")
        b = self._user(borrower)
        m = self.markets[debt_asset]
        held = b.debt_shares.get(debt_asset, 0)
        debt = debt_assets_of(held, m.borrow_index)
        if debt == 0:
            raise Revert("NoDebt")
        try:
            la = compute_liquidation(
                debt=debt, requested_repay=amount,
                p_debt=self._price(debt_asset), d_debt=dcfg.decimals,
                p_coll=self._price(coll_asset), d_coll=ccfg.decimals,
                collateral_balance=b.collateral.get(coll_asset, 0),
                bonus_bps=ccfg.bonus_bps, protocol_fee_bps=ccfg.liq_protocol_fee_bps,
                close_factor_bps=self.close_factor_bps, dust_usd=self.dust_usd,
            )
        except LiquidationError as e:  # same custom error names as LiquidationLib / LendingPool
            raise Revert(str(e)) from e
        if la.repay == debt:
            shares = held
        else:
            shares = debt_shares_for_repay(la.repay, m.borrow_index)
            if shares == 0:
                raise Revert("ZeroShares")
        self.markets[debt_asset] = replace(m, total_debt_shares=m.total_debt_shares - shares,
                                           cash=m.cash + la.repay)
        b.debt_shares[debt_asset] = held - shares
        cm = self.markets[coll_asset]
        self.markets[coll_asset] = replace(cm, total_collateral=cm.total_collateral - la.seize)
        b.collateral[coll_asset] -= la.seize
        self.pool_balance[debt_asset] += la.repay
        self.pool_balance[coll_asset] -= la.seize
        self.treasury_balance[coll_asset] += la.protocol_fee
        self.events.append(Event("Liquidation", {
            "liquidator": liquidator, "borrower": borrower, "debtAsset": debt_asset,
            "collateralAsset": coll_asset, "repaid": la.repay, "seized": la.seize,
            "protocolFee": la.protocol_fee}))
        if all(v == 0 for v in b.collateral.values()) and any(
                self.debt_of(borrower, a) for a in self.configs):
            self.events.append(Event("UnbackedDebt", {"borrower": borrower}))
        return la

    # ---------------- treasury / governance ----------------
    @atomic
    def sweep_reserves(self, asset: str, amount: int) -> None:
        self._cfg(asset)
        if amount == 0:
            raise Revert("ZeroAmount")
        self._accrue(asset)
        m = self.markets[asset]
        if amount > m.reserves:
            raise Revert("InsufficientReserves")
        if amount > m.cash:
            raise Revert("InsufficientLiquidity")
        self.markets[asset] = replace(m, reserves=m.reserves - amount, cash=m.cash - amount)
        self.pool_balance[asset] -= amount
        self.treasury_balance[asset] += amount

    @atomic
    def cover_bad_debt(self, asset: str, borrower: str) -> int:
        self._accrue(asset)
        b = self._user(borrower)
        if any(v for v in b.collateral.values()):
            raise Revert("BorrowerHasCollateral")
        m = self.markets[asset]
        held = b.debt_shares.get(asset, 0)
        debt = debt_assets_of(held, m.borrow_index)
        if debt == 0:
            raise Revert("NoDebt")
        amount = min(debt, m.reserves)
        shares = held if amount == debt else debt_shares_for_repay(amount, m.borrow_index)
        if shares == 0:
            raise Revert("InsufficientReserves")
        self.markets[asset] = replace(m, total_debt_shares=m.total_debt_shares - shares,
                                      reserves=m.reserves - amount)
        b.debt_shares[asset] = held - shares
        return amount

    # ---------------- invariants ----------------
    def check_invariants(self) -> None:
        for a in self.configs:
            m = self.markets[a]
            assert self.pool_balance[a] == m.cash + m.total_collateral, f"{a}: custody"
            assert sum(u.supply_shares.get(a, 0) for u in self.users.values()) == \
                m.total_supply_shares, f"{a}: supply shares"
            assert sum(u.debt_shares.get(a, 0) for u in self.users.values()) == \
                m.total_debt_shares, f"{a}: debt shares"
            assert sum(u.collateral.get(a, 0) for u in self.users.values()) == \
                m.total_collateral, f"{a}: collateral"
            pm = self.preview_market(a)
            assert pm.cash + pm.total_debt_assets >= pm.total_supply_assets + pm.reserves, \
                f"{a}: solvency"
