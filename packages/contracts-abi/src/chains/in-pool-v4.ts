import type { ChainAbis } from './types';
import { gotonInPoolV4FactoryAbi } from '../v2/goton-in-pool-v4-factory.abi';
import { launchpadTokenAbi } from '../v2/launchpad-token.abi';
import { vestingVaultAbi } from '../v2/vesting-vault.abi';
import { gotonV4HookAbi } from '../v2/goton-v4-hook.abi';
import { gotonFeeSplitterAbi } from '../v2/goton-fee-splitter.abi';
import { gotonV4RouterAbi } from '../v2/goton-v4-router.abi';
import { gotonV4BuybackAbi } from '../v2/goton-v4-buyback.abi';

/**
 * ABI set of an in-pool Uniswap v4 chain (GotonInPoolV4Factory): no bonding curve, no V3 locker.
 * Chain modules only add their chain ID and slug.
 */
export function inPoolV4Abis<const Id extends number, const Slug extends string>(
  chainId: Id,
  slug: Slug,
) {
  return {
    chainId,
    slug,
    factoryV2: gotonInPoolV4FactoryAbi,
    token: launchpadTokenAbi,
    memeHook: gotonV4HookAbi,
    feeSplitter: gotonFeeSplitterAbi,
    router: gotonV4RouterAbi,
    buyback: gotonV4BuybackAbi,
    vestingVault: vestingVaultAbi,
  } as const satisfies ChainAbis;
}
