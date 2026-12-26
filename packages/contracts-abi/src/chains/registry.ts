import { ROBINHOOD_ABIS } from './robinhood';
import { ARC_ABIS } from './arc';
import { ELYSIUM_ABIS } from './elysium';
import { INK_ABIS } from './ink';
import type { ChainAbis } from './types';

/**
 * ABI sets per chain. The first entry is the fallback for unknown chain IDs.
 * To add a chain: create `./<slug>.ts` exporting a `ChainAbis`, then append it here.
 */
/** Arc testnet shares Arc's contracts and ABIs. */
export const ARC_TESTNET_CHAIN_ID = 5042002;
/** Elysium testnet shares Elysium's contracts and ABIs. */
export const ELYSIUM_TESTNET_CHAIN_ID = 99801;
/** Ink Sepolia shares Ink's contracts and ABIs. */
export const INK_TESTNET_CHAIN_ID = 763373;

export const CHAIN_ABIS: readonly ChainAbis[] = [
  ROBINHOOD_ABIS,
  ARC_ABIS,
  { ...ARC_ABIS, chainId: ARC_TESTNET_CHAIN_ID },
  ELYSIUM_ABIS,
  { ...ELYSIUM_ABIS, chainId: ELYSIUM_TESTNET_CHAIN_ID },
  INK_ABIS,
  { ...INK_ABIS, chainId: INK_TESTNET_CHAIN_ID },
];

export function getChainAbis(chainId?: number): ChainAbis {
  return CHAIN_ABIS.find((c) => c.chainId === chainId) ?? CHAIN_ABIS[0];
}
