# ADR-0003: WETH instead of native ETH

**Status:** accepted

**Decision.** The pool handles ERC-20 tokens only. ETH is represented by WETH (a mock WETH on Anvil and Sepolia). The UI offers wrap and unwrap.

**Consequences.** No payable paths and no ETH-specific reentrancy. One extra user step, hidden by the UI.
