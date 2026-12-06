"""Decode raw logs with the exported contract ABIs (`vaultx_indexer/abi`, from `make abi`).

Decoded arguments are JSON-safe: addresses are lowercase hex, integers are decimal strings
(uint256 does not fit a JSON number), and structs become objects.
"""

from dataclasses import dataclass
from typing import Any

from eth_abi.abi import decode as abi_decode

from .chain import RawLog, event_topics


@dataclass(frozen=True)
class DecodedEvent:
    name: str
    args: dict[str, Any]


def _type_str(inp: dict[str, Any]) -> str:
    t: str = inp["type"]
    if t.startswith("tuple"):
        inner = ",".join(_type_str(c) for c in inp["components"])
        return f"({inner}){t[5:]}"
    return t


def _json(value: Any, inp: dict[str, Any]) -> Any:
    t: str = inp["type"]
    if t == "tuple":
        return {c["name"]: _json(v, c) for v, c in zip(value, inp["components"], strict=True)}
    if t == "address":
        return str(value).lower()
    if t.startswith(("uint", "int")):
        return str(int(value))
    if t == "bool":
        return bool(value)
    if t.startswith("bytes"):
        return "0x" + bytes(value).hex()
    return value


class Decoder:
    """Decodes the events of the given contracts; unknown topics (AuthorityUpdated) are skipped."""

    def __init__(self, contracts: dict[str, str]) -> None:
        # address -> topic0 -> event ABI
        self._by_address = {addr.lower(): event_topics(name) for addr, name in contracts.items()}

    def decode(self, log: RawLog) -> DecodedEvent | None:
        events = self._by_address.get(log.address)
        if events is None or not log.topics:
            return None
        ev = events.get(log.topics[0])
        if ev is None:
            return None
        indexed = [i for i in ev["inputs"] if i["indexed"]]
        plain = [i for i in ev["inputs"] if not i["indexed"]]
        args: dict[str, Any] = {}
        for inp, topic in zip(indexed, log.topics[1:], strict=True):
            (value,) = abi_decode([_type_str(inp)], bytes.fromhex(topic[2:]))
            args[inp["name"]] = _json(value, inp)
        values = abi_decode([_type_str(i) for i in plain], log.data) if plain else ()
        for inp, value in zip(plain, values, strict=True):
            args[inp["name"]] = _json(value, inp)
        return DecodedEvent(ev["name"], args)
