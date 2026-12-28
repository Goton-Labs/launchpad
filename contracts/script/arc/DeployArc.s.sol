// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {LaunchpadV2FactoryArc} from "../../src/chains/arc/LaunchpadV2FactoryArc.sol";
import {GotonV4Hook} from "../../src/core/GotonV4Hook.sol";
import {GotonFeeSplitterDeployer} from "../../src/core/GotonFeeSplitter.sol";
import {GotonV4Router} from "../../src/core/GotonV4Router.sol";
import {GotonV4Buyback} from "../../src/core/GotonV4Buyback.sol";
import {VestingVault} from "../../src/core/VestingVault.sol";
import {HookMiner} from "../lib/HookMiner.sol";
import {SameAddress} from "../lib/SameAddress.sol";
import {IPoolManagerV4} from "../../src/interfaces/external/IUniswapV4Core.sol";

/**
 * @title DeployArc
 * @notice Deploys Goton's in-pool Uniswap v4 launch stack on Arc Network (Chain ID: 5042):
 *           1. GotonV4Hook via CREATE2 at an address whose low bits equal its permission
 *              flags (0x20CC), mined in this script.
 *           2. GotonFeeSplitterDeployer + LaunchpadV2FactoryArc (Argus portal defaults: open tick 405400, bond tick 376400,
 *              optional prebuy, 5% max dev buy), then 20% protocol cut and a 1 USDC launch fee.
 *           3. hook.setFactory(factory), sent by the hook admin: the deployer, or with OWNER_SAFE
 *              the Safe after the deploy (the script logs the call; launches revert until then).
 *           4. GotonV4Router (frontend swaps; accepts native USDC msg.value for buys).
 *           5. GotonV4Buyback, set as the factory's buyback vault (TWAP-guarded buyback-and-burn).
 *           6. VestingVault (deployed before the factory, which then becomes its launcher) for creators
 *              who vest their prebuy.
 *
 * Usage:
 *   forge script contracts/script/arc/DeployArc.s.sol \
 *     --rpc-url https://rpc.mainnet.arc.io \
 *     --broadcast \
 *     --private-key $PRIVATE_KEY
 *
 * Env vars (optional overrides):
 *   PRIVATE_KEY / MNEMONIC     - deployer key
 *   PROTOCOL_FEE_RECIPIENT     - treasury (also default buyback & liquidity vault)
 *   ARC_POOL_MANAGER_V4        - Uniswap v4 PoolManager
 *   ARC_USDC                   - USDC ERC-20 (6 decimals)
 *   ARC_PROTOCOL_FEE_BPS       - protocol cut of each tax payment (default 2000 = 20%, max 3000)
 *   ARC_MIN_PREBUY_USDC6       - smallest creator prebuy, in USDC units (default 0: optional)
 *   ARC_LAUNCH_FEE_WEI         - flat fee per launch, in native USDC wei (18 dp; default 1 USDC,
 *                                max 10 USDC), charged instead of a mandatory prebuy
 *   OWNER_SAFE                 - Safe multisig that takes ownership and is the hook admin, whose
 *                                pause/guardian/setFactory rights are immutable (required on mainnet
 *                                unless ALLOW_EOA_OWNER=true); also the default fee recipient
 *   EMERGENCY_GUARDIAN         - optional incident-response guardian for the factory and the hook
 */
contract DeployArc is Script {
    function run() external returns (address factoryAddress, address hookAddress, address routerAddress) {
        uint256 deployerPrivateKey;
        address deployer;
        bool hasExplicitKey = false;

        string memory mnemonic = vm.envOr("MNEMONIC", string(""));
        if (bytes(mnemonic).length > 0) {
            (deployer, deployerPrivateKey) = deriveRememberKey(mnemonic, 0);
            hasExplicitKey = true;
        } else {
            try vm.envUint("PRIVATE_KEY") returns (uint256 pk) {
                deployerPrivateKey = pk;
                deployer = vm.addr(pk);
                hasExplicitKey = true;
            } catch {
                deployer = msg.sender;
            }
        }

        // Mainnet admin goes to a Safe multisig; fees default to it too.
        address ownerSafe = vm.envOr("OWNER_SAFE", address(0));
        // A Safe is a contract: an EOA passed as OWNER_SAFE would defeat the check.
        if (ownerSafe.code.length == 0 && block.chainid == 5042 && !vm.envOr("ALLOW_EOA_OWNER", false)) {
            revert("Set OWNER_SAFE to a Safe multisig contract for mainnet, or ALLOW_EOA_OWNER=true");
        }
        // No hardcoded fallback: a forgotten env var must stop the deploy, not route fees to an old wallet.
        address payable feeRecipient = payable(vm.envOr("PROTOCOL_FEE_RECIPIENT", ownerSafe));
        if (feeRecipient == address(0)) revert("Set PROTOCOL_FEE_RECIPIENT or OWNER_SAFE");
        IPoolManagerV4 poolManager =
            IPoolManagerV4(vm.envOr("ARC_POOL_MANAGER_V4", address(0x8366a39CC670B4001A1121B8F6A443A643e40951)));
        address usdc = vm.envOr("ARC_USDC", address(0x3600000000000000000000000000000000000000));

        // The hook admin (pause, guardian, setFactory) is immutable, so on mainnet it is the Safe.
        address hookAdmin = ownerSafe != address(0) ? ownerSafe : deployer;
        (bytes32 hookSalt,) = HookMiner.mine(poolManager, hookAdmin);

        console.log("=== ARC NETWORK GOTON V4 DEPLOYER ===");
        console.log("Chain ID          :", block.chainid);
        console.log("Deployer          :", deployer);
        console.log("Fee Recipient     :", feeRecipient);
        console.log("PoolManager       :", address(poolManager));

        if (hasExplicitKey) {
            vm.startBroadcast(deployerPrivateKey);
        } else {
            vm.startBroadcast();
        }

        (factoryAddress, hookAddress, routerAddress) =
            _deploy(poolManager, usdc, feeRecipient, deployer, hookAdmin, hookSalt);

        vm.stopBroadcast();

        console.log("=== DEPLOYMENT COMPLETE ===");
        console.log("LaunchpadV2FactoryArc :", factoryAddress);
        console.log("GotonV4Hook           :", hookAddress);
        console.log("GotonV4Router         :", routerAddress);
        LaunchpadV2FactoryArc factory = LaunchpadV2FactoryArc(factoryAddress);
        console.log("Opening tick          :", uint256(int256(factory.initialTick())), "(~$2,480 FDV)");
        console.log("Bond tick             :", uint256(int256(factory.bondTick())), "(~$45,079 FDV)");
        console.log("Min prebuy (USDC 6dp) :", factory.minPrebuy());
        console.log("Protocol cut (bps)    :", factory.protocolFeeBps());
    }

    function _deploy(
        IPoolManagerV4 poolManager,
        address usdc,
        address payable feeRecipient,
        address deployer,
        address hookAdmin,
        bytes32 hookSalt
    ) internal returns (address factory, address hook, address router) {
        GotonV4Hook gotonHook = new GotonV4Hook{salt: hookSalt}(poolManager, hookAdmin);
        VestingVault vestingVault = new VestingVault(deployer);
        // CREATE3 through CreateX: the same factory address on every chain (ADR 006).
        factory = SameAddress.deploy(
            deployer,
            abi.encodePacked(
                type(LaunchpadV2FactoryArc).creationCode,
                abi.encode(
                    poolManager, usdc, gotonHook, new GotonFeeSplitterDeployer(), feeRecipient, vestingVault, deployer
                )
            )
        );
        vestingVault.setLauncher(factory, true);
        console.log("VestingVault          :", address(vestingVault));
        hook = address(gotonHook);
        address guardian = vm.envOr("EMERGENCY_GUARDIAN", address(0));
        if (hookAdmin == deployer) {
            gotonHook.setFactory(factory);
            if (guardian != address(0)) gotonHook.setGuardian(guardian);
        } else {
            // Launches revert until the Safe wires the factory: fail closed.
            console.log("Safe must call hook.setFactory(factory)  :", hook, factory);
            if (guardian != address(0)) console.log("Safe must call hook.setGuardian(guardian):", hook, guardian);
        }
        router = address(new GotonV4Router(poolManager, usdc, 1e12));
        GotonV4Buyback buyback = new GotonV4Buyback(poolManager, gotonHook);
        LaunchpadV2FactoryArc(factory).setRecipients(feeRecipient, address(buyback), feeRecipient);
        // DR-01: optional incident-response guardian that can pause launches (unpause stays owner-only).
        if (guardian != address(0)) LaunchpadV2FactoryArc(factory).setGuardian(guardian);
        _setProtocolFee(LaunchpadV2FactoryArc(factory));
        // Two-step: the Safe completes each handover with acceptOwnership().
        address ownerSafe = vm.envOr("OWNER_SAFE", address(0));
        if (ownerSafe != address(0)) {
            LaunchpadV2FactoryArc(factory).transferOwnership(ownerSafe);
            buyback.transferOwnership(ownerSafe);
            vestingVault.transferOwnership(ownerSafe);
        }
    }

    /// @dev Launch economics from the env; the factory enforces every cap (protocol cut 30%,
    ///      launch fee 10 USDC). Like Ink, a flat launch fee replaces the mandatory prebuy.
    function _setProtocolFee(LaunchpadV2FactoryArc f) internal {
        uint16 protocolFeeBps = uint16(vm.envOr("ARC_PROTOCOL_FEE_BPS", uint256(2_000)));
        uint256 minPrebuy = vm.envOr("ARC_MIN_PREBUY_USDC6", uint256(0));
        if (protocolFeeBps != f.protocolFeeBps() || minPrebuy != f.minPrebuy()) {
            f.setLaunchParams(f.initialTick(), f.bondTick(), minPrebuy, f.maxDevBuyBps(), protocolFeeBps);
        }
        uint256 launchFee = vm.envOr("ARC_LAUNCH_FEE_WEI", uint256(1 ether));
        if (launchFee != f.launchFee()) f.setLaunchFee(launchFee);
    }
}
