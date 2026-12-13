"""Complete a deployment manifest from the broadcast record (run after `forge script --broadcast`).

    python contracts/script/finalize_manifest.py <chainId>

Adds to contracts/deployments/<chainId>.json, from facts only:
- `deploymentBlock`, and per contract its address, creation transaction hash and block (mined receipts only);
- `transactions`: every broadcast transaction hash with its status;
- `compiler`: solc version and settings from foundry.toml; `sourceCommit`: the commit forge recorded;
- `verification` (chains with an Etherscan explorer, when ETHERSCAN_API_KEY is set): what Etherscan reports
  for each address right now, with the time of the check. Nothing is marked verified without that answer.

Safe to re-run (e.g. to refresh the verification status). Standard library only.
"""

import json
import os
import sys
import time
import tomllib
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

CONTRACTS = Path(__file__).resolve().parents[1]
EXPLORERS = {11155111: "https://sepolia.etherscan.io", 1: "https://etherscan.io"}
ETHERSCAN_API = "https://api.etherscan.io/v2/api"


def _int(x: str | int) -> int:
    return int(x, 16) if isinstance(x, str) else int(x)


def build(chain_id: int, manifest: dict[str, Any], run: dict[str, Any], toml: dict[str, Any]) -> dict[str, Any]:
    receipts = {r["transactionHash"].lower(): r for r in run["receipts"]}
    created: dict[str, list[dict[str, Any]]] = {}
    txs = []
    for t in run["transactions"]:
        h = t["hash"].lower() if t.get("hash") else None
        r = receipts.get(h) if h else None
        status = "pending" if r is None else ("success" if _int(r["status"]) == 1 else "reverted")
        txs.append({"hash": h, "type": t["transactionType"], "contract": t.get("contractName"),
                    "function": t.get("function"), "status": status,
                    "block": _int(r["blockNumber"]) if r else None})
        if t["transactionType"] == "CREATE" and status == "success" and r is not None:
            created.setdefault(t["contractName"], []).append({
                "address": t["contractAddress"], "txHash": h, "block": _int(r["blockNumber"]),
            })
    mined = [x["block"] for x in txs if x["block"] is not None]
    profile = toml["profile"]["default"]
    out = dict(manifest)
    out["deploymentBlock"] = min(mined) if mined else None
    out["contracts"] = created
    out["transactions"] = txs
    out["allTransactionsSucceeded"] = all(x["status"] == "success" for x in txs)
    out["compiler"] = {
        "solc": profile["solc_version"],
        "optimizer": profile.get("optimizer", False),
        "optimizerRuns": profile.get("optimizer_runs"),
        "evmVersion": profile.get("evm_version"),
        "viaIR": profile.get("via_ir", False),
    }
    out["sourceCommit"] = run.get("commit")
    if chain_id in EXPLORERS:
        out["explorer"] = EXPLORERS[chain_id]
    return out


def etherscan_verified(chain_id: int, address: str, key: str) -> bool | None:
    """True/False as Etherscan reports it; None when the API gives no clear answer."""
    q = urllib.parse.urlencode({"chainid": chain_id, "module": "contract", "action": "getsourcecode",
                                "address": address, "apikey": key})
    with urllib.request.urlopen(f"{ETHERSCAN_API}?{q}", timeout=30) as resp:  # noqa: S310 - fixed https URL
        body = json.load(resp)
    if body.get("status") != "1" or not isinstance(body.get("result"), list):
        return None
    return bool(body["result"][0].get("SourceCode"))


def main() -> None:
    chain_id = int(sys.argv[1])
    path = CONTRACTS / "deployments" / f"{chain_id}.json"
    run_path = CONTRACTS / "broadcast" / "Deploy.s.sol" / str(chain_id) / "run-latest.json"
    manifest = json.loads(path.read_text())
    run = json.loads(run_path.read_text())
    toml = tomllib.loads((CONTRACTS / "foundry.toml").read_text())
    out = build(chain_id, manifest, run, toml)

    key = os.environ.get("ETHERSCAN_API_KEY", "")
    if chain_id in EXPLORERS and key and "your-" not in key:
        status: dict[str, Any] = {}
        for name, items in out["contracts"].items():
            for i, c in enumerate(items):
                label = name if len(items) == 1 else f"{name}#{i + 1}"
                status[label] = {"address": c["address"], "verified": etherscan_verified(chain_id, c["address"], key)}
                time.sleep(0.25)  # stay under the free API rate limit
        out["verification"] = {"source": "Etherscan API getsourcecode",
                               "checkedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                               "contracts": status}
    path.write_text(json.dumps(out, indent=2) + "\n")
    print(f"manifest completed: {path}")
    print(f"  deployment block {out['deploymentBlock']}, {len(out['transactions'])} transactions, "
          f"all succeeded: {out['allTransactionsSucceeded']}")
    if "verification" in out:
        v = out["verification"]["contracts"]
        print(f"  verified on Etherscan: {sum(1 for x in v.values() if x['verified'])}/{len(v)}")


if __name__ == "__main__":
    main()
