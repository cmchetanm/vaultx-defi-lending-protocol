#!/usr/bin/env bash
# End-to-end UI tests: fresh Anvil + full deployment + Vite dev server with the E2E mock wallet, then Playwright.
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

anvil --port "$ANVIL_PORT" --chain-id 31337 --silent &
pids+=($!)
for _ in $(seq 50); do cast block-number --rpc-url "$RPC" >/dev/null 2>&1 && break; sleep 0.2; done

(cd "$ROOT/contracts" && DEPLOYMENT_FILE=test-e2e.json forge script script/Deploy.s.sol --rpc-url "$RPC" \
  --broadcast --unlocked --sender 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 --slow >"$LOGS/deploy.log" 2>&1)

VITE_DEPLOYMENT_MANIFEST="$MANIFEST" VITE_RPC_URL="$RPC" VITE_E2E_MOCK_WALLET=true \
  VITE_API_PROXY_TARGET="${E2E_API_URL:-http://127.0.0.1:9}" \
  npx vite --host 127.0.0.1 --port "$WEB_PORT" --strictPort >"$LOGS/vite.log" 2>&1 &
pids+=($!)
for _ in $(seq 100); do curl -sf "http://127.0.0.1:${WEB_PORT}" >/dev/null && break; sleep 0.2; done

mkdir -p e2e/.run && cp "$MANIFEST" e2e/.run/deployment.json  # inside apps/web, so the Docker runner sees it too
export E2E_BASE_URL="http://127.0.0.1:${WEB_PORT}" E2E_RPC_URL="$RPC" E2E_MANIFEST="e2e/.run/deployment.json"
# Browser: native when Playwright's Chromium is installed (CI), else the pinned image (needs Docker).
if [[ -z "${PLAYWRIGHT_DOCKER:-}" ]]; then
  if compgen -G "${PLAYWRIGHT_BROWSERS_PATH:-$HOME/.cache/ms-playwright}/chromium-*" >/dev/null; then PLAYWRIGHT_DOCKER=0; else PLAYWRIGHT_DOCKER=1; fi
fi
if [[ "$PLAYWRIGHT_DOCKER" == "1" ]]; then
  docker run --rm --network host --ipc=host --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -e E2E_BASE_URL -e E2E_RPC_URL -e E2E_MANIFEST -v "$WEB:/work" -w /work "$IMAGE" npx playwright test "$@"
else
  npx playwright test "$@"
fi
