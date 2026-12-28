// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {LaunchpadV2FactoryInk} from "../../src/chains/ink/LaunchpadV2FactoryInk.sol";
import {GotonInPoolV4Factory} from "../../src/core/GotonInPoolV4Factory.sol";
import {GotonV4Hook} from "../../src/core/GotonV4Hook.sol";
import {GotonFeeSplitter, GotonFeeSplitterDeployer} from "../../src/core/GotonFeeSplitter.sol";
import {GotonV4Router} from "../../src/core/GotonV4Router.sol";
import {LaunchpadToken} from "../../src/core/LaunchpadToken.sol";
import {VestingVault} from "../../src/core/VestingVault.sol";
import {IVestingVault as ICoreVestingVault} from "../../src/interfaces/core/IVestingVault.sol";
import {PoolKey} from "../../src/interfaces/IUniswapV4.sol";
import {IPoolManagerV4} from "../../src/interfaces/external/IUniswapV4Core.sol";
import {V4Lib} from "../../src/libraries/v4/V4Lib.sol";

/**
 * Fork tests against Ink mainnet's Uniswap v4 PoolManager. Pools pair the token with native
 * ETH (currency0 = address(0)); trader swaps go through GotonV4Router with msg.value.
 * Run with: INK_RPC_URL=https://rpc-gel.inkonchain.com forge test --match-path test/ink/*
 */
contract InkV4LaunchForkTest is Test {
    IPoolManagerV4 constant PM = IPoolManagerV4(0x360E68faCcca8cA495c1B759Fd9EEe466db9FB32);
    address constant HOOK_ADDRESS = 0xC0fFEE00000000000000000000000000000020cc;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;
    /// @dev The launch fee DeployInk sets: Ink charges it instead of a mandatory prebuy.
    uint256 constant LAUNCH_FEE = 0.0005 ether;

    LaunchpadV2FactoryInk factory;
    GotonV4Hook hook;
    GotonV4Router router;
    VestingVault vestingVault;
    address payable treasury = payable(makeAddr("treasury"));
    address buyback = makeAddr("buyback");
    address liquidityVault = makeAddr("liquidityVault");
    address creator = makeAddr("creator");
    address trader = makeAddr("trader");

    function setUp() public {
        string memory rpc = vm.envOr("INK_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);

        deployCodeTo("GotonV4Hook.sol:GotonV4Hook", abi.encode(PM, address(this)), HOOK_ADDRESS);
        hook = GotonV4Hook(HOOK_ADDRESS);
        vestingVault = new VestingVault(address(this));
        factory =
            new LaunchpadV2FactoryInk(PM, hook, new GotonFeeSplitterDeployer(), treasury, vestingVault, address(this));
        vestingVault.setLauncher(address(factory), true);
        hook.setFactory(address(factory));
        factory.setRecipients(treasury, buyback, liquidityVault);
        factory.setLaunchFee(LAUNCH_FEE);
        router = new GotonV4Router(PM, address(0), 0);

        vm.deal(creator, 1_000 ether);
        vm.deal(trader, 1_000 ether);
    }

    // ---------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------

    function _meta() internal pure returns (GotonInPoolV4Factory.TokenMetadata memory) {
        return GotonInPoolV4Factory.TokenMetadata("Proto Ink", "PINK", "ipfs://logo", "desc", "", "", "");
    }

    /// @dev 1%/1% tax, remainder 80% holders / 10% burn / 10% liquidity.
    function _tax() internal pure returns (GotonInPoolV4Factory.TaxConfig memory) {
        return GotonInPoolV4Factory.TaxConfig(100, 100, 8_000, 1_000, 0, 1_000);
    }

    function _launch(uint256 prebuyWei) internal returns (address token, bytes32 poolId) {
        vm.prank(creator);
        (token, poolId) = factory.launchToken{value: LAUNCH_FEE + prebuyWei}(_meta(), _tax(), 0);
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

    function _buy(address token, uint256 eth) internal returns (uint256 out) {
        PoolKey memory key = factory.poolKeyOf(token);
        vm.prank(trader);
        out = router.swapExactIn{value: eth}(key, true, eth, 0, trader, block.timestamp);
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

    function test_LaunchCreatesNativeEthPoolAndPrebuys() public {
        (address token, bytes32 poolId) = _launch(0.003 ether);
        LaunchpadToken t = LaunchpadToken(token);

        PoolKey memory key = factory.poolKeyOf(token);
        assertEq(key.currency0, address(0), "native ETH is currency0");
        assertEq(key.currency1, token);

        (uint160 sqrtP, int24 tick) = V4Lib.getSlot0(PM, poolId);
        assertGt(sqrtP, 0, "pool initialized");
        assertLt(tick, 202_000, "prebuy moved price up from the opening tick");
        assertGt(tick, 201_900);

        // 0.003 ETH at ~1.689 ETH FDV, less 1% tax and 1% LP fee: ~1.74M tokens.
        uint256 creatorTokens = t.balanceOf(creator);
        assertGt(creatorTokens, 1_700_000 ether);
        assertLt(creatorTokens, 1_760_000 ether);
        assertEq(t.balanceOf(address(factory)), 0, "factory keeps nothing");
        assertEq(address(factory).balance, 0, "factory keeps no ETH");
        assertEq(t.balanceOf(address(PM)) + creatorTokens + t.balanceOf(DEAD), t.totalSupply());

        // 1% buy tax = 0.00003 ETH, of which 30% is the protocol cut, released in native ETH.
        GotonFeeSplitter splitter = _splitter(token);
        assertEq(splitter.protocolAccrued(), 0.000009 ether, "protocol cut booked");
        uint256 treasuryBefore = treasury.balance;
        splitter.releaseProtocolFees();
        assertEq(treasury.balance - treasuryBefore, 0.000009 ether, "protocol cut paid in ETH");
    }

    function test_LaunchWithoutPrebuyPaysOnlyTheFee() public {
        assertEq(factory.minPrebuy(), 0, "the prebuy is optional on Ink");
        uint256 treasuryBefore = treasury.balance;
        (address token, bytes32 poolId) = _launch(0);
        LaunchpadToken t = LaunchpadToken(token);

        assertEq(treasury.balance - treasuryBefore, LAUNCH_FEE, "launch fee paid to the protocol");
        assertEq(t.balanceOf(creator), 0, "no prebuy, no creator tokens");
        (, int24 tick) = V4Lib.getSlot0(PM, poolId);
        assertEq(tick, 202_000, "price stays at the opening tick");
        assertEq(t.balanceOf(address(factory)), 0, "factory keeps nothing");
        assertEq(address(factory).balance, 0, "factory keeps no ETH");
        assertEq(t.balanceOf(address(PM)) + t.balanceOf(DEAD), t.totalSupply());

        // The pool trades normally from the first buy.
        vm.warp(block.timestamp + 10);
        assertGt(_buy(token, 0.01 ether), 0);
    }

    function test_RevertWhen_LaunchFeeNotPaid() public {
        vm.prank(creator);
        vm.expectRevert(GotonInPoolV4Factory.InvalidFee.selector);
        factory.launchToken{value: LAUNCH_FEE - 1}(_meta(), _tax(), 0);
    }

    function test_RevertWhen_VestingLaunchWithoutPrebuy() public {
        // Nothing to vest: the vault refuses an empty schedule, so the whole launch reverts.
        vm.prank(creator);
        vm.expectRevert(ICoreVestingVault.ZeroAmount.selector);
        factory.launchTokenWithVesting{value: LAUNCH_FEE}(_meta(), _tax(), 0, 7 days, 30 days);
    }

    function test_RevertWhen_DevBuyAboveFivePercent() public {
        vm.prank(creator);
        vm.expectRevert(GotonInPoolV4Factory.DevBuyTooLarge.selector);
        factory.launchToken{value: LAUNCH_FEE + 0.2 ether}(_meta(), _tax(), 0);
    }

    // ---------------------------------------------------------------------------
    // Trading
    // ---------------------------------------------------------------------------

    function test_BuyAndSellWithNativeEth() public {
        (address token,) = _launch(0.003 ether);
        vm.warp(block.timestamp + 10);

        uint256 bought = _buy(token, 0.1 ether);
        assertGt(bought, 0);
        assertEq(LaunchpadToken(token).balanceOf(trader), bought);

        uint256 ethBefore = trader.balance;
        uint256 received = _sell(token, bought);
        assertEq(trader.balance - ethBefore, received, "sell pays native ETH");
        // A round trip loses the 1% LP fee and the 1% tax on each side.
        assertLt(received, 0.097 ether);
        assertGt(received, 0.095 ether);
    }

    function test_GraduatesInPlaceAroundThirtyEthFdv() public {
        (address token, bytes32 poolId) = _launch(0.003 ether);
        vm.warp(block.timestamp + 10);
        _buy(token, 3.37 ether);
        assertTrue(hook.bonded(poolId), "below bond tick");
        _buy(token, 3.37 ether);
        assertFalse(hook.bonded(poolId), "crossed bond tick 173000");
        (, int24 tick) = V4Lib.getSlot0(PM, poolId);
        assertLe(tick, 173_000);

        // Trading continues in the same pool after graduation.
        assertGt(_sell(token, LaunchpadToken(token).balanceOf(trader) / 10), 0);
    }

    function test_CollectFeesDistributesEthAndBurnsTokens() public {
        (address token,) = _launch(0.003 ether);
        vm.warp(block.timestamp + 10);
        uint256 bought = _buy(token, 0.5 ether);
        _sell(token, bought / 2);

        GotonFeeSplitter splitter = _splitter(token);
        uint256 splitterBefore = address(splitter).balance;
        uint256 burnedBefore = LaunchpadToken(token).balanceOf(DEAD);
        (uint256 quoteFees, uint256 tokenFees) = factory.collectFees(token);
        assertGt(quoteFees, 0.0045 ether, "~1% LP fee on the buy");
        assertGt(tokenFees, 0, "LP fee on the sell");
        assertEq(LaunchpadToken(token).balanceOf(DEAD) - burnedBefore, tokenFees);
        assertGe(address(splitter).balance - splitterBefore, quoteFees - splitter.protocolAccrued());
    }
}
