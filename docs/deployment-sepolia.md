# Sepolia deployment

**Network:** Ethereum Sepolia testnet (chain id 11155111). Test tokens and mock price feeds only; **not audited, not for real funds.**

Status: **deployed** and **source-verified on Etherscan** (14/14 contracts, as reported by the Etherscan API at 2026-12-13T18:59:59Z). Not audited.

- Deployment block: [12330852](https://sepolia.etherscan.io/block/12330852)
- Deployer / admin: [`0x5b14eD2C0E80c090B98E966b69C553b5e58102c4`](https://sepolia.etherscan.io/address/0x5b14eD2C0E80c090B98E966b69C553b5e58102c4)
- Source commit: `f51ff28`; compiler: solc 0.8.28, optimizer 200 runs, EVM cancun, via-IR false
- Governance: ADMIN and RISK_MANAGER actions are scheduled and execute after 24 hours; GUARDIAN (pause) and TREASURER act immediately
- Full record: [`contracts/deployments/11155111.json`](../contracts/deployments/11155111.json) and the forge broadcast log in `contracts/broadcast/Deploy.s.sol/11155111/`

## Contracts

| Contract | Address | Creation transaction |
|---|---|---|
| MockERC20 #1 | [`0xba033842dc756f3ee8b4ac7e3527ae3826c3e4ef`](https://sepolia.etherscan.io/address/0xba033842dc756f3ee8b4ac7e3527ae3826c3e4ef#code) | [0xa376cdc5…](https://sepolia.etherscan.io/tx/0xa376cdc520b6d4687537f88c5b21c9c1bac0384098786be0867723705cec5d7c) |
| MockERC20 #2 | [`0x2dd8fa11707ae58ae794a285022077e94d3d5a9b`](https://sepolia.etherscan.io/address/0x2dd8fa11707ae58ae794a285022077e94d3d5a9b#code) | [0xd0d2abc1…](https://sepolia.etherscan.io/tx/0xd0d2abc1aa4a7640496ed8c8c4e83c764139143c42abd6077afdfc005905dc82) |
| MockWETH | [`0xd9d166d63b50d45ad6f598e95137b0e567280a76`](https://sepolia.etherscan.io/address/0xd9d166d63b50d45ad6f598e95137b0e567280a76#code) | [0x57652154…](https://sepolia.etherscan.io/tx/0x576521540568c8f01eb303ad8040d9b55f4467c1ba4f0c66178504ce46b7f841) |
| MockAggregatorV3 #1 | [`0xc7fd9b86854a9f7ac8294ebe2fedbcc2831cb15d`](https://sepolia.etherscan.io/address/0xc7fd9b86854a9f7ac8294ebe2fedbcc2831cb15d#code) | [0xf061ee80…](https://sepolia.etherscan.io/tx/0xf061ee80119b357cfb74cd2a437465c71b678be5b2b665bcee2755bacbbf1b53) |
| MockAggregatorV3 #2 | [`0x4f5d1d8c22319c0d3fbafd2a59bc7b17f5746af5`](https://sepolia.etherscan.io/address/0x4f5d1d8c22319c0d3fbafd2a59bc7b17f5746af5#code) | [0xc02b0d77…](https://sepolia.etherscan.io/tx/0xc02b0d77a8f9c6ffe52f4e920e38ad0de3a164176f186c5958d275b61d470a85) |
| MockAggregatorV3 #3 | [`0xf26a90f3e0462e4d1c1ef6924f300b56c5710e2a`](https://sepolia.etherscan.io/address/0xf26a90f3e0462e4d1c1ef6924f300b56c5710e2a#code) | [0x02bba3a2…](https://sepolia.etherscan.io/tx/0x02bba3a26a1f1fedd30c48f5382a7b5e67352a593c0d268b288a01391d53ad04) |
| VaultXGovernor | [`0x0bc545060e8f61fffe2a641f3a5a287ca9bf8f73`](https://sepolia.etherscan.io/address/0x0bc545060e8f61fffe2a641f3a5a287ca9bf8f73#code) | [0xfbf01403…](https://sepolia.etherscan.io/tx/0xfbf01403814af0c17d404161f91fb57f817f5f936aa756eefeb6ef7953e7e232) |
| RiskManager | [`0x92671b29565dc4421721c8258da5c2186c0bb8e0`](https://sepolia.etherscan.io/address/0x92671b29565dc4421721c8258da5c2186c0bb8e0#code) | [0x23a30113…](https://sepolia.etherscan.io/tx/0x23a301137f4a68c98282dec98bf340223da7558ac2083063220d2a25246ebbac) |
| OracleAdapter | [`0x948f07d70d6df33bc49c0ef5a64084cb8b432c6a`](https://sepolia.etherscan.io/address/0x948f07d70d6df33bc49c0ef5a64084cb8b432c6a#code) | [0xf194546f…](https://sepolia.etherscan.io/tx/0xf194546fb74c15dd5b358975a434502bb81adb021582a034f19cd9ccaf5b0e96) |
| ProtocolTreasury | [`0x677334afec2fdd831964e7925bfee6ad0c4e4948`](https://sepolia.etherscan.io/address/0x677334afec2fdd831964e7925bfee6ad0c4e4948#code) | [0xfa14f2f8…](https://sepolia.etherscan.io/tx/0xfa14f2f87247a0d1dc5fba964126062d8eaa789be526d564afc57ee42c25a578) |
| LendingPool | [`0xeb8a9daf41bd88ddbdb92a4bf35c1c249c85924f`](https://sepolia.etherscan.io/address/0xeb8a9daf41bd88ddbdb92a4bf35c1c249c85924f#code) | [0x04a36fc7…](https://sepolia.etherscan.io/tx/0x04a36fc7a911fba0fddda2edddff67ccf61496186f63229a16ede2d3832f064c) |
| InterestRateModel #1 | [`0x9322197d40d2a7a62e6b584e884d9f2a5f25e37e`](https://sepolia.etherscan.io/address/0x9322197d40d2a7a62e6b584e884d9f2a5f25e37e#code) | [0x2cee9761…](https://sepolia.etherscan.io/tx/0x2cee9761d46a085f9af9b14f06518068114971177cfc6b35924e7a1914df8bcb) |
| InterestRateModel #2 | [`0xf1874e93865da00b20baed0742a34f7f52dd6d1e`](https://sepolia.etherscan.io/address/0xf1874e93865da00b20baed0742a34f7f52dd6d1e#code) | [0x8fa7b139…](https://sepolia.etherscan.io/tx/0x8fa7b13903a3653c656e1cc9df2069be9406541bd83df10f021eb7e804fc9ef7) |
| InterestRateModel #3 | [`0x29746051e8b0bf7adbc3be4648a74b8399038982`](https://sepolia.etherscan.io/address/0x29746051e8b0bf7adbc3be4648a74b8399038982#code) | [0xad42d2b8…](https://sepolia.etherscan.io/tx/0xad42d2b84caf65bb1076342232b90c5d232195d6f7ab7bac48e1794834173272) |

## Markets (mock assets and feeds)

| Asset | Token | Price feed (mock, 8 decimals) |
|---|---|---|
| USDC | [`0xbA033842Dc756f3ee8b4ac7e3527ae3826C3e4EF`](https://sepolia.etherscan.io/token/0xbA033842Dc756f3ee8b4ac7e3527ae3826C3e4EF) | [`0xc7Fd9B86854a9f7AC8294EBe2fEDBcC2831Cb15D`](https://sepolia.etherscan.io/address/0xc7Fd9B86854a9f7AC8294EBe2fEDBcC2831Cb15D) |
| WBTC | [`0x2dD8FA11707ae58AE794A285022077e94d3d5a9b`](https://sepolia.etherscan.io/token/0x2dD8FA11707ae58AE794A285022077e94d3d5a9b) | [`0x4f5d1D8c22319c0d3fbaFd2a59bC7b17F5746af5`](https://sepolia.etherscan.io/address/0x4f5d1D8c22319c0d3fbaFd2a59bC7b17F5746af5) |
| WETH | [`0xd9D166d63b50d45aD6F598E95137b0e567280A76`](https://sepolia.etherscan.io/token/0xd9D166d63b50d45aD6F598E95137b0e567280A76) | [`0xf26A90f3e0462e4D1c1eF6924F300b56c5710E2a`](https://sepolia.etherscan.io/address/0xf26A90f3e0462e4D1c1eF6924F300b56c5710E2a) |

The mock feeds are owned by the demo oracle account, which pushes prices. WETH and WBTC feeds have a
one-hour heartbeat (USDC: one day): when no price has been pushed for longer, the protocol refuses
price-dependent actions by design, until the oracle account pushes a fresh price.
