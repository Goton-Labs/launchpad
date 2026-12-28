// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {LaunchpadV2FactoryElysium} from "../../src/chains/elysium/LaunchpadV2FactoryElysium.sol";
import {GotonInPoolV4Factory} from "../../src/core/GotonInPoolV4Factory.sol";
import {GotonV4Hook} from "../../src/core/GotonV4Hook.sol";
import {GotonFeeSplitter, GotonFeeSplitterDeployer} from "../../src/core/GotonFeeSplitter.sol";
import {GotonV4Router} from "../../src/core/GotonV4Router.sol";
import {LaunchpadToken} from "../../src/core/LaunchpadToken.sol";
import {VestingVault} from "../../src/core/VestingVault.sol";
import {PoolKey} from "../../src/interfaces/IUniswapV4.sol";
import {IPoolManagerV4} from "../../src/interfaces/external/IUniswapV4Core.sol";
import {V4Lib} from "../../src/libraries/v4/V4Lib.sol";

/**
 * Fork tests against Elysium mainnet's Uniswap v4 PoolManager. Pools pair the token with native
 * HYPE (currency0 = address(0)); trader swaps go through GotonV4Router with msg.value.
 * Run with: ELYSIUM_RPC_URL=https://rpc.elysium.kinetiq.xyz forge test --match-path test/elysium/*
 */
contract ElysiumV4LaunchForkTest is Test {
    IPoolManagerV4 constant PM = IPoolManagerV4(0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1);
    address constant HOOK_ADDRESS = 0xC0fFEE00000000000000000000000000000020cc;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    LaunchpadV2FactoryElysium factory;
    GotonV4Hook hook;
    GotonV4Router router;
    VestingVault vestingVault;
    address payable treasury = payable(makeAddr("treasury"));
    address buyback = makeAddr("buyback");
    address liquidityVault = makeAddr("liquidityVault");
    address creator = makeAddr("creator");
    address trader = makeAddr("trader");

    function setUp() public {
        string memory rpc = vm.envOr("ELYSIUM_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);

        deployCodeTo("GotonV4Hook.sol:GotonV4Hook", abi.encode(PM, address(this)), HOOK_ADDRESS);
        hook = GotonV4Hook(HOOK_ADDRESS);
        vestingVault = new VestingVault(address(this));
        factory = new LaunchpadV2FactoryElysium(
            PM, hook, new GotonFeeSplitterDeployer(), treasury, vestingVault, address(this)
        );
        vestingVault.setLauncher(address(factory), true);
        hook.setFactory(address(factory));
        factory.setRecipients(treasury, buyback, liquidityVault);
        router = new GotonV4Router(PM, address(0), 0);

        vm.deal(creator, 1_000 ether);
        vm.deal(trader, 1_000 ether);
    }

    // ---------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------

    function _meta() internal pure returns (GotonInPoolV4Factory.TokenMetadata memory) {
        return GotonInPoolV4Factory.TokenMetadata("Proto Elysium", "PELY", "ipfs://logo", "desc", "", "", "");
    }

    /// @dev 1%/1% tax, remainder 80% holders / 10% burn / 10% liquidity.
    function _tax() internal pure returns (GotonInPoolV4Factory.TaxConfig memory) {
        return GotonInPoolV4Factory.TaxConfig(100, 100, 8_000, 1_000, 0, 1_000);
    }

    function _launch(uint256 prebuyWei) internal returns (address token, bytes32 poolId) {
        vm.prank(creator);
        (token, poolId) = factory.launchToken{value: prebuyWei}(_meta(), _tax(), 0);
        hook.flushTaxes(poolId);
    }

    function _flush(address token) internal {
        (,, bytes32 poolId,,) = factory.launches(token);
        hook.flushTaxes(poolId);
    }

    function _splitter(address token) internal view returns (GotonFeeSplitter) {
        (, address splitter,,,) = factory.launches(token);
        return GotonFeeSplitter(payable(splitter));
    }

    function _buy(address token, uint256 hype) internal returns (uint256 out) {
        PoolKey memory key = factory.poolKeyOf(token);
        vm.prank(trader);
        out = router.swapExactIn{value: hype}(key, true, hype, 0, trader, block.timestamp);
        _flush(token);
    }

    function _sell(address token, uint256 amount) internal returns (uint256 out) {
        PoolKey memory key = factory.poolKeyOf(token);
        vm.startPrank(trader);
        LaunchpadToken(token).approve(address(router), amount);
        out = router.swapExactIn(key, false, amount, 0, trader, block.timestamp);
        vm.stopPrank();
        _flush(token);
    }

    // ---------------------------------------------------------------------------
    // Launch
    // ---------------------------------------------------------------------------

    function test_LaunchCreatesNativeHypePoolAndPrebuys() public {
        (address token, bytes32 poolId) = _launch(0.05 ether);
        LaunchpadToken t = LaunchpadToken(token);

        PoolKey memory key = factory.poolKeyOf(token);
        assertEq(key.currency0, address(0), "native HYPE is currency0");
        assertEq(key.currency1, token);

        (uint160 sqrtP, int24 tick) = V4Lib.getSlot0(PM, poolId);
        assertGt(sqrtP, 0, "pool initialized");
        assertLt(tick, 173_200, "prebuy moved price up from the opening tick");
        assertGt(tick, 173_100);

        // 0.05 HYPE at ~30.09 HYPE FDV, less 1% tax and 1% LP fee: ~1.63M tokens.
        uint256 creatorTokens = t.balanceOf(creator);
        assertGt(creatorTokens, 1_600_000 ether);
        assertLt(creatorTokens, 1_650_000 ether);
        assertEq(t.balanceOf(address(factory)), 0, "factory keeps nothing");
        assertEq(address(factory).balance, 0, "factory keeps no HYPE");
        assertEq(t.balanceOf(address(PM)) + creatorTokens + t.balanceOf(DEAD), t.totalSupply());

        // 1% buy tax = 0.0005 HYPE, of which 30% is the protocol cut, released in native HYPE.
        GotonFeeSplitter splitter = _splitter(token);
        assertEq(splitter.protocolAccrued(), 0.00015 ether, "protocol cut booked");
        uint256 treasuryBefore = treasury.balance;
        splitter.releaseProtocolFees();
        assertEq(treasury.balance - treasuryBefore, 0.00015 ether, "protocol cut paid in HYPE");
    }

    function test_RevertWhen_PrebuyBelowMinimum() public {
        vm.prank(creator);
        vm.expectRevert(GotonInPoolV4Factory.InvalidPrebuy.selector);
        factory.launchToken{value: 0.04 ether}(_meta(), _tax(), 0);
    }

    function test_RevertWhen_DevBuyAboveFivePercent() public {
        vm.prank(creator);
        vm.expectRevert(GotonInPoolV4Factory.DevBuyTooLarge.selector);
        factory.launchToken{value: 3 ether}(_meta(), _tax(), 0);
    }

    // ---------------------------------------------------------------------------
    // Trading
    // ---------------------------------------------------------------------------

    function test_BuyAndSellWithNativeHype() public {
        (address token,) = _launch(0.05 ether);
        vm.warp(block.timestamp + 10);

        uint256 bought = _buy(token, 1 ether);
        assertGt(bought, 0);
        assertEq(LaunchpadToken(token).balanceOf(trader), bought);

        uint256 hypeBefore = trader.balance;
        uint256 received = _sell(token, bought);
        assertEq(trader.balance - hypeBefore, received, "sell pays native HYPE");
        // A round trip loses the 1% LP fee and the 1% tax on each side.
        assertLt(received, 0.97 ether);
        assertGt(received, 0.95 ether);
    }

    function test_GraduatesInPlaceAroundFiveHundredFortySixHypeFdv() public {
        (address token, bytes32 poolId) = _launch(0.05 ether);
        vm.warp(block.timestamp + 10);
        _buy(token, 60 ether);
        assertTrue(hook.bonded(poolId), "below bond tick");
        _buy(token, 60 ether);
        assertFalse(hook.bonded(poolId), "crossed bond tick 144200");
        (, int24 tick) = V4Lib.getSlot0(PM, poolId);
        assertLe(tick, 144_200);

        // Trading continues in the same pool after graduation.
        assertGt(_sell(token, LaunchpadToken(token).balanceOf(trader) / 10), 0);
    }

    function test_CollectFeesDistributesHypeAndBurnsTokens() public {
        (address token,) = _launch(0.05 ether);
        vm.warp(block.timestamp + 10);
        uint256 bought = _buy(token, 10 ether);
        _sell(token, bought / 2);

        GotonFeeSplitter splitter = _splitter(token);
        uint256 splitterBefore = address(splitter).balance;
        uint256 burnedBefore = LaunchpadToken(token).balanceOf(DEAD);
        (uint256 quoteFees, uint256 tokenFees) = factory.collectFees(token);
        assertGt(quoteFees, 0.09 ether, "~1% LP fee on the buy");
        assertGt(tokenFees, 0, "LP fee on the sell");
        assertEq(LaunchpadToken(token).balanceOf(DEAD) - burnedBefore, tokenFees);
        assertGe(address(splitter).balance - splitterBefore, quoteFees - splitter.protocolAccrued());
    }
}
