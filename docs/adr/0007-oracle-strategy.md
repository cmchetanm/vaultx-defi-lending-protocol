# ADR-0007: Oracle strategy

**Status:** accepted (decision D4)

**Decision.** OracleAdapter consumes Chainlink AggregatorV3-compatible feeds, with a heartbeat per asset and optional L2 sequencer-uptime validation (disabled on Sepolia, unit-tested). On any validation failure it reverts; it never falls back to a cached or secondary price. Anvil and Sepolia use `MockAggregatorV3`, so the demo can move prices; the deployment manifest labels these feeds as mocks.

**Consequences.** Fails closed. Liquidations stop during an outage (accepted residual risk). AMM spot prices are never used, so flash-loan price manipulation does not apply.
