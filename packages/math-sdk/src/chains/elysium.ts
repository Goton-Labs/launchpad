import { TOTAL_SUPPLY_NUM, TOTAL_SUPPLY_WEI } from '../constants';
import type { ChainMathConfig } from './types';

/**
 * Elysium launches go straight into a Uniswap v4 pool quoted in native HYPE (18 decimals,
 * currency0 = address(0)): the Arc model with 100% of supply as single-sided liquidity over
 * [ELYSIUM_TICK_LOWER, ELYSIUM_INITIAL_TICK]. Within that range the pool behaves like x * y = k
 * with the virtual reserves below. Values are exact outputs of the contracts' TickMath and
 * V4Lib.liquidityForAmount1 (LaunchpadV2FactoryElysium defaults).
 */

export const ELYSIUM_INITIAL_TICK = 173_200; // opening market cap ≈ 30.09 HYPE
export const ELYSIUM_BOND_TICK = 144_200; // graduation market cap ≈ 546.7 HYPE
export const ELYSIUM_TICK_LOWER = -887_200;
export const ELYSIUM_INITIAL_SQRT_PRICE_X96 = 456753369703717676765742555242947n;
export const ELYSIUM_BOND_SQRT_PRICE_X96 = 107148536988744448651341054798595n;
/** Liquidity of the locked launch position. */
export const ELYSIUM_LAUNCH_LIQUIDITY = 173459393557747126646573n;

export const ELYSIUM_MIN_PREBUY_WEI = 0n; // optional: a launch fee is charged instead
// Equivalent constant-product reserves (pre-fee), derived from ELYSIUM_LAUNCH_LIQUIDITY
export const ELYSIUM_VIRTUAL_QUOTE_WEI = 30_088_161_213_421_405_382n; // ≈ 30.09 HYPE
export const ELYSIUM_GRADUATION_TARGET_WEI = 98_171_817_024_662_821_595n; // HYPE bought to reach the bond tick
// Tokens bought by graduation: L * (sqrtP_open - sqrtP_bond) / 2^96 (same 765.4M as Arc).
export const ELYSIUM_CURVE_TOKEN_SUPPLY_WEI =
  (ELYSIUM_LAUNCH_LIQUIDITY * (ELYSIUM_INITIAL_SQRT_PRICE_X96 - ELYSIUM_BOND_SQRT_PRICE_X96)) /
  2n ** 96n;
export const ELYSIUM_CURVE_TOKEN_SUPPLY_NUM = 765_412_706;

/** Elysium (Chain ID: 99901) Math Specification: in-pool Uniswap v4, native HYPE quote. */
export const ELYSIUM_MATH_CONFIG = {
  chainId: 99901,
  slug: 'elysium',
  name: 'Elysium',
  model: 'v4-in-pool',
  quoteSymbol: 'HYPE',
  quoteDecimals: 18,
  totalSupply: TOTAL_SUPPLY_WEI,
  totalSupplyNum: TOTAL_SUPPLY_NUM,
  curveSupply: ELYSIUM_CURVE_TOKEN_SUPPLY_WEI,
  curveSupplyNum: ELYSIUM_CURVE_TOKEN_SUPPLY_NUM,
  poolSupply: TOTAL_SUPPLY_WEI - ELYSIUM_CURVE_TOKEN_SUPPLY_WEI,
  poolSupplyNum: TOTAL_SUPPLY_NUM - ELYSIUM_CURVE_TOKEN_SUPPLY_NUM,
  virtualQuoteReserve: ELYSIUM_VIRTUAL_QUOTE_WEI,
  graduationTarget: ELYSIUM_GRADUATION_TARGET_WEI,
  minPrebuy: ELYSIUM_MIN_PREBUY_WEI,
} as const;
ELYSIUM_MATH_CONFIG satisfies ChainMathConfig;
