# Elysium Architecture (Chain ID: 99901, testnet 99801)

## 1. Network Overview

- **Network Name**: Elysium (Kinetiq)
- **Chain ID**: 99901 (testnet 99801)
- **Network Type**: Arbitrum Orbit (Nitro/ArbOS) L2 settling to HyperEVM (chain 999), 100 ms blocks
- **Native Gas Asset**: HYPE (18 decimals), bridged 1:1 from HyperEVM
- **RPC Endpoint**: `https://rpc.elysium.kinetiq.xyz` (testnet `https://testnet-rpc.elysium.kinetiq.xyz`)
- **Block Explorer**: `https://elysium.kinetiq.xyz/explorer` (testnet `/testnet-explorer`)
- **Docs**: `https://elysium.kinetiq.xyz/docs`

---

## 2. Launch Model: In-Pool Uniswap v4, quoted in native HYPE

The Arc model (`../arc/README.md`) with native HYPE as the quote currency. Elysium launchpads such
as Eleos, Montra and Ascend use the same shape: a v4 pool with a launchpad hook, paired with HYPE.

1. `LaunchpadV2FactoryElysium.launchToken` deploys the token and initializes a HYPE/token pool
   (fee 1%, tickSpacing 200, hook `GotonV4Hook`) at tick 173200 (≈ 30.09 HYPE market cap). HYPE is
   `address(0)`, so it is always currency0.
2. 100% of supply is added as single-sided liquidity over `[-887200, 173200]`. The position is owned
   by the factory, which cannot remove it: locked forever.
3. The creator's prebuy (≥ 0.05 HYPE, ≤ 5% of supply) is swapped in the same transaction.
4. Graduation is in place: the hook flips `bonded` to false once price crosses bond tick 144200
   (≈ 546.7 HYPE market cap, the same 18.17x as Arc). Trading continues in the same pool.

Owner-tunable through `setLaunchParams` (ticks, minimum prebuy, dev-buy cap up to 10%, protocol cut
up to 30%) and `setLaunchFee` (capped at 1 HYPE). `pause()` stops new launches.

---

## 3. Contracts

- **`LaunchpadV2FactoryElysium.sol`** (this folder): Elysium parameters only. All launch logic is
  in `../../core/GotonInPoolV4Factory.sol`, shared with Arc.
- Shared with other chains (`../../core/`): `GotonV4Hook`, `GotonFeeSplitter` (pays holders,
  protocol and creator in native HYPE), `GotonV4Router` (native `msg.value` buys), `GotonV4Buyback`,
  `VestingVault`, `LaunchpadToken`.

Deploy with `script/elysium/DeployElysium.s.sol`; fork tests are in `test/elysium/`
(`ELYSIUM_RPC_URL=https://rpc.elysium.kinetiq.xyz forge test --match-path 'test/elysium/*'`).

---

## 4. External Uniswap v4 Infrastructure (mainnet)

- **PoolManager**: `0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1`
- **PositionManager**: `0x1d1C51b9d07fD27d36412A2b66CC23D19Eb3E518` (not used by launches)
- **Permit2**: `0x000000000022D473030F116dDEE9F6B43aC78BA3`
- **WHYPE**: `0xbA876237B0F021A6c6D852d6c26E107997cC5E81`

The PoolManager is not deployed on testnet (99801): a testnet deploy must pass
`ELYSIUM_POOL_MANAGER_V4`. Kinetiq's docs list no Uniswap contracts; the addresses above come from
on-chain launch activity (Bitquery) and were checked for bytecode on mainnet.
