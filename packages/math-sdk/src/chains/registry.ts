import { ROBINHOOD_MATH_CONFIG } from './robinhood';
import { ARC_MATH_CONFIG } from './arc';
import { ELYSIUM_MATH_CONFIG } from './elysium';
import { INK_MATH_CONFIG } from './ink';
import type { ChainMathConfig, LaunchModel } from './types';

/**
 * Every chain with bonding-curve math. To add a chain: create `./<slug>.ts`
 * exporting a `ChainMathConfig`, then append it here.
 */
export const CHAIN_MATH_CONFIGS: readonly ChainMathConfig[] = [
  ROBINHOOD_MATH_CONFIG,
  ARC_MATH_CONFIG,
  // Arc testnet: Arc's launch model and parameters.
  { ...ARC_MATH_CONFIG, chainId: 5042002 },
  ELYSIUM_MATH_CONFIG,
  // Elysium testnet: Elysium's launch model and parameters.
  { ...ELYSIUM_MATH_CONFIG, chainId: 99801 },
  INK_MATH_CONFIG,
  // Ink Sepolia: Ink's launch model and parameters.
  { ...INK_MATH_CONFIG, chainId: 763373 },
];

export function getChainMathConfig(chainId: number): ChainMathConfig | undefined {
  return CHAIN_MATH_CONFIGS.find((c) => c.chainId === chainId);
}

/** A chain's launch model; chains without a math config are treated as bonding-curve chains. */
export function getLaunchModel(chainId: number): LaunchModel {
  return getChainMathConfig(chainId)?.model ?? 'bonding-curve';
}
