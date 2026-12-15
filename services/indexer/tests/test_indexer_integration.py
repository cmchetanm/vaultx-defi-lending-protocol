"""Indexer against a real Anvil chain and Postgres (see conftest.py)."""

from typing import Any

import pytest
from sqlalchemy import delete, func, select, text, update
from vaultx_db.models import (
    Block,
    Event,
    IndexerCheckpoint,
    Job,
    Liquidation,
    Market,
    MarketSnapshot,
    Position,
    PositionEvent,
    ReconciliationRun,
    Transaction,
)
from vaultx_indexer.chain import Chain, RawLog
from vaultx_indexer.indexer import ChainMovedError, DeepReorgError, Indexer
from vaultx_indexer.reconcile import reconcile
from vaultx_indexer.worker import enqueue, run_one, schedule_reconcile

from .conftest import CONTRACTS
from .protocol import Protocol

CONTRACTS_DEPLOYMENTS = CONTRACTS / "deployments"

USDC, WETH, WBTC = 10**6, 10**18, 10**8


def activity(p: Protocol) -> None:
    """Every position-changing event type, including a liquidation (Scenarios 1-6)."""
    p.supply(p.bob, "USDC", 100_000 * USDC)
    p.supply(p.bob, "WETH", 50 * WETH)
    p.deposit(p.alice, "WETH", 10 * WETH)
    p.borrow(p.alice, "USDC", 15_000 * USDC)
    p.deposit(p.carol, "WBTC", 1 * WBTC)
    p.borrow(p.carol, "WETH", 5 * WETH)
    p.warp(30 * 86_400)
    p.repay(p.alice, "USDC", 1_000 * USDC)
    p.withdraw(p.bob, "WETH", 1 * WETH)
    p.set_price("WETH", 1_700)
    p.liquidate(p.alice, "USDC", "WETH", 2**256 - 1)
    p.withdraw_collateral(p.carol, "WBTC", 10**6)


def count(ix: Indexer, model: Any) -> int:
    with ix.sessions() as s:
        return int(s.execute(select(func.count()).select_from(model)).scalar_one())


def checkpoint(ix: Indexer) -> IndexerCheckpoint:
    with ix.sessions() as s:
        return s.execute(select(IndexerCheckpoint)).scalar_one()


def assert_positions_match_chain(ix: Indexer, p: Protocol) -> None:
    run = reconcile(ix)
    assert run.ok, run.details
    with ix.sessions() as s:
        rows = s.execute(select(Position)).scalars().all()
    assert rows, "no positions indexed"
    for r in rows:
        sym = next(k for k, a in p.dep.assets.items() if a.token == r.asset)
        assert (int(r.supply_shares), int(r.debt_shares), int(r.collateral)) == p.position(
            r.user_address, sym, checkpoint(ix).last_block
        )


# ---------------------------------------------------------------------------- happy path


def test_indexes_every_event_and_projections_match_chain(indexer: Indexer, protocol: Protocol):
    activity(protocol)
    indexer.run_until_caught_up()

    cp = checkpoint(indexer)
    assert cp.last_block == protocol.head()
    expected_logs = [
        lg
        for lg in indexer.chain.logs(
            0, cp.last_block, [indexer.dep.lending_pool, indexer.dep.risk_manager]
        )
        if indexer.decoder.decode(lg) is not None
    ]
    assert count(indexer, Event) == len(expected_logs)
    assert_positions_match_chain(indexer, protocol)

    with indexer.sessions() as s:
        liq = s.execute(select(Liquidation)).scalar_one()
        assert liq.borrower == protocol.alice.lower()
        assert int(liq.debt_shares) > 0 and int(liq.seized) > 0 and int(liq.protocol_fee) > 0
        legs = s.execute(select(PositionEvent).where(PositionEvent.event_id == liq.event_id))
        assert {pe.kind for pe in legs.scalars()} == {"liquidated_debt", "liquidated_collateral"}
        assert {m.symbol for m in s.execute(select(Market)).scalars()} == {"USDC", "WETH", "WBTC"}
        snap = s.execute(
            select(MarketSnapshot).order_by(MarketSnapshot.block_number.desc()).limit(1)
        ).scalar_one()
        assert snap.price_wad is not None
        tx = s.get(Transaction, (indexer.cid, liq.tx_hash))
        assert tx is not None and tx.from_address == protocol.liquidator.lower()


def test_market_snapshot_equals_contract_view_at_its_block(indexer: Indexer, protocol: Protocol):
    activity(protocol)
    indexer.run_until_caught_up()
    with indexer.sessions() as s:
        snaps = s.execute(select(MarketSnapshot)).scalars().all()
    for snap in snaps[-3:]:
        onchain = indexer.chain.preview_market(
            indexer.dep.lending_pool, snap.asset, snap.block_number
        )
        stored = (
            snap.total_supply_shares,
            snap.supply_index,
            snap.total_debt_shares,
            snap.borrow_index,
            snap.cash,
            snap.reserves,
            snap.total_collateral,
        )
        assert tuple(int(x) for x in stored) == onchain[:7]
        # rates come from the IRM (vector-tested in Foundry); here: wired to the right inputs
        ray = 10**27
        debt = -(-int(snap.total_debt_shares) * int(snap.borrow_index) // ray)
        util = debt * ray // (int(snap.cash) + debt) if debt else 0
        assert int(snap.utilization_ray) == util
        if debt:
            assert int(snap.borrow_rate_ray) > 0
            assert 0 < int(snap.supply_rate_ray) <= int(snap.borrow_rate_ray) * util // ray
    assert any(int(s.utilization_ray) > 0 for s in snaps[-3:]), "no market with debt was checked"
    from prometheus_client import REGISTRY

    labels = {"chain_id": str(indexer.cid), "symbol": "USDC"}
    gauge = REGISTRY.get_sample_value("vaultx_indexer_market_utilization", labels)
    assert gauge is not None and 0 < gauge < 1


# ---------------------------------------------------------------------------- idempotency


def test_reingesting_the_same_range_changes_nothing(indexer: Indexer, protocol: Protocol):
    activity(protocol)
    indexer.run_until_caught_up()
    before = (count(indexer, Event), count(indexer, PositionEvent), count(indexer, Position))
    r = indexer.backfill(0, checkpoint(indexer).last_block)
    assert r.new_events == 0
    assert (
        count(indexer, Event),
        count(indexer, PositionEvent),
        count(indexer, Position),
    ) == before
    assert_positions_match_chain(indexer, protocol)


class DuplicatingChain(Chain):
    """Delivers every log twice, as a flaky RPC or an overlapping range would."""

    def logs(self, from_block: int, to_block: int, addresses: list[str]) -> list[RawLog]:
        out = super().logs(from_block, to_block, addresses)
        return out + out


def test_duplicate_logs_within_a_batch_are_stored_once(protocol, settings, engine, deployment):
    activity(protocol)
    ix = Indexer(settings, engine, chain=DuplicatingChain(settings.rpc_url), deployment=deployment)
    ix.bootstrap()
    ix.run_until_caught_up()
    assert_positions_match_chain(ix, protocol)


# ---------------------------------------------------------------------------- reorgs


def test_reorg_rolls_back_orphaned_blocks_and_replays_the_new_fork(indexer, protocol):
    protocol.supply(protocol.bob, "USDC", 100_000 * USDC)
    protocol.deposit(protocol.alice, "WETH", 10 * WETH)
    indexer.run_until_caught_up()
    fork_point = protocol.snapshot()

    # fork A: alice borrows (will be orphaned)
    protocol.borrow(protocol.alice, "USDC", 5_000 * USDC)
    protocol.mine(2)
    indexer.run_until_caught_up()
    assert checkpoint(indexer).last_block == protocol.head()
    with indexer.sessions() as s:
        assert s.execute(select(PositionEvent).where(PositionEvent.kind == "borrow")).first()

    # fork B replaces it: carol supplies instead, and the new fork is longer
    protocol.revert(fork_point)
    protocol.supply(protocol.carol, "WETH", 3 * WETH)
    protocol.mine(3)
    indexer.run_until_caught_up()

    cp = checkpoint(indexer)
    assert cp.reorgs == 1 and cp.last_reorg_depth is not None and cp.last_reorg_depth >= 1
    with indexer.sessions() as s:
        assert (
            s.execute(select(PositionEvent).where(PositionEvent.kind == "borrow")).first() is None
        )
        stored = s.execute(select(Block.number, Block.hash)).all()
    for number, h in stored:  # every stored block is on the canonical chain
        assert indexer.chain.block(number).hash == h
    assert protocol.position(protocol.alice, "USDC")[1] == 0
    assert_positions_match_chain(indexer, protocol)


def test_reorg_to_a_shorter_chain(indexer, protocol):
    protocol.supply(protocol.bob, "USDC", 1_000 * USDC)
    indexer.run_until_caught_up()
    fork_point = protocol.snapshot()
    protocol.supply(protocol.bob, "USDC", 2_000 * USDC)
    protocol.mine(5)
    indexer.run_until_caught_up()
    protocol.revert(fork_point)  # the head is now below the checkpoint
    protocol.mine(1)
    indexer.run_until_caught_up()
    assert checkpoint(indexer).reorgs == 1
    assert_positions_match_chain(indexer, protocol)


def test_reorg_deeper_than_the_limit_stops_the_indexer(protocol, settings, engine, deployment):
    settings.max_reorg_depth = 2
    ix = Indexer(settings, engine, deployment=deployment)
    ix.bootstrap()
    protocol.supply(protocol.bob, "USDC", 1_000 * USDC)
    ix.run_until_caught_up()
    fork_point = protocol.snapshot()
    protocol.supply(protocol.bob, "USDC", 1_000 * USDC)
    protocol.mine(6)
    ix.run_until_caught_up()
    last = checkpoint(ix).last_block
    protocol.revert(fork_point)
    protocol.mine(8)
    with pytest.raises(DeepReorgError):
        ix.run_once()
    assert checkpoint(ix).last_block == last, "nothing was rolled back"


class ForkedLogChain(Chain):
    """Returns logs whose block hash disagrees with the header (the chain reorged mid-batch)."""

    def logs(self, from_block: int, to_block: int, addresses: list[str]) -> list[RawLog]:
        out = super().logs(from_block, to_block, addresses)
        return [RawLog(**{**vars(lg), "block_hash": "0x" + "ab" * 32}) for lg in out]


def test_logs_from_another_fork_abort_the_batch(protocol, settings, engine, deployment):
    protocol.supply(protocol.bob, "USDC", 1_000 * USDC)
    ix = Indexer(settings, engine, chain=ForkedLogChain(settings.rpc_url), deployment=deployment)
    ix.bootstrap()
    first_log = min(
        lg.block_number
        for lg in Chain(settings.rpc_url).logs(0, protocol.head(), [deployment.lending_pool])
    )
    with pytest.raises(ChainMovedError):
        ix.run_until_caught_up()
    assert count(ix, Event) == 0, "the batch with forked logs wrote nothing"
    assert checkpoint(ix).last_block < first_log


# ---------------------------------------------------------------------------- restarts and gaps


def test_restart_resumes_from_the_checkpoint(protocol, settings, engine, deployment):
    protocol.supply(protocol.bob, "USDC", 100_000 * USDC)
    first = Indexer(settings, engine, deployment=deployment)
    first.bootstrap()
    first.run_until_caught_up()
    stop = checkpoint(first).last_block
    events_before = count(first, Event)

    activity(protocol)  # happens while the indexer is down
    second = Indexer(settings, engine, deployment=deployment)  # fresh process, same database
    second.bootstrap()
    r = second.run_once()
    assert r.from_block == stop + 1, "resumed exactly after the checkpoint"
    second.run_until_caught_up()
    assert count(second, Event) > events_before
    assert_positions_match_chain(second, protocol)


class CrashingChain(Chain):
    """Fails while fetching transactions, i.e. after events were written in the open transaction."""

    def transaction(self, tx_hash):  # type: ignore[no-untyped-def]
        raise ConnectionError("RPC dropped")


def test_crash_mid_batch_commits_nothing(protocol, settings, engine, deployment):
    protocol.supply(protocol.bob, "USDC", 1_000 * USDC)
    ix = Indexer(settings, engine, chain=CrashingChain(settings.rpc_url), deployment=deployment)
    ix.bootstrap()
    first_log = min(
        lg.block_number for lg in ix.chain.logs(0, protocol.head(), [deployment.lending_pool])
    )
    with pytest.raises(ConnectionError):
        ix.run_until_caught_up()
    # earlier, log-free batches committed; the batch that crashed left no trace
    assert count(ix, Event) == 0 and count(ix, PositionEvent) == 0
    assert checkpoint(ix).last_block < first_log

    healthy = Indexer(settings, engine, deployment=deployment)
    healthy.run_until_caught_up()
    assert_positions_match_chain(healthy, protocol)


def test_missed_event_is_detected_and_repaired_by_a_backfill_job(indexer, protocol):
    activity(protocol)
    indexer.run_until_caught_up()
    # simulate a log the RPC never returned: drop one Borrow and its projection
    with indexer.sessions.begin() as s:
        ev = s.execute(select(Event).where(Event.name == "Borrow").limit(1)).scalar_one()
        key = (ev.args["user"], ev.args["asset"])
        s.execute(delete(Event).where(Event.id == ev.id))
        indexer.recompute_positions(s, {key})

    run = reconcile(indexer)
    assert not run.ok and run.mismatches >= 1
    assert any(d["user"] == key[0] and d["asset"] == key[1] for d in run.details)

    job_id = enqueue(
        indexer, "backfill", {"from_block": 0, "to_block": checkpoint(indexer).last_block}
    )
    job = run_one(indexer)
    assert job is not None and job.id == job_id and job.status == "done"
    assert job.result == {"newEvents": 1, "touchedPositions": 1}
    assert_positions_match_chain(indexer, protocol)


def test_reconciliation_reports_tampered_projection(indexer, protocol):
    protocol.deposit(protocol.alice, "WETH", 2 * WETH)
    indexer.run_until_caught_up()
    with indexer.sessions.begin() as s:
        s.execute(update(Position).values(collateral=Position.collateral + 1))
    run = reconcile(indexer)
    assert not run.ok
    assert run.details[0]["fields"]["collateral"] == {
        "indexed": str(2 * WETH + 1),
        "onchain": str(2 * WETH),
    }


def test_idle_poll_refreshes_the_heartbeat(indexer, protocol):
    indexer.run_until_caught_up()
    before = checkpoint(indexer).updated_at
    r = indexer.run_once()  # nothing new on chain
    assert r.from_block == r.to_block
    assert checkpoint(indexer).updated_at > before


# ---------------------------------------------------------------------------- worker


def test_failing_job_is_retried_then_marked_failed(indexer, protocol):
    indexer.run_until_caught_up()
    above = checkpoint(indexer).last_block + 100  # backfill above the checkpoint is refused
    job_id = enqueue(indexer, "backfill", {"from_block": 0, "to_block": above}, max_attempts=2)
    job = run_one(indexer)
    assert job is not None and job.status == "queued" and job.attempts == 1
    assert job.last_error is not None and "above the checkpoint" in job.last_error
    with indexer.sessions.begin() as s:  # skip the backoff wait
        s.execute(update(Job).where(Job.id == job_id).values(run_after=func.now()))
    job = run_one(indexer)
    assert job is not None and job.status == "failed" and job.attempts == 2
    assert run_one(indexer) is None


def test_reconcile_job(indexer, protocol):
    protocol.supply(protocol.bob, "USDC", 1_000 * USDC)
    indexer.run_until_caught_up()
    enqueue(indexer, "reconcile", {})
    job = run_one(indexer)
    assert job is not None and job.status == "done" and job.result["mismatches"] == 0


def test_reconcile_reads_one_snapshot_while_the_indexer_commits(
    indexer, protocol, settings, engine, deployment, monkeypatch
):
    """F-040: a batch committed by the running indexer in the middle of a reconciliation must not be
    compared with the chain at the older checkpoint block (found by the first GitHub CI run)."""
    protocol.supply(protocol.bob, "USDC", 1_000 * USDC)
    indexer.run_until_caught_up()
    protocol.supply(protocol.bob, "USDC", 2_000 * USDC)  # not indexed yet

    # the indexer process, running concurrently with the reconciliation
    other = Indexer(settings, engine, deployment=deployment)
    other.bootstrap()
    read_position = indexer.chain.position
    calls = 0

    def position_while_indexer_commits(*args: Any) -> Any:
        nonlocal calls
        calls += 1
        if calls == 1:
            other.run_until_caught_up()  # commits the second supply mid-reconciliation
        return read_position(*args)

    monkeypatch.setattr(indexer.chain, "position", position_while_indexer_commits)
    run = reconcile(indexer)
    assert calls >= 1
    assert run.ok, run.details  # under READ COMMITTED the USDC totals were reported as drift
    monkeypatch.undo()
    assert reconcile(indexer).ok  # and the next run checks the newer block


def test_reconcile_during_an_unrepaired_reorg_records_nothing(indexer, protocol):
    protocol.supply(protocol.bob, "USDC", 1_000 * USDC)
    indexer.run_until_caught_up()
    fork_point = protocol.snapshot()
    protocol.supply(protocol.bob, "USDC", 2_000 * USDC)
    indexer.run_until_caught_up()
    protocol.revert(fork_point)  # the indexer has not seen this yet
    protocol.mine(3)
    with pytest.raises(ChainMovedError, match="reorged out"):
        reconcile(indexer)  # without the check, the orphaned supply was reported as drift
    with indexer.sessions() as s:
        assert s.execute(select(func.count()).select_from(ReconciliationRun)).scalar_one() == 0
    indexer.run_until_caught_up()
    assert reconcile(indexer).ok


def test_scheduled_reconcile_respects_interval_and_pending_jobs(indexer, protocol):
    indexer.run_until_caught_up()
    assert schedule_reconcile(indexer, 0) is None  # disabled
    first = schedule_reconcile(indexer, 3600)
    assert first is not None
    assert schedule_reconcile(indexer, 0.001) is None  # one is already queued
    job = run_one(indexer)
    assert job is not None and job.id == first and job.status == "done"
    assert schedule_reconcile(indexer, 3600) is None  # the last one is recent
    with indexer.sessions.begin() as s:  # age it past the interval
        s.execute(update(Job).values(created_at=func.now() - text("interval '2 hours'")))
    assert schedule_reconcile(indexer, 3600) is not None


def test_bootstrap_refuses_a_different_chain(protocol, settings, engine, deployment):
    from dataclasses import replace

    ix = Indexer(settings, engine, deployment=replace(deployment, chain_id=11155111))
    with pytest.raises(RuntimeError, match="chain id"):
        ix.bootstrap()


def test_cli_once_and_enqueue(protocol, settings, engine, deployment, monkeypatch, capsys):
    from vaultx_indexer import cli

    manifest = next((CONTRACTS_DEPLOYMENTS).glob(f"test-{settings.rpc_url.rsplit(':', 1)[1]}.json"))
    monkeypatch.setenv("VAULTX_RPC_URL", settings.rpc_url)
    monkeypatch.setenv("VAULTX_DEPLOYMENT_MANIFEST", str(manifest))
    monkeypatch.setenv("VAULTX_BATCH_BLOCKS", "100000")
    protocol.supply(protocol.bob, "USDC", 1_000 * USDC)
    cli.main(["once"])
    with Indexer(settings, engine, deployment=deployment).sessions() as s:
        assert s.execute(select(IndexerCheckpoint.last_block)).scalar_one() == protocol.head()
    cli.main(["enqueue", "reconcile"])
    assert capsys.readouterr().out.strip().isdigit()
    with pytest.raises(SystemExit):
        cli.main(["enqueue", "backfill", "1"])  # needs FROM TO
