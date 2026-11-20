"""Canonical demo market parameters, shared by tests, worked examples, vectors and deployment."""

from .irm import KinkRateModel
from .mathlib import RAY, WAD
from .protocol import AssetConfig, Protocol


def pct_ray(p: float) -> int:
    return int(round(p * 100)) * RAY // 10_000


USDC_IRM = KinkRateModel.from_annual(
    base_apr=0, slope1_apr=pct_ray(4), slope2_apr=pct_ray(75),
    optimal_util=pct_ray(80), max_apr=pct_ray(100),
)
WETH_IRM = KinkRateModel.from_annual(
    base_apr=pct_ray(1), slope1_apr=pct_ray(3.5), slope2_apr=pct_ray(80),
    optimal_util=pct_ray(80), max_apr=pct_ray(200),
)
WBTC_IRM = KinkRateModel.from_annual(
    base_apr=0, slope1_apr=pct_ray(4), slope2_apr=pct_ray(100),
    optimal_util=pct_ray(65), max_apr=pct_ray(200),
)

USDC = AssetConfig("USDC", 6, USDC_IRM, ltv_bps=8_000, lt_bps=8_500, bonus_bps=400,
                   reserve_factor_bps=1_000, liq_protocol_fee_bps=1_000)
WETH = AssetConfig("WETH", 18, WETH_IRM, ltv_bps=7_500, lt_bps=8_000, bonus_bps=500,
                   reserve_factor_bps=1_500, liq_protocol_fee_bps=1_000)
WBTC = AssetConfig("WBTC", 8, WBTC_IRM, ltv_bps=7_000, lt_bps=7_500, bonus_bps=750,
                   reserve_factor_bps=2_000, liq_protocol_fee_bps=1_000)

PRICES = {"USDC": 1 * WAD, "WETH": 2_000 * WAD, "WBTC": 60_000 * WAD}


def demo_protocol(now: int = 1_700_000_000) -> Protocol:
    p = Protocol(close_factor_bps=5_000, dust_usd=10 * WAD, now=now)
    for cfg in (USDC, WETH, WBTC):
        # fresh copies so tests can mutate configs safely
        p.list_asset(AssetConfig(**vars(cfg)), PRICES[cfg.symbol])
    return p


def units(amount: float, decimals: int) -> int:
    from decimal import Decimal
    return int(Decimal(str(amount)) * (10**decimals))
