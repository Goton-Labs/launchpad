# Ink Architecture (Chain ID: 57073, Sepolia 763373)

## 1. Network Overview

- **Network Name**: Ink (Kraken)
- **Chain ID**: 57073 (Sepolia testnet 763373)
- **Network Type**: OP Stack L2 (Superchain) settling to Ethereum, 1 s blocks
- **Native Gas Asset**: ETH (18 decimals); WETH is the OP Stack predeploy `0x4200000000000000000000000000000000000006`
- **RPC Endpoint**: `https://rpc-gel.inkonchain.com` (alternative `https://rpc-qnd.inkonchain.com`)
- **Block Explorer**: `https://explorer.inkonchain.com` (Blockscout)
- **Docs**: `https://docs.inkonchain.com`

---

## 2. Launch Model: In-Pool Uniswap v4, quoted in native ETH

The Arc model (`../arc/README.md`) with native ETH as the quote currency, the same shape as Elysium
(`../elysium/README.md`) with ETH in place of HYPE.

1. `LaunchpadV2FactoryInk.launchToken` deploys the token and initializes an ETH/token pool
   (fee 1%, tickSpacing 200, hook `GotonV4Hook`) at tick 202000 (≈ 1.689 ETH market cap, the
   Robinhood Chain curve's 1.68 ETH opening). ETH is `address(0)`, so it is always currency0.
2. 100% of supply is added as single-sided liquidity over `[-887200, 202000]`. The position is owned
   by the factory, which cannot remove it: locked forever.
3. Each launch pays a flat launch fee (0.0005 ETH by default, the Robinhood Chain fee) to the
   protocol instead of a mandatory prebuy: `minPrebuy` is 0. An optional creator prebuy (≤ 5% of
   supply) is swapped in the same transaction.
4. Graduation is in place: the hook flips `bonded` to false once price crosses bond tick 173000
   (≈ 30.70 ETH market cap, the same 18.17x as Arc and Elysium). Trading continues in the same pool.

Owner-tunable through `setLaunchParams` (ticks, minimum prebuy, dev-buy cap up to 10%, protocol cut
up to 30%) and `setLaunchFee` (capped at 0.01 ETH; `INK_LAUNCH_FEE_WEI` in the deploy script). `pause()` stops new launches.

---

## 3. Contracts

- **`LaunchpadV2FactoryInk.sol`** (this folder): Ink parameters only. All launch logic is in
  `../../core/GotonInPoolV4Factory.sol`, shared with Arc and Elysium.
- Shared with other chains (`../../core/`): `GotonV4Hook`, `GotonFeeSplitter` (pays holders,
  protocol and creator in native ETH), `GotonV4Router` (native `msg.value` buys), `GotonV4Buyback`,
  `VestingVault`, `LaunchpadToken`.

Deploy with `script/ink/DeployInk.s.sol` (mainnet requires `OWNER_SAFE`); fork tests are in
`test/ink/` (`INK_RPC_URL=https://rpc-gel.inkonchain.com forge test --match-path 'test/ink/*'`).
Verify on Sourcify, which supports both Ink chains (`forge verify-contract --verifier sourcify`).

---

## 4. External Uniswap v4 Infrastructure (mainnet)

From Uniswap's v4 deployments page, each checked for bytecode on Ink mainnet:

- **PoolManager**: `0x360e68faccca8ca495c1b759fd9eee466db9fb32`
- **PositionManager**: `0x1b35d13a2e2528f192637f14b05f0dc0e7deb566` (not used by launches)
- **StateView**: `0x76fd297e2d437cd7f76d50f01afe6160f86e9990`
- **Quoter**: `0x8928074CA1b241D8Ec02815881c1Af11E8bC5219`
- **Universal Router**: `0x112908dac86e20e7241b0927479ea3bf935d1fa0`
- **Permit2**: `0x000000000022D473030F116dDEE9F6B43aC78BA3`

The PoolManager address is mainnet only: a Sepolia deploy must pass `INK_POOL_MANAGER_V4`.
