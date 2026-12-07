import fs from 'node:fs';
import path from 'node:path';

const CONTRACTS_OUT = path.resolve(__dirname, '../../../contracts/out');
const TARGET_DIR = path.resolve(__dirname, '../src/v2');

if (!fs.existsSync(TARGET_DIR)) {
  fs.mkdirSync(TARGET_DIR, { recursive: true });
}

interface ContractExportConfig {
  sourceFile: string;
  contractName: string;
  outputName: string;
  exportVarName: string;
}

const CONTRACTS_TO_EXPORT: ContractExportConfig[] = [
  {
    sourceFile: 'LaunchpadFactory.sol',
    contractName: 'LaunchpadFactory',
    outputName: 'launchpad-factory-v1.abi.ts',
    exportVarName: 'launchpadFactoryAbi',
  },
  {
    sourceFile: 'BondingCurve.sol',
    contractName: 'BondingCurve',
    outputName: 'bonding-curve.abi.ts',
    exportVarName: 'bondingCurveAbi',
  },
  {
    sourceFile: 'LaunchpadToken.sol',
    contractName: 'LaunchpadToken',
    outputName: 'launchpad-token.abi.ts',
    exportVarName: 'launchpadTokenAbi',
  },
  {
    sourceFile: 'LaunchpadV2Factory.sol',
    contractName: 'LaunchpadV2Factory',
    outputName: 'launchpad-v2-factory.abi.ts',
    exportVarName: 'launchpadV2FactoryAbi',
  },
  {
    // Shared by every in-pool v4 chain factory (Arc, Elysium): they only add constructor defaults.
    sourceFile: 'GotonInPoolV4Factory.sol',
    contractName: 'GotonInPoolV4Factory',
    outputName: 'goton-in-pool-v4-factory.abi.ts',
    exportVarName: 'gotonInPoolV4FactoryAbi',
  },
  {
    sourceFile: 'HolderFeeDistributor.sol',
    contractName: 'HolderFeeDistributor',
    outputName: 'holder-fee-distributor.abi.ts',
    exportVarName: 'holderFeeDistributorAbi',
  },
  {
    sourceFile: 'BuybackBurner.sol',
    contractName: 'BuybackBurner',
    outputName: 'buyback-burner.abi.ts',
    exportVarName: 'buybackBurnerAbi',
  },
  {
    sourceFile: 'LiquidityLocker.sol',
    contractName: 'LiquidityLocker',
    outputName: 'liquidity-locker.abi.ts',
    exportVarName: 'liquidityLockerAbi',
  },
  {
    sourceFile: 'VestingVault.sol',
    contractName: 'VestingVault',
    outputName: 'vesting-vault.abi.ts',
    exportVarName: 'vestingVaultAbi',
  },
  {
    sourceFile: 'ProtoLiquidityLockerV4.sol',
    contractName: 'ProtoLiquidityLockerV4',
    outputName: 'proto-liquidity-locker-v4.abi.ts',
    exportVarName: 'protoLiquidityLockerV4Abi',
  },
  {
    sourceFile: 'ProtoMemeHook.sol',
    contractName: 'ProtoMemeHook',
    outputName: 'proto-meme-hook.abi.ts',
    exportVarName: 'protoMemeHookAbi',
  },
  {
    sourceFile: 'GotonV4Hook.sol',
    contractName: 'GotonV4Hook',
    outputName: 'goton-v4-hook.abi.ts',
    exportVarName: 'gotonV4HookAbi',
  },
  {
    sourceFile: 'GotonFeeSplitter.sol',
    contractName: 'GotonFeeSplitter',
    outputName: 'goton-fee-splitter.abi.ts',
    exportVarName: 'gotonFeeSplitterAbi',
  },
  {
    sourceFile: 'GotonV4Graduator.sol',
    contractName: 'GotonV4Graduator',
    outputName: 'goton-v4-graduator.abi.ts',
    exportVarName: 'gotonV4GraduatorAbi',
  },
  {
    sourceFile: 'GotonV4Buyback.sol',
    contractName: 'GotonV4Buyback',
    outputName: 'goton-v4-buyback.abi.ts',
    exportVarName: 'gotonV4BuybackAbi',
  },
  {
    sourceFile: 'GotonV4Router.sol',
    contractName: 'GotonV4Router',
    outputName: 'goton-v4-router.abi.ts',
    exportVarName: 'gotonV4RouterAbi',
  },
  {
    sourceFile: 'GotonLimitOrders.sol',
    contractName: 'GotonLimitOrders',
    outputName: 'goton-limit-orders.abi.ts',
    exportVarName: 'gotonLimitOrdersAbi',
  },
  {
    sourceFile: 'GotonTeamSplitter.sol',
    contractName: 'GotonTeamSplitter',
    outputName: 'goton-team-splitter.abi.ts',
    exportVarName: 'gotonTeamSplitterAbi',
  },
  {
    sourceFile: 'GotonTeamSplitter.sol',
    contractName: 'GotonTeamSplitterFactory',
    outputName: 'goton-team-splitter-factory.abi.ts',
    exportVarName: 'gotonTeamSplitterFactoryAbi',
  },
];

for (const item of CONTRACTS_TO_EXPORT) {
  const jsonPath = path.join(CONTRACTS_OUT, item.sourceFile, `${item.contractName}.json`);
  if (!fs.existsSync(jsonPath)) {
    console.warn(`[export-foundry-abis] Skipped missing artifact: ${jsonPath}`);
    continue;
  }

  const rawJson = fs.readFileSync(jsonPath, 'utf8');
  const parsed = JSON.parse(rawJson);
  let abi = parsed.abi;

  // Add legacy compatibility overloads for LaunchpadV2Factory
  if (item.contractName === 'LaunchpadV2Factory') {
    abi = [
      ...abi,
      {
        type: 'function',
        name: 'launchTokenV2',
        inputs: [
          { name: 'name', type: 'string', internalType: 'string' },
          { name: 'symbol', type: 'string', internalType: 'string' },
          { name: 'logo', type: 'string', internalType: 'string' },
          { name: 'description', type: 'string', internalType: 'string' },
          { name: 'twitter', type: 'string', internalType: 'string' },
          { name: 'telegram', type: 'string', internalType: 'string' },
          { name: 'website', type: 'string', internalType: 'string' },
        ],
        outputs: [
          { name: 'tokenAddress', type: 'address', internalType: 'address' },
          { name: 'curveAddress', type: 'address', internalType: 'address' },
        ],
        stateMutability: 'payable',
      },
      {
        type: 'event',
        name: 'TokenLaunched',
        inputs: [
          { name: 'token', type: 'address', indexed: true, internalType: 'address' },
          { name: 'curve', type: 'address', indexed: true, internalType: 'address' },
          { name: 'creator', type: 'address', indexed: true, internalType: 'address' },
          { name: 'pairedToken', type: 'address', indexed: false, internalType: 'address' },
          { name: 'positionId', type: 'uint256', indexed: false, internalType: 'uint256' },
          { name: 'initialBuyAmount', type: 'uint256', indexed: false, internalType: 'uint256' },
        ],
        anonymous: false,
      },
    ];
  }

  const content = `/**
 * Canonical ABI for ${item.contractName}
 * Auto-generated from Foundry compilation output: contracts/out/${item.sourceFile}/${item.contractName}.json
 * Do not edit directly; run \`bun run export-abis\` in packages/contracts-abi.
 */

export const ${item.exportVarName} = ${JSON.stringify(abi, null, 2)} as const;
`;

  const outputPath = path.join(TARGET_DIR, item.outputName);
  fs.writeFileSync(outputPath, content, 'utf8');
  console.info(
    `[export-foundry-abis] Exported ${item.exportVarName} -> ${item.outputName} (${abi.length} items)`,
  );
}
