"""In-process token-bucket rate limit per client IP.

Sufficient for a single API replica (the deployment this project ships). Several replicas would
need a shared store; see docs/adr/0011-indexer-and-api.md.
"""

import threading
import time


class TokenBucketLimiter:
    def __init__(self, per_minute: int, max_clients: int = 10_000) -> None:
        self.capacity = float(per_minute)
        self.refill_per_s = per_minute / 60.0
        self.max_clients = max_clients
        self._buckets: dict[str, tuple[float, float]] = {}  # key -> (tokens, last refill time)
        self._lock = threading.Lock()

    def take(self, key: str, now: float | None = None) -> float:
        """Spend one token. Returns 0 when allowed, else the seconds until a token is available."""
        now = time.monotonic() if now is None else now
        with self._lock:
            tokens, last = self._buckets.get(key, (self.capacity, now))
            tokens = min(self.capacity, tokens + (now - last) * self.refill_per_s)
            if tokens >= 1:
                self._store(key, tokens - 1, now)
                return 0.0
            self._store(key, tokens, now)
            return (1 - tokens) / self.refill_per_s

    def _store(self, key: str, tokens: float, now: float) -> None:
        if key not in self._buckets and len(self._buckets) >= self.max_clients:
            # bounded memory: drop full buckets first (idle clients), else the oldest entry
            full = [k for k, (t, _) in self._buckets.items() if t >= self.capacity - 1e-9]
            for k in full or [next(iter(self._buckets))]:
                del self._buckets[k]
        self._buckets[key] = (tokens, now)
