"""`vaultx-indexer` command line.

vaultx-indexer run                 poll forever (indexer loop + metrics endpoint)
vaultx-indexer once                one iteration, then exit
vaultx-indexer worker              process queued jobs forever
vaultx-indexer enqueue backfill FROM TO | reconcile
"""

import argparse
import logging
import sys
import time

import structlog
from prometheus_client import start_http_server
from vaultx_db import make_engine

from .config import IndexerSettings
from .indexer import ChainMovedError, DeepReorgError, Indexer
from .redact import describe
from .worker import enqueue, run_one, schedule_reconcile

log = structlog.get_logger("vaultx.cli")


def _configure_logging() -> None:
    logging.basicConfig(format="%(message)s", level=logging.INFO)
    structlog.configure(
        processors=[
            structlog.contextvars.merge_contextvars,
            structlog.processors.add_log_level,
            structlog.processors.TimeStamper(fmt="iso", utc=True),
            structlog.processors.JSONRenderer(),
        ],
        # logs to stderr; stdout carries command output (e.g. the job id from `enqueue`)
        logger_factory=structlog.PrintLoggerFactory(file=sys.stderr),
    )


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(prog="vaultx-indexer")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("run")
    sub.add_parser("once")
    sub.add_parser("worker")
    enq = sub.add_parser("enqueue")
    enq.add_argument("kind", choices=["backfill", "reconcile"])
    enq.add_argument("range", nargs="*", type=int)
    args = parser.parse_args(argv)

    _configure_logging()
    settings = IndexerSettings()
    if not settings.rpc_url.strip():
        parser.error("VAULTX_RPC_URL is empty: set it to the chain's RPC endpoint")
    ix = Indexer(settings, make_engine())
    ix.bootstrap()

    if args.cmd == "once":
        ix.run_once()
    elif args.cmd == "run":
        start_http_server(settings.metrics_port, addr=settings.metrics_addr)
        while True:
            try:
                caught_up = ix.run_once().at_head
            except ChainMovedError as exc:
                log.warning("chain_moved", error=describe(exc))
                caught_up = False
            except DeepReorgError as exc:
                log.critical("deep_reorg", error=describe(exc), runbook="docs/runbooks/reorg.md")
                raise SystemExit(2) from exc
            except Exception as exc:  # noqa: BLE001 - keep polling; RPC/DB outages are transient
                log.error("iteration_failed", error=type(exc).__name__, detail=describe(exc))
                caught_up = True
            if caught_up:
                time.sleep(settings.poll_interval_s)
    elif args.cmd == "worker":
        start_http_server(settings.metrics_port + 1, addr=settings.metrics_addr)
        while True:
            schedule_reconcile(ix, settings.reconcile_interval_s)
            if run_one(ix) is None:
                time.sleep(settings.poll_interval_s)
    elif args.cmd == "enqueue":
        payload = {}
        if args.kind == "backfill":
            if len(args.range) != 2:
                parser.error("backfill needs FROM TO")
            payload = {"from_block": args.range[0], "to_block": args.range[1]}
        print(enqueue(ix, args.kind, payload))


if __name__ == "__main__":
    main()
