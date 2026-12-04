# VaultX developer entry points. `make help` lists targets.
SHELL := /bin/bash
# Load local overrides (never committed) and pass them to compose/forge.
-include .env
export
export PATH := $(HOME)/.foundry/bin:$(HOME)/.local/bin:$(PATH)

ANVIL_PORT ?= 8545
RPC_URL ?= http://127.0.0.1:$(ANVIL_PORT)
# Anvil account #0 from the public default test mnemonic (address only; no key is stored in the repo)
ANVIL_SENDER ?= 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
COMPOSE := docker compose -f infra/docker-compose.yml

.PHONY: help bootstrap build test test-contracts test-model test-api test-web lint fmt slither gas gas-update \
        vectors diff-fuzz anvil deploy-local up down reset ci

help: ## show targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'

bootstrap: ## install all pinned dependencies (git submodules, uv, npm)
	git submodule update --init --recursive
	cd research/reference-model && uv sync --frozen
	uv sync --frozen --all-packages
	cd apps/web && npm ci

build: ## compile contracts and build the web app
	cd contracts && forge build --sizes
	cd apps/web && npm run build

test: test-model test-contracts test-api test-web ## run every test suite

test-contracts: ## Foundry unit/fuzz/invariant tests
	cd contracts && forge test

test-model: ## Python reference model tests
	cd research/reference-model && uv run pytest -q

test-api: ## API tests (DB test runs when the compose DB is up)
	VAULTX_TEST_DATABASE_URL=$${VAULTX_TEST_DATABASE_URL:-postgresql+psycopg://vaultx:vaultx@localhost:5433/vaultx} \
	  uv run pytest apps/api -q

test-web: ## web unit tests
	cd apps/web && npm test

lint: ## all linters and format checks
	cd contracts && forge fmt --check && forge lint --deny warnings
	cd research/reference-model && uv run ruff check .
	uv run ruff check apps packages && uv run ruff format --check apps packages
	uv run mypy apps/api/src packages/vaultx-db/src
	cd apps/web && npm run lint && npm run typecheck

fmt: ## auto-format Solidity and Python
	cd contracts && forge fmt
	uv run ruff format apps packages

diff-fuzz: ## live differential fuzzing: Solidity libraries vs the Python model through ffi
	cd research/reference-model && uv sync --frozen --quiet
	cd contracts && FOUNDRY_PROFILE=diff forge test

gas: ## compare gas against the committed snapshot (non-fuzz tests)
	cd contracts && forge snapshot --no-match-test Fuzz --check

gas-update: ## refresh the gas snapshot after an intended change
	cd contracts && forge snapshot --no-match-test Fuzz

slither: ## static analysis (Slither 0.11.6, fails on low+)
	cd contracts && uv tool run --from slither-analyzer==0.11.6 slither .

vectors: ## regenerate reference vectors and worked examples
	cd research/reference-model && uv run python scripts/gen_vectors.py ../../contracts/test/vectors \
	  && uv run python scripts/gen_examples.py ../../docs/financial-model-examples.md

anvil: ## start a deterministic local chain (chain id 31337, default test mnemonic)
	anvil --port $(ANVIL_PORT) --chain-id 31337

deploy-local: ## deploy mock assets + feeds to the local Anvil
	cd contracts && forge script script/DeployMocks.s.sol --rpc-url $(RPC_URL) --broadcast \
	  --unlocked --sender $(ANVIL_SENDER)

up: ## start Postgres, run migrations, start the API
	$(COMPOSE) up -d --build

down: ## stop containers (keeps data)
	$(COMPOSE) down

reset: ## stop containers AND delete the local database volume
	$(COMPOSE) down -v

ci: lint test diff-fuzz slither gas ## run the CI checks locally
