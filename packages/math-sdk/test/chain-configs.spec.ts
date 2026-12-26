import { describe, expect, it } from 'vitest';
import {
  CHAIN_MATH_CONFIGS,
  ELYSIUM_BOND_SQRT_PRICE_X96,
  ELYSIUM_INITIAL_SQRT_PRICE_X96,
  ELYSIUM_LAUNCH_LIQUIDITY,
  ELYSIUM_MATH_CONFIG,
  INK_BOND_SQRT_PRICE_X96,
  INK_INITIAL_SQRT_PRICE_X96,
  INK_LAUNCH_LIQUIDITY,
  INK_MATH_CONFIG,
  TOTAL_SUPPLY_WEI,
  getChainMathConfig,
  getLaunchModel,
} from '../src';

const Q96 = 2n ** 96n;

describe('chain math configs', () => {
  it.each(CHAIN_MATH_CONFIGS.map((c) => [`${c.slug} ${c.chainId}`, c] as const))(
    '%s: curve and pool supply add up to the total supply',
    (_name, c) => {
      expect(c.totalSupply).toBe(TOTAL_SUPPLY_WEI);
      expect(c.curveSupply + c.poolSupply).toBe(c.totalSupply);
      expect(c.curveSupplyNum).toBe(Number(c.curveSupply / 10n ** 18n));
      expect(c.curveSupplyNum + c.poolSupplyNum).toBe(c.totalSupplyNum);
    },
  );

  // Native-quote in-pool chains: the virtual reserves are the locked position's constant-product
  // equivalents, so they follow exactly from its liquidity and the opening and bond prices.
  it.each([
    [
      'elysium',
      ELYSIUM_MATH_CONFIG,
      ELYSIUM_LAUNCH_LIQUIDITY,
      ELYSIUM_INITIAL_SQRT_PRICE_X96,
      ELYSIUM_BOND_SQRT_PRICE_X96,
    ],
    [
      'ink',
      INK_MATH_CONFIG,
      INK_LAUNCH_LIQUIDITY,
      INK_INITIAL_SQRT_PRICE_X96,
      INK_BOND_SQRT_PRICE_X96,
    ],
  ] as const)('%s: reserves follow from the launch position', (_slug, c, liquidity, open, bond) => {
    const virtualQuote = (liquidity * Q96) / open;
    expect(c.virtualQuoteReserve).toBe(virtualQuote);
    expect(c.graduationTarget).toBe((liquidity * Q96) / bond - virtualQuote);
    expect(c.curveSupply).toBe((liquidity * (open - bond)) / Q96);
  });

  it('prices Ink in ETH with an optional prebuy', () => {
    expect(INK_MATH_CONFIG.quoteSymbol).toBe('ETH');
    expect(INK_MATH_CONFIG.minPrebuy).toBe(0n);
    // ~1.689 ETH opening market cap, ~5.51 ETH bought by graduation.
    expect(Number(INK_MATH_CONFIG.virtualQuoteReserve) / 1e18).toBeCloseTo(1.689, 3);
    expect(Number(INK_MATH_CONFIG.graduationTarget) / 1e18).toBeCloseTo(5.512, 3);
  });

  it('finds configs by chain ID, testnets included', () => {
    expect(getChainMathConfig(57073)?.slug).toBe('ink');
    expect(getChainMathConfig(763373)?.slug).toBe('ink');
    expect(getChainMathConfig(99801)?.slug).toBe('elysium');
    expect(getLaunchModel(57073)).toBe('v4-in-pool');
    expect(getLaunchModel(4663)).toBe('bonding-curve');
    // Unknown chains fall back to the bonding-curve model.
    expect(getChainMathConfig(1)).toBeUndefined();
    expect(getLaunchModel(1)).toBe('bonding-curve');
  });
});
