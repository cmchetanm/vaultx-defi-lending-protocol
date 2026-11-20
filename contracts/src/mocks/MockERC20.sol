// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title MockERC20
/// @notice TESTNET/LOCAL ONLY. Standard ERC-20 with configurable decimals and an open faucet mint.
/// @dev The open mint is intentional for demos; such a token must never be listed on a real deployment.
contract MockERC20 is ERC20 {
    // slither-disable-next-line naming-convention -- forge-lint style: immutables in SCREAMING_SNAKE_CASE
    uint8 private immutable _DECIMALS;
    uint256 public immutable mintCap;

    error MintCapExceeded(uint256 requested, uint256 cap);

    constructor(string memory name_, string memory symbol_, uint8 decimals_, uint256 mintCap_)
        ERC20(name_, symbol_)
    {
        _DECIMALS = decimals_;
        mintCap = mintCap_;
    }

    function decimals() public view override returns (uint8) {
        return _DECIMALS;
    }

    /// @notice Faucet: anyone may mint up to `mintCap` per call.
    function mint(address to, uint256 amount) external {
        if (amount > mintCap) revert MintCapExceeded(amount, mintCap);
        _mint(to, amount);
    }
}
