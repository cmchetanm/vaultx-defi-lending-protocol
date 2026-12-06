"""Drives the deployed protocol on Anvil for integration tests.

Uses Anvil's unlocked default accounts (public test mnemonic): no private key is stored or used.
Anvil auto-mines, so every transaction lands in its own block.
"""

from typing import Any

from vaultx_indexer.chain import abi
from vaultx_indexer.config import Deployment
from web3 import Web3

MAX = 2**256 - 1


class Protocol:
    def __init__(self, rpc_url: str, dep: Deployment) -> None:
        self.w3 = Web3(Web3.HTTPProvider(rpc_url))
        self.dep = dep
        accts = self.w3.eth.accounts
        self.admin, self.alice, self.bob, self.carol, self.liquidator = accts[:5]
        self.pool = self._c("LendingPool", dep.lending_pool)
        self.tokens = {s: self._c("MockWETH" if s == "WETH" else "MockERC20", a.token)
                       for s, a in dep.assets.items()}  # fmt: skip
        self.feeds = {s: self._c("MockAggregatorV3", a.feed) for s, a in dep.assets.items()}

    def _c(self, name: str, address: str) -> Any:
        return self.w3.eth.contract(address=Web3.to_checksum_address(address), abi=abi(name))

    def _tx(self, fn: Any, sender: str) -> str:
        h = fn.transact({"from": sender})
        receipt = self.w3.eth.wait_for_transaction_receipt(h)
        assert receipt["status"] == 1, f"transaction reverted: {fn.fn_name}"
        return "0x" + bytes(h).hex()

    def addr(self, symbol: str) -> str:
        return self.dep.assets[symbol].token

    # ------------------------------------------------------------------ actions

    def fund(self, who: str, symbol: str, amount: int) -> None:
        self._tx(self.tokens[symbol].functions.mint(who, amount), who)
        self._tx(self.tokens[symbol].functions.approve(self.pool.address, MAX), who)

    def supply(self, who: str, symbol: str, amount: int) -> str:
        self.fund(who, symbol, amount)
        return self._tx(self.pool.functions.supply(self._cs(symbol), amount), who)

    def withdraw(self, who: str, symbol: str, amount: int) -> str:
        return self._tx(self.pool.functions.withdraw(self._cs(symbol), amount), who)

    def deposit(self, who: str, symbol: str, amount: int) -> str:
        self.fund(who, symbol, amount)
        return self._tx(self.pool.functions.depositCollateral(self._cs(symbol), amount, who), who)

    def withdraw_collateral(self, who: str, symbol: str, amount: int) -> str:
        return self._tx(self.pool.functions.withdrawCollateral(self._cs(symbol), amount), who)

    def borrow(self, who: str, symbol: str, amount: int) -> str:
        return self._tx(self.pool.functions.borrow(self._cs(symbol), amount), who)

    def repay(self, who: str, symbol: str, amount: int, on_behalf: str | None = None) -> str:
        debt = self.pool.functions.debtBalanceOf(on_behalf or who, self._cs(symbol)).call()
        self.fund(who, symbol, min(amount, debt))
        fn = self.pool.functions.repay(self._cs(symbol), amount, on_behalf or who)
        return self._tx(fn, who)

    def liquidate(self, borrower: str, debt: str, coll: str, amount: int) -> str:
        owed = self.pool.functions.debtBalanceOf(borrower, self._cs(debt)).call()
        self.fund(self.liquidator, debt, min(amount, owed))
        fn = self.pool.functions.liquidate(borrower, self._cs(debt), self._cs(coll), amount)
        return self._tx(fn, self.liquidator)

    def set_price(self, symbol: str, usd: float) -> None:
        self._tx(self.feeds[symbol].functions.setPrice(int(usd * 10**8)), self.admin)

    def warp(self, seconds: int) -> None:
        """Advance time and refresh every feed so prices stay within their heartbeat."""
        self.w3.provider.make_request("evm_increaseTime", [seconds])  # type: ignore[arg-type]
        self.mine(1)
        for feed in self.feeds.values():
            answer = feed.functions.latestRoundData().call()[1]
            self._tx(feed.functions.setPrice(answer), self.admin)

    # ------------------------------------------------------------------ chain control

    def mine(self, n: int = 1) -> None:
        for _ in range(n):
            self.w3.provider.make_request("evm_mine", [])  # type: ignore[arg-type]

    def snapshot(self) -> str:
        return str(self.w3.provider.make_request("evm_snapshot", [])["result"])  # type: ignore[arg-type]

    def revert(self, snap: str) -> None:
        ok = self.w3.provider.make_request("evm_revert", [snap])["result"]  # type: ignore[arg-type]
        assert ok, "evm_revert failed"

    def head(self) -> int:
        return int(self.w3.eth.block_number)

    # ------------------------------------------------------------------ views

    def position(self, user: str, symbol: str, block: int | None = None) -> tuple[int, int, int]:
        p = self.pool.functions.getPosition(Web3.to_checksum_address(user), self._cs(symbol)).call(
            block_identifier=block or "latest"
        )
        return int(p[0]), int(p[1]), int(p[2])

    def account_health(self, user: str, block: int | None = None) -> tuple[int, int, int, int]:
        h = self.pool.functions.accountHealth(Web3.to_checksum_address(user)).call(
            block_identifier=block or "latest"
        )
        return int(h[0]), int(h[1]), int(h[2]), int(h[3])

    def _cs(self, symbol: str) -> str:
        return Web3.to_checksum_address(self.addr(symbol))
