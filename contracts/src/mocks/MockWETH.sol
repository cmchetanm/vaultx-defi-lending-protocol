// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title MockWETH
/// @notice TESTNET/LOCAL ONLY. WETH9-style wrapper (deposit/withdraw) plus a capped faucet mint so demo
///         wallets do not need scarce testnet ETH. Faucet-minted tokens are not backed by ETH, so
///         `withdraw` may fail if unbacked supply is redeemed; this is acceptable for a mock.
contract MockWETH is ERC20 {
    uint256 public constant MINT_CAP = 100 ether;

    event Deposit(address indexed account, uint256 amount);
    event Withdrawal(address indexed account, uint256 amount);

    error MintCapExceeded(uint256 requested, uint256 cap);
    error EthTransferFailed();

    constructor() ERC20("Mock Wrapped Ether", "WETH") {}

    receive() external payable {
        deposit();
    }

    function deposit() public payable {
        _mint(msg.sender, msg.value);
        emit Deposit(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        _burn(msg.sender, amount);
        emit Withdrawal(msg.sender, amount);
        // slither-disable-next-line low-level-calls -- WETH9 unwrap pattern; state updated before the call
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert EthTransferFailed();
    }

    function mint(address to, uint256 amount) external {
        if (amount > MINT_CAP) revert MintCapExceeded(amount, MINT_CAP);
        _mint(to, amount);
    }
}
