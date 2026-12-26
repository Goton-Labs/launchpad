import { TOTAL_SUPPLY_NUM, TOTAL_SUPPLY_WEI } from '../constants';
import type { ChainMathConfig } from './types';

/**
 * Ink launches go straight into a Uniswap v4 pool quoted in native ETH (18 decimals,
 * currency0 = address(0)): the Arc model with 100% of supply as single-sided liquidity over
 * [INK_TICK_LOWER, INK_INITIAL_TICK]. Within that range the pool behaves like x * y = k with the
 * virtual reserves below. Values are exact outputs of the contracts' TickMath and
 * V4Lib.liquidityForAmount1 (LaunchpadV2FactoryInk defaults).
 */

export const INK_INITIAL_TICK = 202_000; // opening market cap ≈ 1.689 ETH
export const INK_BOND_TICK = 173_000; // graduation market cap ≈ 30.70 ETH
export const INK_TICK_LOWER = -887_200;
export const INK_INITIAL_SQRT_PRICE_X96 = 1927678248329847372080333878109930n;
export const INK_BOND_SQRT_PRICE_X96 = 452208823828820877128869311320775n;
/** Liquidity of the locked launch position. */
export const INK_LAUNCH_LIQUIDITY = 41100304256121642060962n;

// Ink charges a 0.0005 ETH launch fee instead of a mandatory prebuy, so the prebuy is optional.
export const INK_MIN_PREBUY_WEI = 0n;
// Equivalent constant-product reserves (pre-fee), derived from INK_LAUNCH_LIQUIDITY
export const INK_VIRTUAL_QUOTE_WEI = 1_689_235_009_945_770_764n; // ≈ 1.689 ETH
export const INK_GRADUATION_TARGET_WEI = 5_511_645_232_546_702_261n; // ETH bought to reach the bond tick
// Tokens bought by graduation: L * (sqrtP_open - sqrtP_bond) / 2^96 (same 765.4M as Arc).
export const INK_CURVE_TOKEN_SUPPLY_WEI =
  (INK_LAUNCH_LIQUIDITY * (INK_INITIAL_SQRT_PRICE_X96 - INK_BOND_SQRT_PRICE_X96)) / 2n ** 96n;
export const INK_CURVE_TOKEN_SUPPLY_NUM = 765_412_706;

/** Ink (Chain ID: 57073) Math Specification: in-pool Uniswap v4, native ETH quote. */
export const INK_MATH_CONFIG = {
  chainId: 57073,
  slug: 'ink',
  name: 'Ink',
  model: 'v4-in-pool',
  quoteSymbol: 'ETH',
  quoteDecimals: 18,
  totalSupply: TOTAL_SUPPLY_WEI,
  totalSupplyNum: TOTAL_SUPPLY_NUM,
  curveSupply: INK_CURVE_TOKEN_SUPPLY_WEI,
  curveSupplyNum: INK_CURVE_TOKEN_SUPPLY_NUM,
  poolSupply: TOTAL_SUPPLY_WEI - INK_CURVE_TOKEN_SUPPLY_WEI,
  poolSupplyNum: TOTAL_SUPPLY_NUM - INK_CURVE_TOKEN_SUPPLY_NUM,
  virtualQuoteReserve: INK_VIRTUAL_QUOTE_WEI,
  graduationTarget: INK_GRADUATION_TARGET_WEI,
  minPrebuy: INK_MIN_PREBUY_WEI,
} as const;
INK_MATH_CONFIG satisfies ChainMathConfig;
