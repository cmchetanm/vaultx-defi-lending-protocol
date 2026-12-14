"""Postgres-backed job queue (no Redis): backfills, reconciliations, notifications.

Jobs are claimed with `SELECT ... FOR UPDATE SKIP LOCKED`, so several workers can run without
double-processing. A failed job is retried with exponential backoff up to `max_attempts`, then
marked `failed` with its last error. Handlers must be idempotent: a crash after the work but
before the status update re-runs the job.
"""

import socket
from collections.abc import Callable
from datetime import UTC, datetime, timedelta
from typing import Any

import structlog
from prometheus_client import Counter
from sqlalchemy import func, select, update
from vaultx_db.models import Job

from .indexer import Indexer
from .reconcile import reconcile
from .redact import describe

log = structlog.get_logger("vaultx.worker")
JOBS = Counter("vaultx_worker_jobs_total", "Jobs processed", ["kind", "outcome"])

Handler = Callable[[Indexer, dict[str, Any]], dict[str, Any]]


def _backfill(ix: Indexer, p: dict[str, Any]) -> dict[str, Any]:
    r = ix.backfill(int(p["from_block"]), int(p["to_block"]))
    return {"newEvents": r.new_events, "touchedPositions": r.touched_positions}


def _reconcile(ix: Indexer, _: dict[str, Any]) -> dict[str, Any]:
    run = reconcile(ix)
    return {"runId": run.id, "block": run.block_number, "mismatches": run.mismatches}


def _notify(_: Indexer, p: dict[str, Any]) -> dict[str, Any]:
    # Stub: delivery (email, webhook) is out of the MVP scope; the event is logged for operators.
    log.info("notification", **p)
    return {"delivered": False, "reason": "notifications are a stub in the MVP"}


HANDLERS: dict[str, Handler] = {
    "backfill": _backfill,
    "reconcile": _reconcile,
    "notify": _notify,
}


def enqueue(ix: Indexer, kind: str, payload: dict[str, Any], max_attempts: int = 5) -> int:
    if kind not in HANDLERS:
        raise ValueError(f"unknown job kind {kind}")
    with ix.sessions.begin() as s:
        job = Job(kind=kind, payload=payload, max_attempts=max_attempts)
        s.add(job)
        s.flush()
        return job.id


def schedule_reconcile(ix: Indexer, interval_s: float) -> int | None:
    """Enqueue a reconciliation if none is pending and the newest one is older than `interval_s`.

    State lives in the jobs table, so restarts and several workers do not multiply the schedule
    (two workers racing may both enqueue once; reconciliation is read-only, so that is harmless).
    """
    if interval_s <= 0:
        return None
    with ix.sessions() as s:
        pending = s.execute(
            select(func.count())
            .select_from(Job)
            .where(Job.kind == "reconcile", Job.status.in_(("queued", "running")))
        ).scalar_one()
        newest = s.execute(
            select(func.max(Job.created_at)).where(Job.kind == "reconcile")
        ).scalar_one()
    recent = newest is not None and datetime.now(UTC) - newest < timedelta(seconds=interval_s)
    if pending or recent:
        return None
    return enqueue(ix, "reconcile", {"scheduled": True})


def run_one(ix: Indexer, worker_id: str | None = None) -> Job | None:
    """Claim and run at most one ready job. Returns it (with its final status) or None."""
    wid = worker_id or f"{socket.gethostname()}-{ix.s.worker_id}"
    now = datetime.now(UTC)
    with ix.sessions.begin() as s:
        job = s.execute(
            select(Job)
            .where(Job.status == "queued", Job.run_after <= now)
            .order_by(Job.id)
            .limit(1)
            .with_for_update(skip_locked=True)
        ).scalar_one_or_none()
        if job is None:
            return None
        job.status, job.locked_by, job.locked_at = "running", wid, now
        job.attempts += 1
        job_id, kind, payload, attempts, max_attempts = (
            job.id,
            job.kind,
            dict(job.payload),
            job.attempts,
            job.max_attempts,
        )

    try:
        result = HANDLERS[kind](ix, payload)
    except Exception as exc:  # noqa: BLE001 - every failure is recorded on the job
        final = attempts >= max_attempts
        backoff = timedelta(seconds=min(300, 2**attempts))
        with ix.sessions.begin() as s:
            s.execute(
                update(Job)
                .where(Job.id == job_id)
                .values(
                    status="failed" if final else "queued",
                    last_error=f"{type(exc).__name__}: {describe(exc, 2000)}"[:2000],
                    run_after=datetime.now(UTC) + backoff,
                    locked_by=None,
                    finished_at=datetime.now(UTC) if final else None,
                )
            )
        JOBS.labels(kind, "failed" if final else "retry").inc()
        log.warning("job_failed", job=job_id, kind=kind, attempt=attempts, final=final)
    else:
        with ix.sessions.begin() as s:
            s.execute(
                update(Job)
                .where(Job.id == job_id)
                .values(status="done", result=result, finished_at=datetime.now(UTC))
            )
        JOBS.labels(kind, "done").inc()
        log.info("job_done", job=job_id, kind=kind, **result)

    with ix.sessions() as s:
        return s.get(Job, job_id)
