"""Fixed-point constants and rounding primitives.

Mirrors the Solidity `MathLib` exactly. Every division in the protocol goes through
`mul_div_down` or `mul_div_up` so that the rounding direction is explicit at each call site.
Results must fit in uint256; the Solidity side uses OpenZeppelin `Math.mulDiv`, which
tolerates a 512-bit intermediate product, so only the result is range-checked here.
"""

WAD = 10**18  # prices and USD values
RAY = 10**27  # indices, utilization and per-second rates
BPS = 10_000  # risk parameters
SECONDS_PER_YEAR = 365 * 24 * 60 * 60
UINT256_MAX = 2**256 - 1


class MathError(Exception):
    pass


def _check(x: int) -> int:
    if x < 0 or x > UINT256_MAX:
        raise MathError(f"uint256 out of range: {x}")
    return x


def mul_div_down(a: int, b: int, c: int) -> int:
    """floor(a * b / c)"""
    _check(a)
    _check(b)
    if c <= 0:
        raise MathError("division by zero")
    return _check(a * b // c)


def mul_div_up(a: int, b: int, c: int) -> int:
    """ceil(a * b / c)"""
    _check(a)
    _check(b)
    if c <= 0:
        raise MathError("division by zero")
    p = a * b
    return _check(p // c + (1 if p % c else 0))
