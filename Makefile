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
# Test database: the same credentials and port as the Compose Postgres (from .env, else Compose's defaults)
POSTGRES_USER ?= vaultx
POSTGRES_PASSWORD ?= vaultx
POSTGRES_DB ?= vaultx
POSTGRES_PORT ?= 5433
VAULTX_TEST_DATABASE_URL ?= postgresql+psycopg://$(POSTGRES_USER):$(POSTGRES_PASSWORD)@localhost:$(POSTGRES_PORT)/$(POSTGRES_DB)
# make indexer / make worker on the host: the same database
VAULTX_DATABASE_URL ?= postgresql+psycopg://$(POSTGRES_USER):$(POSTGRES_PASSWORD)@localhost:$(POSTGRES_PORT)/$(POSTGRES_DB)
# Under make and CI an unreachable test database fails the run; plain pytest may skip those tests
VAULTX_REQUIRE_DB ?= 1

.PHONY: help bootstrap build test test-contracts test-model test-api test-indexer indexer worker test-e2e test-e2e-full web test-web lint fmt slither gas gas-update \
        vectors abi diff-fuzz anvil deploy-local demo-local sepolia-check deploy-sepolia-dry deploy-sepolia sepolia-manifest fund-demo-sepolia refresh-prices-sepolia demo-sepolia \
        presenter-check up-sepolia down-sepolia logs-sepolia web-sepolia build-web-sepolia preview-web-sepolia up down reset ci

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

test: test-model test-contracts test-api test-indexer test-web ## run every test suite

test-contracts: ## Foundry unit/fuzz/invariant tests
	cd contracts && forge test

test-model: ## Python reference model tests
	cd research/reference-model && uv run pytest -q

test-api: ## API tests (needs the compose DB: make up)
	uv run pytest apps/api -q

test-indexer: ## indexer + end-to-end API tests (starts its own Anvil; needs the compose DB: make up)
	uv run pytest services/indexer -q

indexer: ## run the indexer against the local Anvil deployment (make anvil, make deploy-local)
	VAULTX_DEPLOYMENT_MANIFEST=contracts/deployments/31337.json uv run vaultx-indexer run

worker: ## run the job worker (backfill / reconcile jobs) against the local deployment
	VAULTX_DEPLOYMENT_MANIFEST=contracts/deployments/31337.json uv run vaultx-indexer worker

test-e2e: ## browser end-to-end journey (own Anvil + deployment; Playwright native or in its pinned Docker image)
	cd apps/web && ./e2e/run.sh

test-e2e-full: ## the full-stack scenario: Anvil, indexer, worker, API and web app, three wallets (needs make up)
	cd apps/web && E2E_STACK=full ./e2e/run.sh

web: ## run the web app against the local deployment (make anvil, make deploy-local; API via make up)
	cd apps/web && npm run dev

test-web: ## web unit tests
	cd apps/web && npm test

lint: ## all linters and format checks
	cd contracts && forge fmt --check && forge lint --deny warnings
	cd research/reference-model && uv run ruff check .
	uv run ruff check apps packages services && uv run ruff format --check apps packages services
	uv run mypy apps/api/src packages/vaultx-db/src services/indexer/src
	cd apps/web && npm run lint && npm run typecheck

fmt: ## auto-format Solidity and Python
	cd contracts && forge fmt
	uv run ruff format apps packages services

ABI_DIR := services/indexer/src/vaultx_indexer/abi
ABI_CONTRACTS := LendingPool RiskManager OracleAdapter InterestRateModel ProtocolTreasury MockERC20 MockWETH MockAggregatorV3

abi: ## export contract ABIs for the indexer and tests (checked for drift in CI)
	@for c in $(ABI_CONTRACTS); do \
	  (cd contracts && forge inspect $$c abi --json) | python3 -m json.tool --indent 1 > $(ABI_DIR)/$$c.json || exit 1; \
	done; echo "ABIs written to $(ABI_DIR)"
	cd apps/web && npm run --silent gen:abi

diff-fuzz: ## live differential fuzzing: Solidity libraries vs the Python model through ffi
	cd research/reference-model && uv sync --frozen --quiet
	cd contracts && FOUNDRY_PROFILE=diff forge test

gas: ## compare gas against the committed snapshot (non-fuzz tests; 1% tolerance)
	# tests that read files spend a little gas per byte of the checkout path, so exact matching fails on other
	# machines and in CI; 1% (whole percent only) absorbs that (measured < 0.2%) and still flags real changes
	cd contracts && forge snapshot --no-match-test Fuzz --check --tolerance 1

gas-update: ## refresh the gas snapshot after an intended change
	cd contracts && forge snapshot --no-match-test Fuzz

slither: ## static analysis (Slither 0.11.6, fails on low+)
	cd contracts && uv tool run --from slither-analyzer==0.11.6 slither .

vectors: ## regenerate reference vectors and worked examples
	cd research/reference-model && uv run python scripts/gen_vectors.py ../../contracts/test/vectors \
	  && uv run python scripts/gen_examples.py ../../docs/financial-model-examples.md

anvil: ## start a deterministic local chain (chain id 31337, default test mnemonic)
	anvil --port $(ANVIL_PORT) --chain-id 31337

deploy-local: ## deploy the full protocol (mocks, governance, pool) to the local Anvil
	cd contracts && forge script script/Deploy.s.sol --rpc-url $(RPC_URL) --broadcast \
	  --unlocked --sender $(ANVIL_SENDER)

demo-local: ## the recorded demo on the local deployment: open positions, 30 days pass, WETH crashes, liquidate
	cd contracts && PHASE=open forge script script/Demo.s.sol --rpc-url $(RPC_URL) --broadcast --slow
	cast rpc --rpc-url $(RPC_URL) evm_increaseTime 2592000 >/dev/null
	cast rpc --rpc-url $(RPC_URL) evm_mine >/dev/null
	cd contracts && PHASE=crash forge script script/Demo.s.sol --rpc-url $(RPC_URL) --broadcast --slow
	cd contracts && PHASE=liquidate forge script script/Demo.s.sol --rpc-url $(RPC_URL) --broadcast --slow

# --- Sepolia (testnet only). Secrets come from .env and are never echoed (lines start with @). ---
SEPOLIA_CHAIN_ID := 11155111
SEPOLIA_MANIFEST := contracts/deployments/$(SEPOLIA_CHAIN_ID).json

sepolia-check: ## guards for the Sepolia targets: right chain, deployer balance, gas price
	@test -n "$(SEPOLIA_RPC_URL)" || { echo "SEPOLIA_RPC_URL is not set in .env"; exit 1; }
	@test -n "$(DEPLOYER_ADDRESS)" || { echo "DEPLOYER_ADDRESS (public address of the keystore) is not set in .env"; exit 1; }
	@id=$$(cast chain-id --rpc-url "$(SEPOLIA_RPC_URL)") || { echo "SEPOLIA_RPC_URL is not reachable"; exit 1; }; \
	  test "$$id" = "$(SEPOLIA_CHAIN_ID)" || { echo "refusing: the RPC is chain $$id, not Sepolia ($(SEPOLIA_CHAIN_ID))"; exit 1; }
	@echo "chain: Sepolia ($(SEPOLIA_CHAIN_ID))"
	@echo "deployer $(DEPLOYER_ADDRESS) balance: $$(cast balance --ether $(DEPLOYER_ADDRESS) --rpc-url "$(SEPOLIA_RPC_URL)") Sepolia ETH"
	@echo "gas price now: $$(cast gas-price --rpc-url "$(SEPOLIA_RPC_URL)") wei"

deploy-sepolia-dry: sepolia-check ## simulate the Sepolia deployment (no key needed, nothing is sent)
	@cd contracts && DEPLOYMENT_FILE=dryrun-sepolia.json forge script script/Deploy.s.sol \
	  --rpc-url "$(SEPOLIA_RPC_URL)" --sender $(DEPLOYER_ADDRESS) | grep -E "Estimated|SIMULATION|Error"

deploy-sepolia: sepolia-check ## deploy to Sepolia and verify on Etherscan (asks for the keystore password)
	@test -n "$(ETHERSCAN_API_KEY)" || { echo "ETHERSCAN_API_KEY is not set in .env"; exit 1; }
	@test -z "$$(git status --porcelain)" || { echo "refusing: commit your changes first (the manifest records the commit)"; exit 1; }
	@test ! -f $(SEPOLIA_MANIFEST) || { echo "refusing: $(SEPOLIA_MANIFEST) exists (already deployed)"; exit 1; }
	@cd contracts && forge script script/Deploy.s.sol --rpc-url "$(SEPOLIA_RPC_URL)" \
	  --account $(DEPLOYER_ACCOUNT) --sender $(DEPLOYER_ADDRESS) --broadcast --slow \
	  --verify --etherscan-api-key "$(ETHERSCAN_API_KEY)" --retries 10 --delay 15
	@uv run --no-project python contracts/script/finalize_manifest.py $(SEPOLIA_CHAIN_ID)

sepolia-manifest: ## complete the Sepolia manifest again (e.g. refresh the Etherscan verification status)
	@uv run --no-project python contracts/script/finalize_manifest.py $(SEPOLIA_CHAIN_ID)

# Demo on Sepolia (keys of the throwaway demo accounts from .env). DRY=1 simulates without sending anything.
SEPOLIA_SEND = $(if $(DRY),,--broadcast)

fund-demo-sepolia: sepolia-check ## top up the 4 demo accounts with gas money from the deployer (keystore password)
	@cd contracts && PHASE=fund forge script script/Demo.s.sol --rpc-url "$(SEPOLIA_RPC_URL)" $(SEPOLIA_SEND) \
	  --slow --sender $(DEPLOYER_ADDRESS) $(if $(DRY),,--account $(DEPLOYER_ACCOUNT))

refresh-prices-sepolia: sepolia-check ## re-push current prices (no change) so feeds are fresh: run before a demo session
	@cd contracts && PHASE=refresh forge script script/Demo.s.sol --rpc-url "$(SEPOLIA_RPC_URL)" $(SEPOLIA_SEND) --slow

demo-sepolia: sepolia-check ## one demo step on Sepolia: make demo-sepolia STEP=open|crash|liquidate|restore|unwind
	@case "$(STEP)" in open|crash|liquidate|restore|unwind) ;; *) echo "usage: make demo-sepolia STEP=open|crash|liquidate|restore|unwind"; exit 1;; esac
	@cd contracts && PHASE=$(STEP) forge script script/Demo.s.sol --rpc-url "$(SEPOLIA_RPC_URL)" $(SEPOLIA_SEND) --slow

# Sepolia stack: a separate Compose project with its own database volume and ports, so it never mixes with the
# local stack. The indexer and worker read the chain through SEPOLIA_RPC_URL, which stays server-side.
SEPOLIA_COMPOSE := docker compose -p vaultx-sepolia -f infra/docker-compose.yml --profile indexer
SEPOLIA_STACK_ENV = VAULTX_RPC_URL="$(SEPOLIA_RPC_URL)" VAULTX_CHAIN_ID=11155111 POSTGRES_PORT=$(SEPOLIA_POSTGRES_PORT) \
	API_PORT=$(SEPOLIA_API_PORT) INDEXER_METRICS_PORT=9111 WORKER_METRICS_PORT=9112 \
	VAULTX_BATCH_BLOCKS=$(SEPOLIA_BATCH_BLOCKS) VAULTX_POLL_INTERVAL_S=$(SEPOLIA_POLL_INTERVAL_S)
SEPOLIA_POSTGRES_PORT ?= 5435
SEPOLIA_API_PORT ?= 8001
# Alchemy's free tier answers eth_getLogs for at most 10 blocks; polling once per block (~12 s) keeps a
# continuously running indexer inside the free monthly compute budget. Raise both on a paid plan.
SEPOLIA_BATCH_BLOCKS ?= 10
SEPOLIA_POLL_INTERVAL_S ?= 12
# The browser's RPC for the Sepolia web app. Whatever is set here is compiled into the JavaScript bundle, so it
# must be a public endpoint (or a key restricted to your site's origin), never SEPOLIA_RPC_URL.
WEB_SEPOLIA_RPC_URL ?= https://ethereum-sepolia-rpc.publicnode.com
WEB_SEPOLIA_ENV = VITE_DEPLOYMENT_MANIFEST=../../contracts/deployments/11155111.json VITE_RPC_URL="$(WEB_SEPOLIA_RPC_URL)" \
	VITE_API_PROXY_TARGET=http://127.0.0.1:$(SEPOLIA_API_PORT)

presenter-check: ## before presenting from this machine: tools, .env, network, ports, demo accounts, prices (read-only)
	@bash scripts/presenter-check.sh

up-sepolia: ## start Postgres, API, indexer and worker for the Sepolia deployment (API on :8001)
	@test -n "$(SEPOLIA_RPC_URL)" || { echo "SEPOLIA_RPC_URL is not set (.env)"; exit 1; }
	@$(SEPOLIA_STACK_ENV) $(SEPOLIA_COMPOSE) up -d --build

down-sepolia: ## stop the Sepolia stack (keeps its database)
	@$(SEPOLIA_STACK_ENV) $(SEPOLIA_COMPOSE) down

logs-sepolia: ## follow the Sepolia indexer and worker logs
	@$(SEPOLIA_STACK_ENV) $(SEPOLIA_COMPOSE) logs -f --tail 50 indexer worker

web-sepolia: ## run the web app against the Sepolia deployment: http://localhost:5174 (history via make up-sepolia)
	@test "$(WEB_SEPOLIA_RPC_URL)" != "$(SEPOLIA_RPC_URL)" || { echo "WEB_SEPOLIA_RPC_URL must not be your private SEPOLIA_RPC_URL: it is sent to the browser"; exit 1; }
	@cd apps/web && $(WEB_SEPOLIA_ENV) npm run dev -- --port 5174

build-web-sepolia: ## build the Sepolia web app into apps/web/dist-sepolia (static files) and serve it on :4174
	@test "$(WEB_SEPOLIA_RPC_URL)" != "$(SEPOLIA_RPC_URL)" || { echo "WEB_SEPOLIA_RPC_URL must not be your private SEPOLIA_RPC_URL: it is sent to the browser"; exit 1; }
	@cd apps/web && $(WEB_SEPOLIA_ENV) npx tsc -b && $(WEB_SEPOLIA_ENV) npx vite build --outDir dist-sepolia --emptyOutDir
	@key="$${SEPOLIA_RPC_URL##*/}"; if [ -n "$$key" ] && grep -rqF -- "$$key" apps/web/dist-sepolia; then \
		echo "REFUSED: the private RPC key was found in apps/web/dist-sepolia; do not publish it"; exit 1; fi
	@echo "apps/web/dist-sepolia is ready (no private RPC key inside). Preview: make preview-web-sepolia"

preview-web-sepolia: ## serve the built Sepolia web app on http://localhost:4174 (/api proxied to :8001)
	@cd apps/web && $(WEB_SEPOLIA_ENV) npx vite preview --outDir dist-sepolia --port 4174

up: ## start Postgres, run migrations, start the API
	$(COMPOSE) up -d --build

down: ## stop containers (keeps data)
	$(COMPOSE) down

reset: ## stop containers AND delete the local database volume
	$(COMPOSE) down -v

ci: lint test test-e2e test-e2e-full diff-fuzz slither gas ## run the CI checks locally
