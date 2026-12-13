# Demo run on Sepolia

Every transaction of the scripted demo (`contracts/script/Demo.s.sol`), sent to the Sepolia testnet
by throwaway demo accounts with mock tokens and mock price feeds. Each status below was read from the chain
when this page was generated. Not audited; testnet only. Deployment: [deployment-sepolia.md](deployment-sepolia.md).

| Account | Address |
|---|---|
| oracle admin | [`0xa6828e42f70d352dd4e1121ce9534c34567f258e`](https://sepolia.etherscan.io/address/0xa6828e42f70d352dd4e1121ce9534c34567f258e) |
| supplier | [`0xc637901432c4e52dbe1209ab5910f41a3626bb8d`](https://sepolia.etherscan.io/address/0xc637901432c4e52dbe1209ab5910f41a3626bb8d) |
| borrower | [`0x2baf0756224b843740706cdc0971280a77e50bc1`](https://sepolia.etherscan.io/address/0x2baf0756224b843740706cdc0971280a77e50bc1) |
| liquidator | [`0xa71c5cfed82bdea19889301eabce3db590030c5b`](https://sepolia.etherscan.io/address/0xa71c5cfed82bdea19889301eabce3db590030c5b) |
| deployer | [`0x5b14ed2c0e80c090b98e966b69c553b5e58102c4`](https://sepolia.etherscan.io/address/0x5b14ed2c0e80c090b98e966b69c553b5e58102c4) |

## Fund the demo accounts (0.005 Sepolia ETH each)

| Status | Call | Contract | From | Transaction |
|---|---|---|---|---|
| success | `transfer` | oracle admin | deployer | [0xc03a7a9a7c…](https://sepolia.etherscan.io/tx/0xc03a7a9a7c06fade01a27ce0547174a8def6383c95bc87113334a991b12360fb) |
| success | `transfer` | supplier | deployer | [0x9037fe03d0…](https://sepolia.etherscan.io/tx/0x9037fe03d09c9b969717288b13a7dd4e2d7d0e03e9f482d2752dc8ada3c561e4) |
| success | `transfer` | borrower | deployer | [0x5a280a872b…](https://sepolia.etherscan.io/tx/0x5a280a872b3e90847d3f81b0cfd5687cd1d31aa512b95dcec11e7c7c64b8ac27) |
| success | `transfer` | liquidator | deployer | [0xa4efb47483…](https://sepolia.etherscan.io/tx/0xa4efb474834b3b1bc89cd3c38fdf084e96b2082b350ff2617d3c9d3c6477c30a) |

## Prices pushed with WETH at $2,000 (refresh before the run, restore after it)

| Status | Call | Contract | From | Transaction |
|---|---|---|---|---|
| success | `setPrice` | USDC price feed | oracle admin | [0x2ebeffb7db…](https://sepolia.etherscan.io/tx/0x2ebeffb7dba6183d7757bbc6a0c98e6f3114043b8bc0689221e3272eace03c8e) |
| success | `setPrice` | WETH price feed | oracle admin | [0xaa26b43653…](https://sepolia.etherscan.io/tx/0xaa26b43653bbc97b3c8d0f7798f86222e1b0c098f8ba6954e49cee5e049f6b5a) |
| success | `setPrice` | WBTC price feed | oracle admin | [0xb4ef57b3fd…](https://sepolia.etherscan.io/tx/0xb4ef57b3fd7bb270f887b9f460609b059b603baabb0b2aa2578370f3568067ae) |

## Open: supply 20,000 USDC; 5 WETH collateral; borrow 7,000 USDC

| Status | Call | Contract | From | Transaction |
|---|---|---|---|---|
| success | `mint` | USDC | supplier | [0xd6f7d594a9…](https://sepolia.etherscan.io/tx/0xd6f7d594a99ef9e560ea6dc58282bbb5b9ec8df1211b0af3dba5c49759b0aee5) |
| success | `approve` | USDC | supplier | [0x09198e350a…](https://sepolia.etherscan.io/tx/0x09198e350a4bf4f7a42a7fa553b1b8d633656ee1f32e6e5096b824444df1a597) |
| success | `supply` | LendingPool | supplier | [0x217a1c2b2b…](https://sepolia.etherscan.io/tx/0x217a1c2b2b472474f9bbbd09fa171cc9950443cdc3386deb7c69107004ce17b4) |
| success | `mint` | WETH | borrower | [0xe0e8c3b8a4…](https://sepolia.etherscan.io/tx/0xe0e8c3b8a4d74c21b0c3a8958b9ac97b85a8ec2cbc059b4976a4660f94148af2) |
| success | `approve` | WETH | borrower | [0xe5e48e4b87…](https://sepolia.etherscan.io/tx/0xe5e48e4b870a0f5784293a953a8f44080f94ea24c40163dca2ad546849a1c10e) |
| success | `depositCollateral` | LendingPool | borrower | [0xb15b0b6a00…](https://sepolia.etherscan.io/tx/0xb15b0b6a000241e41aa85c2d98bab9fdc04fcdc7afea8e237e362e19ca800d03) |
| success | `borrow` | LendingPool | borrower | [0x2d77189d85…](https://sepolia.etherscan.io/tx/0x2d77189d858b269ba0cd531c584fc616455417bbde9ca95f32761c45fd21e966) |
| success | `mint` | USDC | liquidator | [0xfefd9eb4d1…](https://sepolia.etherscan.io/tx/0xfefd9eb4d1404b7a8dc84ba59c6dd74b1b75106fe322d7ff1443ddcba8c657f4) |

## Crash: WETH to $1,700 (health factor below 1)

| Status | Call | Contract | From | Transaction |
|---|---|---|---|---|
| success | `setPrice` | USDC price feed | oracle admin | [0xf9551d9e2c…](https://sepolia.etherscan.io/tx/0xf9551d9e2cb2dcb09b2f02cf09fb7ed90e325b9f90dce4db0236da9acfc4b19e) |
| success | `setPrice` | WBTC price feed | oracle admin | [0xa1685eace3…](https://sepolia.etherscan.io/tx/0xa1685eace32a47b961cc01ebd0e16fe5817361f720aa0990abc7ea9ea662df3d) |
| success | `setPrice` | WETH price feed | oracle admin | [0xaa335a0314…](https://sepolia.etherscan.io/tx/0xaa335a03146fe857ef3f02c16385d49c47d07291bb0c4c85c0b19846f059c49b) |

## Liquidate: repay half the debt, seize WETH with the bonus

| Status | Call | Contract | From | Transaction |
|---|---|---|---|---|
| success | `approve` | USDC | liquidator | [0x42e68e3c61…](https://sepolia.etherscan.io/tx/0x42e68e3c619450759c453fe4e863eddcd8c3978d2c08745be12bea035751dbe2) |
| success | `liquidate` | LendingPool | liquidator | [0xc9720740b7…](https://sepolia.etherscan.io/tx/0xc9720740b7add41cccb96e5ab361b71e52514fdc202c147bd023558075439438) |

## Prices pushed with WETH at $2,000 (refresh before the run, restore after it)

| Status | Call | Contract | From | Transaction |
|---|---|---|---|---|
| success | `setPrice` | USDC price feed | oracle admin | [0xb7717d1be7…](https://sepolia.etherscan.io/tx/0xb7717d1be741b19bf9abb32e7330d590e00ce225d32564a6a294a8421cf3824c) |
| success | `setPrice` | WBTC price feed | oracle admin | [0x3c7d307051…](https://sepolia.etherscan.io/tx/0x3c7d3070517989adabfa6aeb8bdab09b827f729c406779be66a448855fe1863f) |
| success | `setPrice` | WETH price feed | oracle admin | [0x265f44326b…](https://sepolia.etherscan.io/tx/0x265f44326bb6aaa02c3567f8544be773d63286ae0749b07c457998f7b43cca63) |

## Outcome

- After the crash the borrower's health factor was 0.971: liquidatable.
- The liquidator repaid 3,500.000117 USDC (the 50% close factor) and received 2.151470660155882353 WETH, worth
  $3,657.50 at $1,700: a 4.5% net bonus (the 5% liquidation bonus less the protocol's 10% share of it).
- The borrower was left with 3,500 USDC of debt at health factor 1.103, and 1.297 once WETH was back at $2,000.
- Interest accrued in real time between steps (a few minutes: under 0.001 USDC).

Not listed: run-1797188899302.json, a broadcast record whose transactions were never sent (no hashes, no receipts): an interrupted first funding attempt.
