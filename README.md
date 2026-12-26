# Goton Launchpad

[![goton on HEY Research Lab](https://heyresearch.xyz/api/badge/goton)](https://heyresearch.xyz/project/goton?utm_source=badge&utm_medium=readme)

Goton is a fair token launchpad on Robinhood Chain, Arc Network, Elysium and Ink. Every token has a fixed supply
of 1,000,000,000, its liquidity is locked for good, and trading fees are split on-chain between
the creator, holders, buyback and burn, and the protocol.

This repository holds the smart contracts and the integration packages behind Goton, so anyone
can read, test and verify the code that runs on-chain.

- App: https://goton.fun
- Docs: https://docs.goton.fun
- Deployed contract addresses: https://docs.goton.fun/integration/contracts

## Networks

| Network         | Chain ID | Native currency | Launch model                                                 |
| --------------- | -------- | --------------- | ------------------------------------------------------------ |
| Robinhood Chain | 4663     | ETH             | Bonding curve, then graduation into a locked Uniswap v4 pool |
| Arc Network     | 5042     | USDC            | Full supply in a locked Uniswap v4 pool from the first block |
| Elysium         | 99901    | HYPE            | Full supply in a locked Uniswap v4 pool from the first block |

## Official $GOTON

Any other token named goton is not ours.

| Network         | Address                                      |
| --------------- | -------------------------------------------- |
| Robinhood Chain | `0xa8b876c36178e98f3142dde60c40c64fb0f8fbc9` |
| Arc Network     | `0x9a71AE5c0068A258d0e38E10736a69e16Eb07d86` |
| Elysium         | `0xE3060d51F616C1A4042D33ae57698333c3a17772` |

## Elsewhere

- HEY Research Lab: https://heyresearch.xyz/project/goton
- HoodL2 (Robinhood Chain directory): https://hood.link/goton
- GeckoTerminal pools: https://www.geckoterminal.com/arc/pools and https://www.geckoterminal.com/elysium/pools

## What the contracts guarantee

- **Fixed supply.** Each token mints 1,000,000,000 units at creation and can never mint again.
- **Locked liquidity.** Pool positions are owned by contracts that have no way to remove
  liquidity, so neither the creator nor Goton can withdraw it.
- **Fees split on-chain.** Pool fees and the creator tax (0 to 10%, fixed at launch) are split by
  `GotonFeeSplitter` according to each token's configuration.
- **Anti-snipe.** A launch fee starts at 99% and decays to zero within seconds of the first block.
- **Permissionless graduation.** On Robinhood Chain anyone can graduate a full curve into its v4
  pool through `GotonV4Graduator`.
- **Bounded emergency pause.** For incident response, `GotonV4Hook` can pause swaps on Goton
  pools; each pause expires on its own after 3 days (`PAUSE_MAX`). Pausing only stops swaps: it
  cannot move funds or liquidity.

## Layout

```text
contracts/
  src/core/        Chain-agnostic contracts: v4 hook, router, graduator, buyback, fee splitter,
                   limit orders, vesting, token and bonding curve
  src/chains/      Per-chain factories (robinhood, arc, elysium)
  src/libraries/   Curve, fee and anti-snipe math
  src/interfaces/  Contract interfaces
  src/legacy/      Superseded contracts, kept because earlier tokens are still live
  test/            Foundry unit, fuzz, invariant and fork tests
  script/          Deploy scripts
  scripts/         Source verification against the block explorers
packages/
  contracts-abi/   Typed ABIs for the deployed contracts
  math-sdk/        Curve, fee and price math matching the contracts
```

## Build and test

Contracts need [Foundry](https://book.getfoundry.sh):

```bash
cd contracts
git clone --depth 1 --branch v1.16.2 https://github.com/foundry-rs/forge-std.git lib/forge-std
forge build
forge test --no-match-path '*fork*'
```

Fork tests read live chain state and need an RPC URL; see the comments at the top of each
`*.fork.t.sol` file.

The TypeScript packages need [Bun](https://bun.sh):

```bash
bun install
bun run test
bun run typecheck
```

## Verifying a deployment

`contracts/scripts/verify-robinhood.sh` and `contracts/scripts/verify-sourcify.sh` rebuild the
sources and verify them against the block explorers.

Contracts deployed before the move to BUSL-1.1 were verified with an MIT header, and their
verified source on the explorers stays under MIT. Rebuilding them from this repository gives the
same bytecode except for the metadata hash, which covers the license comment, so explorers
report a partial match.

## License

- **BUSL-1.1** ([LICENSE](LICENSE)): the Goton contracts in `contracts/src/core`,
  `contracts/src/chains`, `contracts/src/libraries` (except `libraries/v4`) and
  `contracts/src/legacy`, and `packages/math-sdk`. You may read, copy, modify and test them,
  but production use needs a commercial license from Goton Labs until the Change Date
  (2030-12-03), when they convert to GPL-2.0-or-later.
- **MIT** ([LICENSE-MIT](LICENSE-MIT)): the interfaces in `contracts/src/interfaces`, the
  Uniswap v4 ports in `contracts/src/libraries/v4`, the tests, the deploy and verify scripts,
  and `packages/contracts-abi`, so integrators can build on them freely.

Each Solidity file states its license in its SPDX header.

## Security

Please report vulnerabilities privately. See [SECURITY.md](SECURITY.md).

## About this repository

This repository is published from Goton's development repository on each release. Pull
requests are welcome for discussion, but changes land upstream first and arrive here with the
next release.
