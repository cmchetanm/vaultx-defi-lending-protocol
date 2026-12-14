# Contributing

VaultX is a testnet portfolio project. Contributions are welcome as issues or pull requests; keep in mind it is
not audited and not meant for real funds.

## Setup

Follow [docs/setup.md](docs/setup.md): pinned Foundry, Python 3.12 (uv), Node 24 and Docker, then
`make bootstrap && make up && make test`.

## Before opening a pull request

```bash
make fmt        # Solidity and Python formatting
make ci         # lint, every test suite, both browser suites, differential fuzzing, Slither, gas
```

`make ci` runs the workflow's build, lint and test checks; the workflow also runs dependency audits and
gitleaks (secret scanning). If gas changes on purpose, refresh the snapshot with
`make gas-update` and say why in the pull request.

## Rules

- **Contracts.** Every behaviour change comes with a test; math changes also update the Python reference model
  (`research/reference-model/`) and regenerate the vectors (`make vectors`), so the differential tests keep both
  in step. Keep rounding in the protocol's favour ([docs/financial-model.md](docs/financial-model.md)).
- **Security findings** go in [docs/security/findings.md](docs/security/findings.md) with a reproduction, the
  fix and its regression test. Report anything that could matter on a live deployment privately to the
  maintainers first, not in a public issue.
- **Secrets.** Never commit keys, RPC URLs with keys, or `.env`. `.env.example` holds placeholders only. CI
  runs gitleaks.
- **Facts only.** Docs and pull requests state what was implemented, tested, deployed and verified, separately,
  with evidence. Never describe the project as audited.
- **Decisions** that change the architecture get an ADR in [docs/adr/](docs/adr/).

## Commit messages

Short imperative subject line; the body explains why. One logical change per commit.
