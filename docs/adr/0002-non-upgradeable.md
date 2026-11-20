# ADR-0002: Non-upgradeable core

**Status:** accepted

**Decision.** No proxies. The IRM and oracle feed per asset can be replaced through timelocked governance; any other change is a redeployment.

**Consequences.** No storage-collision or proxy-admin risk. A bug fix requires migration. This is acceptable for a testnet portfolio project.
