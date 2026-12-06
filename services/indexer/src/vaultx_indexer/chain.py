"""Thin, typed access to the chain: blocks, logs, transactions and protocol view functions.

Everything returned is plain Python (lowercase hex strings, ints), so the rest of the indexer
never touches web3 types. Historical view calls pass an explicit block number, so projections
and snapshots describe exactly the block they are stored against.
"""

import json
from dataclasses import dataclass
from functools import cache
from importlib import resources
from typing import Any

from eth_utils.abi import event_abi_to_log_topic
from web3 import Web3
from web3.types import FilterParams

ABI_NAMES = ("LendingPool", "RiskManager", "OracleAdapter", "MockERC20")


@cache
def abi(name: str) -> list[dict[str, Any]]:
    text = resources.files("vaultx_indexer.abi").joinpath(f"{name}.json").read_text()
    data: list[dict[str, Any]] = json.loads(text)
    return data


def _hex(b: Any) -> str:
    h = b.hex() if hasattr(b, "hex") else str(b)
    return h if h.startswith("0x") else "0x" + h


@dataclass(frozen=True)
class BlockHeader:
    number: int
    hash: str
    parent_hash: str
    timestamp: int


@dataclass(frozen=True)
class RawLog:
    address: str
    block_number: int
    block_hash: str
    tx_hash: str
    tx_index: int
    log_index: int
    topics: tuple[str, ...]
    data: bytes


@dataclass(frozen=True)
class TxInfo:
    hash: str
    block_number: int
    tx_index: int
    from_address: str
    to_address: str | None


class Chain:
    def __init__(self, rpc_url: str, timeout_s: float = 10.0) -> None:
        self.w3 = Web3(Web3.HTTPProvider(rpc_url, request_kwargs={"timeout": timeout_s}))

    # ------------------------------------------------------------------ raw chain data

    def chain_id(self) -> int:
        return int(self.w3.eth.chain_id)

    def head(self) -> int:
        return int(self.w3.eth.block_number)

    def block(self, number: int) -> BlockHeader:
        b = self.w3.eth.get_block(number)
        return BlockHeader(
            int(b["number"]), _hex(b["hash"]), _hex(b["parentHash"]), int(b["timestamp"])
        )

    def logs(self, from_block: int, to_block: int, addresses: list[str]) -> list[RawLog]:
        params: FilterParams = {
            "fromBlock": from_block,
            "toBlock": to_block,
            "address": [Web3.to_checksum_address(a) for a in addresses],
        }
        out = []
        for lg in self.w3.eth.get_logs(params):
            out.append(
                RawLog(
                    address=str(lg["address"]).lower(),
                    block_number=int(lg["blockNumber"]),
                    block_hash=_hex(lg["blockHash"]),
                    tx_hash=_hex(lg["transactionHash"]),
                    tx_index=int(lg["transactionIndex"]),
                    log_index=int(lg["logIndex"]),
                    topics=tuple(_hex(t) for t in lg["topics"]),
                    data=bytes(lg["data"]),
                )
            )
        return out

    def transaction(self, tx_hash: str) -> TxInfo:
        t = self.w3.eth.get_transaction(tx_hash)  # type: ignore[arg-type]
        to = t.get("to")
        return TxInfo(
            hash=tx_hash,
            block_number=int(t["blockNumber"]),
            tx_index=int(t["transactionIndex"]),
            from_address=str(t["from"]).lower(),
            to_address=str(to).lower() if to else None,
        )

    # ------------------------------------------------------------------ protocol views at a block

    def contract(self, name: str, address: str) -> Any:
        return self.w3.eth.contract(address=Web3.to_checksum_address(address), abi=abi(name))

    def preview_market(self, pool: str, asset: str, block: int) -> tuple[int, ...]:
        m = (
            self.contract("LendingPool", pool)
            .functions.previewMarket(Web3.to_checksum_address(asset))
            .call(block_identifier=block)
        )
        return tuple(int(x) for x in m)

    def rates(
        self, irm: str, cash: int, debt: int, reserve_factor_bps: int, block: int
    ) -> tuple[int, int, int]:
        """(utilization, borrow rate, supply rate) in RAY per second, as the IRM reports them."""
        fns = self.contract("InterestRateModel", irm).functions
        util = int(fns.utilization(cash, debt).call(block_identifier=block))
        borrow = int(fns.borrowRate(util).call(block_identifier=block))
        supply = int(fns.supplyRate(util, reserve_factor_bps).call(block_identifier=block))
        return util, borrow, supply

    def price(self, oracle: str, asset: str, block: int) -> int | None:
        """WAD price, or None when the adapter rejects the feed (stale, invalid, unavailable)."""
        try:
            return int(
                self.contract("OracleAdapter", oracle)
                .functions.getPrice(Web3.to_checksum_address(asset))
                .call(block_identifier=block)
            )
        except Exception:  # noqa: BLE001 - any revert means "no valid price at this block"
            return None

    def position(self, pool: str, user: str, asset: str, block: int) -> tuple[int, int, int]:
        p = (
            self.contract("LendingPool", pool)
            .functions.getPosition(Web3.to_checksum_address(user), Web3.to_checksum_address(asset))
            .call(block_identifier=block)
        )
        return int(p[0]), int(p[1]), int(p[2])

    def has_code(self, address: str, block: int) -> bool:
        code = self.w3.eth.get_code(Web3.to_checksum_address(address), block_identifier=block)
        return len(code) > 0

    def listed_assets(self, risk: str, block: int) -> list[str]:
        out = (
            self.contract("RiskManager", risk).functions.listedAssets().call(block_identifier=block)
        )
        return [str(a).lower() for a in out]

    def asset_config(self, risk: str, asset: str, block: int) -> dict[str, Any]:
        c = (
            self.contract("RiskManager", risk)
            .functions.getAssetConfig(Web3.to_checksum_address(asset))
            .call(block_identifier=block)
        )
        keys = [o["name"] for o in _struct_fields("RiskManager", "getAssetConfig")]
        return {
            k: (str(v).lower() if isinstance(v, str) else v) for k, v in zip(keys, c, strict=True)
        }

    def token_symbol(self, token: str) -> str:
        return str(self.contract("MockERC20", token).functions.symbol().call())


def _struct_fields(contract: str, fn: str) -> list[dict[str, Any]]:
    for item in abi(contract):
        if item.get("type") == "function" and item.get("name") == fn:
            comps: list[dict[str, Any]] = item["outputs"][0]["components"]
            return comps
    raise KeyError(fn)


def event_topics(contract: str) -> dict[str, dict[str, Any]]:
    """topic0 (hex) -> event ABI for every event of `contract`."""
    return {
        "0x" + event_abi_to_log_topic(e).hex(): e  # type: ignore[arg-type]
        for e in abi(contract)
        if e.get("type") == "event"
    }
