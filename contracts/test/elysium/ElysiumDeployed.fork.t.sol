// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {LaunchpadV2FactoryElysium} from "../../src/chains/elysium/LaunchpadV2FactoryElysium.sol";
import {GotonInPoolV4Factory} from "../../src/core/GotonInPoolV4Factory.sol";
import {GotonV4Hook} from "../../src/core/GotonV4Hook.sol";
import {GotonV4Router} from "../../src/core/GotonV4Router.sol";
import {LaunchpadToken} from "../../src/core/LaunchpadToken.sol";
import {VestingVault} from "../../src/core/VestingVault.sol";
import {PoolKey} from "../../src/interfaces/IUniswapV4.sol";
import {IPoolManagerV4} from "../../src/interfaces/external/IUniswapV4Core.sol";
import {V4Lib} from "../../src/libraries/v4/V4Lib.sol";

/**
 * Exercises Goton's live Elysium mainnet deployment on a fork: the deployed factory, hook and
 * router, not fresh copies. Skipped unless ELYSIUM_RPC_URL is set.
 *
 * Run with: ELYSIUM_RPC_URL=https://rpc.elysium.kinetiq.xyz forge test --match-path test/elysium/*
 */
contract ElysiumDeployedForkTest is Test {
    IPoolManagerV4 constant PM = IPoolManagerV4(0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1);
    LaunchpadV2FactoryElysium constant FACTORY = LaunchpadV2FactoryElysium(0xf08b4B11568d4ca962e8C71A1B28d6051b405E51);
    GotonV4Hook constant HOOK = GotonV4Hook(0x0bEEbD2FF17C13943cB33a0249F7ae357786e0Cc);
    GotonV4Router constant ROUTER = GotonV4Router(payable(0xdB96B5d3AEcC96643D2b95BeC4ebce6ab6ca54ff));
    address constant BUYBACK = 0x9b37b4B247036797A9f58b2cdC22dC9CeD0005e7;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    address creator = makeAddr("creator");
    address trader = makeAddr("trader");

    function setUp() public {
        string memory rpc = vm.envOr("ELYSIUM_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);
        vm.deal(creator, 1_000 ether);
        vm.deal(trader, 1_000 ether);
    }

    function _meta() internal pure returns (GotonInPoolV4Factory.TokenMetadata memory) {
        return GotonInPoolV4Factory.TokenMetadata("Audit Elysium", "AELY", "ipfs://logo", "desc", "", "", "");
    }

    function _tax() internal pure returns (GotonInPoolV4Factory.TaxConfig memory) {
        return GotonInPoolV4Factory.TaxConfig(100, 100, 8_000, 1_000, 0, 1_000);
    }

    function _launch() internal returns (address token, bytes32 poolId) {
        uint256 value = FACTORY.launchFee() + 0.05 ether;
        vm.prank(creator);
        (token, poolId) = FACTORY.launchToken{value: value}(_meta(), _tax(), 0);
    }

    function _buy(address token, uint256 hype) internal returns (uint256 out) {
        PoolKey memory key = FACTORY.poolKeyOf(token);
        vm.prank(trader);
        out = ROUTER.swapExactIn{value: hype}(key, true, hype, 0, trader, block.timestamp);
    }

    function _sell(address token, uint256 amount) internal returns (uint256 out) {
        PoolKey memory key = FACTORY.poolKeyOf(token);
        vm.startPrank(trader);
        LaunchpadToken(token).approve(address(ROUTER), amount);
        out = ROUTER.swapExactIn(key, false, amount, 0, trader, block.timestamp);
        vm.stopPrank();
    }

    function test_DeploymentIsWired() public view {
        assertEq(address(FACTORY.poolManager()), address(PM));
        assertEq(address(FACTORY.hook()), address(HOOK));
        assertEq(HOOK.factory(), address(FACTORY));
        assertEq(address(HOOK.poolManager()), address(PM));
        assertEq(FACTORY.quoteAsset(), address(0), "native HYPE quote");
        assertEq(FACTORY.nativeScale(), 1);
        assertEq(FACTORY.initialTick(), 173_200);
        assertEq(FACTORY.bondTick(), 144_200);
        assertEq(FACTORY.minPrebuy(), 0.05 ether);
        assertEq(FACTORY.buybackVault(), BUYBACK);
        assertTrue(VestingVault(address(FACTORY.vestingVault())).isLauncher(address(FACTORY)));
    }

    function test_LaunchTradeGraduateAndCollectOnLiveContracts() public {
        (address token, bytes32 poolId) = _launch();
        assertGt(LaunchpadToken(token).balanceOf(creator), 0, "creator prebuy");
        assertEq(LaunchpadToken(token).balanceOf(address(FACTORY)), 0, "no supply left in the factory");

        vm.warp(block.timestamp + 10);
        uint256 bought = _buy(token, 1 ether);
        assertGt(bought, 0);
        uint256 received = _sell(token, bought);
        assertGt(received, 0.95 ether);
        assertLt(received, 0.97 ether);

        _buy(token, 120 ether);
        assertFalse(HOOK.bonded(poolId), "graduates in place past bond tick 144200");

        (uint256 quoteFees,) = FACTORY.collectFees(token);
        assertGt(quoteFees, 0, "LP fees in HYPE");
        assertEq(address(FACTORY).balance, 0, "factory keeps no HYPE");
    }

    function test_LaunchWithVestingOnLiveContracts() public {
        uint256 value = FACTORY.launchFee() + 0.05 ether;
        vm.prank(creator);
        (address token,) = FACTORY.launchTokenWithVesting{value: value}(_meta(), _tax(), 0, 0, 30 days);
        address vault = address(FACTORY.vestingVault());
        assertEq(LaunchpadToken(token).balanceOf(creator), 0);
        assertGt(LaunchpadToken(token).balanceOf(vault), 0, "prebuy locked in the vault");
    }
}
