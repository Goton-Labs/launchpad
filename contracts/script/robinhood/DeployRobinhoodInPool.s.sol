// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {LaunchpadV2FactoryRobinhood} from "../../src/chains/robinhood/LaunchpadV2FactoryRobinhood.sol";
import {GotonV4Hook} from "../../src/core/GotonV4Hook.sol";
import {GotonFeeSplitterDeployer} from "../../src/core/GotonFeeSplitter.sol";
import {GotonV4Router} from "../../src/core/GotonV4Router.sol";
import {GotonV4Buyback} from "../../src/core/GotonV4Buyback.sol";
import {VestingVault} from "../../src/core/VestingVault.sol";
import {HookMiner} from "../lib/HookMiner.sol";
import {SameAddress} from "../lib/SameAddress.sol";
import {IPoolManagerV4} from "../../src/interfaces/external/IUniswapV4Core.sol";

/**
 * @title DeployRobinhoodInPool
 * @notice Deploys Goton's in-pool Uniswap v4 launch stack on Robinhood Chain (Chain ID: 4663), replacing the bonding curve for new launches (ADR 006), with pools
 *         quoted in native ETH:
 *           1. GotonV4Hook via CREATE2 at an address whose low bits equal its permission
 *              flags (0x20CC), mined in this script.
 *           2. VestingVault, GotonFeeSplitterDeployer + LaunchpadV2FactoryRobinhood (open tick 202000,
 *              bond tick 173000), then the launch economics from the env below.
 *           3. hook.setFactory(factory), sent by the hook admin: the deployer, or with OWNER_SAFE
 *              set, the Safe (the script then prints the calls for the Safe to make).
 *           4. GotonV4Router (native ETH msg.value for buys).
 *           5. GotonV4Buyback, set as the factory's buyback vault.
 *
 * Usage:
 *   forge script contracts/script/robinhood/DeployRobinhoodInPool.s.sol \
 *     --rpc-url https://rpc.mainnet.chain.robinhood.com \
 *     --broadcast \
 *     --private-key $PRIVATE_KEY
 *
 * Env vars (optional overrides):
 *   PRIVATE_KEY / MNEMONIC     - deployer key
 *   PROTOCOL_FEE_RECIPIENT     - treasury (also default buyback & liquidity vault)
 *   RH_POOL_MANAGER_V4        - Uniswap v4 PoolManager (required off mainnet)
 *   RH_PROTOCOL_FEE_BPS       - protocol cut of each tax payment (default 2000 = 20%, max 3000)
 *   RH_LAUNCH_FEE_WEI         - flat ETH fee per launch, in wei (default 0.0005 ETH, max 0.01 ETH);
 *                                charged instead of a mandatory prebuy
 *   RH_MIN_PREBUY_WEI         - smallest creator prebuy, in wei (default 0: the prebuy is optional)
 *   RH_MAX_DEV_BUY_BPS        - largest creator prebuy as a share of supply (default 500 = 5%,
 *                                max 1000)
 *   EMERGENCY_GUARDIAN         - optional address that can pause launches and swaps
 *   OWNER_SAFE                 - Safe multisig that takes ownership and is the hook admin, whose
 *                                address is immutable (required on mainnet unless
 *                                ALLOW_EOA_OWNER=true); also the default fee recipient
 */
contract DeployRobinhoodInPool is Script {
    uint256 private constant RH_MAINNET = 4663;
    /// @dev Uniswap v4 PoolManager on Robinhood Chain mainnet.
    address private constant MAINNET_POOL_MANAGER = 0x8366a39CC670B4001A1121B8F6A443A643e40951;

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
        if (ownerSafe.code.length == 0 && block.chainid == RH_MAINNET && !vm.envOr("ALLOW_EOA_OWNER", false)) {
            revert("Set OWNER_SAFE to a Safe multisig contract for mainnet, or ALLOW_EOA_OWNER=true");
        }
        // No hardcoded fallback: a forgotten env var must stop the deploy, not route fees to an old wallet.
        address payable feeRecipient = payable(vm.envOr("PROTOCOL_FEE_RECIPIENT", ownerSafe));
        if (feeRecipient == address(0)) revert("Set PROTOCOL_FEE_RECIPIENT or OWNER_SAFE");
        // The mainnet PoolManager is not deployed on testnet: other chains must name theirs.
        IPoolManagerV4 poolManager = IPoolManagerV4(
            vm.envOr("RH_POOL_MANAGER_V4", block.chainid == RH_MAINNET ? MAINNET_POOL_MANAGER : address(0))
        );
        if (address(poolManager).code.length == 0) revert("Set RH_POOL_MANAGER_V4 (no PoolManager here)");

        // The hook admin (pause, guardian, setFactory) is immutable, so on mainnet it is the Safe.
        address hookAdmin = ownerSafe != address(0) ? ownerSafe : deployer;
        (bytes32 hookSalt,) = HookMiner.mine(poolManager, hookAdmin);

        console.log("=== ROBINHOOD CHAIN GOTON IN-POOL V4 DEPLOYER ===");
        console.log("Chain ID          :", block.chainid);
        console.log("Deployer          :", deployer);
        console.log("Fee Recipient     :", feeRecipient);
        console.log("PoolManager       :", address(poolManager));

        if (hasExplicitKey) {
            vm.startBroadcast(deployerPrivateKey);
        } else {
            vm.startBroadcast();
        }

        (factoryAddress, hookAddress, routerAddress) = _deploy(poolManager, feeRecipient, deployer, hookAdmin, hookSalt);

        vm.stopBroadcast();

        console.log("=== DEPLOYMENT COMPLETE ===");
        console.log("LaunchpadV2FactoryRobinhood     :", factoryAddress);
        console.log("GotonV4Hook               :", hookAddress);
        console.log("GotonV4Router             :", routerAddress);
        LaunchpadV2FactoryRobinhood factory = LaunchpadV2FactoryRobinhood(factoryAddress);
        console.log("Opening tick              :", uint256(int256(factory.initialTick())), "(~1.689 ETH FDV)");
        console.log("Bond tick                 :", uint256(int256(factory.bondTick())), "(~30.70 ETH FDV)");
        console.log("Min prebuy (ETH wei)      :", factory.minPrebuy());
        console.log("Max dev buy (bps)         :", factory.maxDevBuyBps());
        console.log("Protocol cut (bps)        :", factory.protocolFeeBps());
        console.log("Launch fee (ETH wei)      :", factory.launchFee());
    }

    function _deploy(
        IPoolManagerV4 poolManager,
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
                type(LaunchpadV2FactoryRobinhood).creationCode,
                abi.encode(poolManager, gotonHook, new GotonFeeSplitterDeployer(), feeRecipient, vestingVault, deployer)
            )
        );
        vestingVault.setLauncher(factory, true);
        console.log("VestingVault              :", address(vestingVault));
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
        router = address(new GotonV4Router(poolManager, address(0), 0));
        GotonV4Buyback buyback = new GotonV4Buyback(poolManager, gotonHook);
        LaunchpadV2FactoryRobinhood(factory).setRecipients(feeRecipient, address(buyback), feeRecipient);
        if (guardian != address(0)) LaunchpadV2FactoryRobinhood(factory).setGuardian(guardian);
        _setEconomics(LaunchpadV2FactoryRobinhood(factory));
        // Two-step: the Safe completes each handover with acceptOwnership().
        address ownerSafe = vm.envOr("OWNER_SAFE", address(0));
        if (ownerSafe != address(0)) {
            LaunchpadV2FactoryRobinhood(factory).transferOwnership(ownerSafe);
            buyback.transferOwnership(ownerSafe);
            vestingVault.transferOwnership(ownerSafe);
        }
    }

    /// @dev Launch economics from the env; the factory enforces every cap (dev buy 10%, protocol
    ///      cut 30%, launch fee 0.01 ETH), so an out-of-range value reverts the deploy.
    function _setEconomics(LaunchpadV2FactoryRobinhood f) internal {
        uint256 minPrebuy = vm.envOr("RH_MIN_PREBUY_WEI", f.minPrebuy());
        uint16 maxDevBuyBps = uint16(vm.envOr("RH_MAX_DEV_BUY_BPS", uint256(f.maxDevBuyBps())));
        uint16 protocolFeeBps = uint16(vm.envOr("RH_PROTOCOL_FEE_BPS", uint256(2_000)));
        if (minPrebuy != f.minPrebuy() || maxDevBuyBps != f.maxDevBuyBps() || protocolFeeBps != f.protocolFeeBps()) {
            f.setLaunchParams(f.initialTick(), f.bondTick(), minPrebuy, maxDevBuyBps, protocolFeeBps);
        }
        uint256 launchFee = vm.envOr("RH_LAUNCH_FEE_WEI", uint256(0.0005 ether));
        if (launchFee != f.launchFee()) f.setLaunchFee(launchFee);
    }
}
