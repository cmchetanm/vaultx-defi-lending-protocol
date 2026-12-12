#!/usr/bin/env bash
# End-to-end UI tests: fresh Anvil + full deployment + Vite dev server with the E2E mock wallet, then Playwright.
# E2E_STACK=full also runs the real backend against the compose Postgres (make up): a fresh `vaultx_e2e`
# database, the indexer, the job worker and the API, and runs e2e/scenario.spec.ts; otherwise the API is down
# by design and e2e/journey.spec.ts runs.
# PLAYWRIGHT_DOCKER=1 runs the browser in the pinned official image (hosts Playwright no longer supports, e.g.
# Ubuntu 20.04). Starts and stops only its own processes.
set -euo pipefail
cd "$(dirname "$0")/.."
WEB=$(pwd)
ROOT=$(cd ../.. && pwd)
ANVIL_PORT=${E2E_ANVIL_PORT:-8546}
WEB_PORT=${E2E_WEB_PORT:-5174}
RPC="http://127.0.0.1:${ANVIL_PORT}"
MANIFEST="$ROOT/contracts/deployments/test-e2e.json"
IMAGE="mcr.microsoft.com/playwright:v1.66.0-noble@sha256:34fd38488e4367bb217f88795119f8f07eb2822ee8684d7f24d3430945319bbe"
LOGS="${E2E_LOG_DIR:-$WEB/e2e/.run}"
mkdir -p "$LOGS"
pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; rm -f "$MANIFEST"; }
trap cleanup EXIT
# refuse to start over another run's leftovers: tests would silently talk to the wrong servers
for port in "$ANVIL_PORT" "$WEB_PORT" ${E2E_STACK:+8011}; do
  if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then echo "port $port is already in use; stop that process first" >&2; exit 1; fi
done

anvil --port "$ANVIL_PORT" --chain-id 31337 --silent &
pids+=($!)
for _ in $(seq 50); do cast block-number --rpc-url "$RPC" >/dev/null 2>&1 && break; sleep 0.2; done

(cd "$ROOT/contracts" && DEPLOYMENT_FILE=test-e2e.json forge script script/Deploy.s.sol --rpc-url "$RPC" \
  --broadcast --unlocked --sender 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 --slow >"$LOGS/deploy.log" 2>&1)
mkdir -p e2e/.run && cp "$MANIFEST" e2e/.run/deployment.json  # inside apps/web, so the Docker runner sees it too

API_URL="http://127.0.0.1:9"  # nothing listens: the API is "down"
SPECS=("e2e/journey.spec.ts")
if [[ "${E2E_STACK:-}" == "full" ]]; then
  ADMIN_DB=${VAULTX_TEST_DATABASE_URL:-postgresql+psycopg://vaultx:vaultx@localhost:5433/vaultx}
  export VAULTX_DATABASE_URL="${ADMIN_DB%/*}/vaultx_e2e"
  PY="$ROOT/.venv/bin"
  "$PY/python" - "$ADMIN_DB" <<'PYEOF'
import sys
from sqlalchemy import create_engine, text
with create_engine(sys.argv[1], isolation_level="AUTOCOMMIT").connect() as c:
    c.execute(text("DROP DATABASE IF EXISTS vaultx_e2e WITH (FORCE)"))
    c.execute(text("CREATE DATABASE vaultx_e2e"))
PYEOF
  "$PY/alembic" -c "$ROOT/packages/vaultx-db/alembic.ini" upgrade head >"$LOGS/migrate.log" 2>&1
  export VAULTX_RPC_URL="$RPC" VAULTX_DEPLOYMENT_MANIFEST="$MANIFEST" VAULTX_POLL_INTERVAL_S=0.3 \
    VAULTX_BATCH_BLOCKS=50 VAULTX_SNAPSHOT_INTERVAL_BLOCKS=5
  VAULTX_METRICS_PORT=9201 "$PY/vaultx-indexer" run >"$LOGS/indexer.log" 2>&1 &
  INDEXER_PID=$!; pids+=("$INDEXER_PID")
  # the backend-outage test asks for the indexer to stop by creating this file (works from the browser
  # container too, which cannot signal host processes)
  rm -f e2e/.run/stop-indexer
  (while sleep 0.2; do
     if [[ -f e2e/.run/stop-indexer ]]; then kill "$INDEXER_PID"; rm -f e2e/.run/stop-indexer; break; fi
   done) &
  pids+=($!)
  VAULTX_METRICS_PORT=9203 VAULTX_POLL_INTERVAL_S=0.5 VAULTX_RECONCILE_INTERVAL_S=3 "$PY/vaultx-indexer" worker >"$LOGS/worker.log" 2>&1 &
  pids+=($!)
  VAULTX_API_STALE_SECONDS=5 VAULTX_API_RATE_LIMIT_PER_MINUTE=0 \
    "$PY/uvicorn" vaultx_api.main:create_app --factory --host 127.0.0.1 --port 8011 >"$LOGS/api.log" 2>&1 &
  pids+=($!)
  for _ in $(seq 100); do curl -sf http://127.0.0.1:8011/readyz >/dev/null && break; sleep 0.2; done
  API_URL="http://127.0.0.1:8011"
  SPECS=("e2e/scenario.spec.ts")
fi

# the vite binary itself, not npx: killing an npx wrapper leaves the server running
VITE_DEPLOYMENT_MANIFEST="$MANIFEST" VITE_RPC_URL="$RPC" VITE_E2E_MOCK_WALLET=true \
  VITE_API_PROXY_TARGET="$API_URL" \
  node_modules/.bin/vite --host 127.0.0.1 --port "$WEB_PORT" --strictPort >"$LOGS/vite.log" 2>&1 &
pids+=($!)
for _ in $(seq 100); do curl -sf "http://127.0.0.1:${WEB_PORT}" >/dev/null && break; sleep 0.2; done

export E2E_BASE_URL="http://127.0.0.1:${WEB_PORT}" E2E_RPC_URL="$RPC" E2E_MANIFEST="e2e/.run/deployment.json"
# Browser: native when Playwright's Chromium is installed (CI), else the pinned image (needs Docker).
if [[ -z "${PLAYWRIGHT_DOCKER:-}" ]]; then
  if compgen -G "${PLAYWRIGHT_BROWSERS_PATH:-$HOME/.cache/ms-playwright}/chromium-*" >/dev/null; then PLAYWRIGHT_DOCKER=0; else PLAYWRIGHT_DOCKER=1; fi
fi
status=0
if [[ "$PLAYWRIGHT_DOCKER" == "1" ]]; then
  docker run --rm --network host --ipc=host --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -e E2E_BASE_URL -e E2E_RPC_URL -e E2E_MANIFEST -v "$WEB:/work" -w /work "$IMAGE" npx playwright test "${@:-${SPECS[@]}}" || status=$?
else
  npx playwright test "${@:-${SPECS[@]}}" || status=$?
fi
# the UI shows only the latest reconciliation: any run during the scenario that found drift fails it
if [[ "${E2E_STACK:-}" == "full" ]] && grep -E '"mismatches": [1-9]' "$LOGS/worker.log"; then
  echo "a reconciliation found drift during the scenario (see $LOGS/worker.log)" >&2; status=1
fi
exit "$status"
