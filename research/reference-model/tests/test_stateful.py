"""Random multi-actor sequences against the model; accounting invariants must always hold."""

from hypothesis import settings, strategies as st
from hypothesis.stateful import RuleBasedStateMachine, invariant, precondition, rule

from vaultx_model.mathlib import WAD
from vaultx_model.presets import PRICES, demo_protocol
from vaultx_model.protocol import MAX, Revert

ACTORS = st.sampled_from(["a", "b", "c"])
ASSETS = st.sampled_from(["USDC", "WETH", "WBTC"])
DEC = {"USDC": 6, "WETH": 18, "WBTC": 8}


def amount(asset):
    return st.one_of(st.just(MAX), st.integers(1, 10**6 * 10 ** DEC[asset]))


class PoolMachine(RuleBasedStateMachine):
    def __init__(self):
        super().__init__()
        self.p = demo_protocol()
        self.liquidations = 0

    def _try(self, fn):
        try:
            fn()
        except Revert:
            pass

    @rule(u=ACTORS, a=ASSETS, data=st.data())
    def supply(self, u, a, data):
        amt = data.draw(st.integers(1, 10**6 * 10 ** DEC[a]))
        self._try(lambda: self.p.supply(u, a, amt))

    @rule(u=ACTORS, a=ASSETS, data=st.data())
    def withdraw(self, u, a, data):
        self._try(lambda: self.p.withdraw(u, a, data.draw(amount(a))))

    @rule(u=ACTORS, a=ASSETS, data=st.data())
    def deposit(self, u, a, data):
        amt = data.draw(st.integers(1, 10**4 * 10 ** DEC[a]))
        self._try(lambda: self.p.deposit_collateral(u, u, a, amt))

    @rule(u=ACTORS, a=ASSETS, data=st.data())
    def withdraw_collateral(self, u, a, data):
        def go():
            self.p.withdraw_collateral(u, a, data.draw(amount(a)))
            assert self.p.health(u).within_borrow_limit
        self._try(go)

    @rule(u=ACTORS, a=ASSETS, data=st.data())
    def borrow(self, u, a, data):
        def go():
            self.p.borrow(u, a, data.draw(st.integers(1, 10**5 * 10 ** DEC[a])))
            assert self.p.health(u).within_borrow_limit
        self._try(go)

    @rule(payer=ACTORS, u=ACTORS, a=ASSETS, data=st.data())
    def repay(self, payer, u, a, data):
        self._try(lambda: self.p.repay(payer, u, a, data.draw(amount(a))))

    @rule(liq=ACTORS, u=ACTORS, d=ASSETS, c=ASSETS, data=st.data())
    def liquidate(self, liq, u, d, c, data):
        def go():
            was_liquidatable = self.p.health(u).liquidatable
            coll_before = self.p.users.get(u) and self.p.users[u].collateral.get(c, 0)
            la = self.p.liquidate(liq, u, d, c, data.draw(amount(d)))
            assert was_liquidatable
            assert la.seize <= coll_before
            self.liquidations += 1
        self._try(go)

    @rule(seconds=st.integers(0, 3 * 365 * 86400))
    def warp(self, seconds):
        self.p.warp(seconds)

    @rule(a=st.sampled_from(["WETH", "WBTC"]), pct=st.integers(20, 150))
    def move_price(self, a, pct):
        self.p.set_price(a, PRICES[a] * pct // 100)

    @precondition(lambda self: True)
    @invariant()
    def accounting(self):
        self.p.check_invariants()


PoolMachine.TestCase.settings = settings(max_examples=150, stateful_step_count=40,
                                         deadline=None)
TestPool = PoolMachine.TestCase


def test_healthy_price_reference():
    assert PRICES["WETH"] == 2_000 * WAD
