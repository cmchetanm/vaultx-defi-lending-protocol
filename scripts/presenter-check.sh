#!/usr/bin/env bash
# Readiness check before presenting the Sepolia demo from this machine: tools, .env values, network, ports,
# then the on-chain state (contracts/script/Demo.s.sol PHASE=status). Read-only: sends no transaction and never
# prints a secret. Run it through make (`make presenter-check`), which loads .env.
# Portable to the bash 3.2 that macOS ships.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

problems=0
ok() { printf 'ok      %s\n' "$*"; }
note() { printf 'NOTE    %s\n' "$*"; }
bad() { printf 'PROBLEM %s\n' "$*"; problems=$((problems + 1)); }
have() { command -v "$1" >/dev/null 2>&1; }

echo "== tools"
if have forge && have cast; then
  v=$(forge --version | head -1)
  case "$v" in *1.10.1*) ok "$v" ;; *) note "$v (pinned: 1.10.1; others usually work)" ;; esac
else
  bad "Foundry (forge, cast) not found: install 1.10.1, see docs/setup.md"
fi
if have uv; then
  if uv python find 3.12 >/dev/null 2>&1; then ok "uv $(uv --version | cut -d' ' -f2) with Python 3.12"; else bad "Python 3.12 not available: uv python install 3.12"; fi
else
  bad "uv not found: https://docs.astral.sh/uv"
fi
if have node; then
  major=$(node -p 'process.versions.node.split(".")[0]')
  if [ "$major" -ge 24 ]; then ok "node $(node --version)"
  elif [ "$major" -ge 22 ]; then note "node $(node --version) (pinned: 24)"
  else bad "node $(node --version): 22 or newer needed (24 pinned)"; fi
else
  bad "node not found: Node 24"
fi
if have docker; then
  if docker info >/dev/null 2>&1; then ok "docker is running"; else bad "docker is installed but not running, or this user may not use it"; fi
  if docker compose version >/dev/null 2>&1; then ok "docker compose v2"; else bad "docker compose v2 not available"; fi
else
  bad "docker not found: Docker with Compose v2"
fi
if [ -f contracts/lib/forge-std/src/Script.sol ]; then ok "git submodules present"; else bad "git submodules missing: make bootstrap"; fi
if [ -d apps/web/node_modules ]; then ok "web app dependencies installed"; else bad "web app dependencies missing: make bootstrap"; fi

echo "== .env (values are never printed)"
[ -f .env ] || bad ".env missing: cp .env.example .env, then fill in the Sepolia values"
env_ok=1
for name in SEPOLIA_RPC_URL DEPLOYER_ADDRESS ORACLE_KEY SUPPLIER_KEY BORROWER_KEY LIQUIDATOR_KEY; do
  if [ -n "${!name:-}" ]; then ok "$name is set"; else bad "$name is not set in .env"; env_ok=0; fi
done
case "${SEPOLIA_RPC_URL:-}" in *sepolia.example*) bad "SEPOLIA_RPC_URL is still the .env.example placeholder"; env_ok=0 ;; esac

echo "== network"
chain_ok=0
if [ "$env_ok" = 1 ] && have cast; then
  if id=$(cast chain-id --rpc-url "$SEPOLIA_RPC_URL" 2>/dev/null); then
    if [ "$id" = 11155111 ]; then
      ok "SEPOLIA_RPC_URL answers as Sepolia (11155111)"
      chain_ok=1
      gas=$(cast gas-price --rpc-url "$SEPOLIA_RPC_URL" 2>/dev/null) && ok "gas price now: $(cast from-wei "$gas" gwei 2>/dev/null) gwei"
    else
      bad "SEPOLIA_RPC_URL is chain $id, not Sepolia (11155111): check the URL (eth-sepolia, not eth-mainnet)"
    fi
  else
    bad "SEPOLIA_RPC_URL does not answer: check the URL, the key and the internet connection"
  fi
else
  note "skipped: needs the .env values and Foundry"
fi
if have node && node -e 'fetch("https://ethereum-sepolia-rpc.publicnode.com",{method:"POST",headers:{"content-type":"application/json"},body:JSON.stringify({jsonrpc:"2.0",id:1,method:"eth_chainId",params:[]})}).then(r=>r.json()).then(j=>process.exit(j.result==="0xaa36a7"?0:1)).catch(()=>process.exit(1))' 2>/dev/null; then
  ok "the browser RPC (publicnode Sepolia) answers"
else
  note "the browser RPC (publicnode Sepolia) did not answer; set WEB_SEPOLIA_RPC_URL to another public Sepolia RPC"
fi

echo "== ports"
stack_up=0
if have docker; then
  states=$(docker compose -p vaultx-sepolia -f infra/docker-compose.yml --profile indexer ps -a --format '{{.Service}}={{.State}}' 2>/dev/null)
  if [ -n "$states" ]; then
    down=$(printf '%s\n' "$states" | grep -v '^migrate=' | grep -v '=running$' | tr '\n' ' ')
    if [ -z "$down" ]; then
      stack_up=1
      ok "the Sepolia stack (make up-sepolia) is running"
    else
      note "the Sepolia stack is partly down (${down% }): make up-sepolia restarts it"
    fi
  fi
fi
for port in 5435 8001 9111 9112 5174; do
  if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
    if [ "$stack_up" = 1 ] && [ "$port" != 5174 ]; then ok "port $port in use by the Sepolia stack"
    else note "port $port is in use: make up-sepolia or make web-sepolia may fail (see Ports in docs/setup.md)"; fi
  else
    ok "port $port free"
  fi
done

echo "== on-chain state (read-only)"
if [ "$chain_ok" = 1 ] && [ -f contracts/lib/forge-std/src/Script.sol ]; then
  out=$(cd contracts && PHASE=status forge script script/Demo.s.sol --rpc-url "$SEPOLIA_RPC_URL" 2>&1)
  status=$?
  printf '%s\n' "$out" | grep -E '^  (ok      |PROBLEM |NOTE    |READY$|        )' | sed 's/^  //'
  if [ "$status" != 0 ]; then
    if grep -q "NotReady" <<<"$out"; then
      problems=$((problems + 1))
    else
      bad "the status script did not run; last lines (RPC URL hidden):"
      printf '%s\n' "$out" | tail -5 | while IFS= read -r line; do printf '        %s\n' "${line//"$SEPOLIA_RPC_URL"/<rpc>}"; done
    fi
  fi
else
  note "skipped: needs a working Sepolia RPC and the submodules"
fi

echo
if [ "$problems" = 0 ]; then
  echo "READY: follow docs/demo-script.md"
else
  echo "NOT READY: fix the PROBLEM lines above, then run make presenter-check again"
  exit 1
fi
