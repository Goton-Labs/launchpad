// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GotonV4Hook} from "../../src/core/GotonV4Hook.sol";
import {GotonV4Graduator} from "../../src/core/GotonV4Graduator.sol";
import {GotonFeeSplitter, GotonFeeSplitterDeployer} from "../../src/core/GotonFeeSplitter.sol";
import {PoolKey, PoolIdLibrary} from "../../src/interfaces/IUniswapV4.sol";
import {IPoolManagerV4} from "../../src/interfaces/external/IUniswapV4Core.sol";
import {TickMath} from "../../src/libraries/v4/TickMath.sol";
import {InvariantToken, V4SettlingPoolManager} from "./V4SettlingPoolManager.sol";

/// @dev Graduates tokens at random prices and sizes, accrues and collects LP fees, moves the
///      price, and tries to reach the graduator's liquidity from outside.
contract GraduatorHandler is Test {
    using PoolIdLibrary for PoolKey;

    address private constant DEAD = 0x000000000000000000000000000000000000dEaD;
    int24 private constant TICK_RANGE = 200_000;

    GotonV4Graduator public immutable graduator;
    V4SettlingPoolManager public immutable pm;

    InvariantToken[] public tokens;
    mapping(bytes32 => address) public tokenOfPosition;
    mapping(bytes32 => int256) public lastLiquidity;

    bool public liquidityDecreased;
    bool public outsiderReachedLiquidity;
    mapping(address => uint256) public tokenFeesCollected;
    uint256 public ethFeesCollected;

    constructor(GotonV4Graduator _graduator, V4SettlingPoolManager _pm) {
        graduator = _graduator;
        pm = _pm;
    }

    function tokenCount() external view returns (uint256) {
        return tokens.length;
    }

    function graduate(int24 tick, uint256 eth, uint256 supply, uint16 buyTax, uint16 sellTax) external {
        if (tokens.length >= 8) return;
        tick = int24(bound(int256(tick), -int256(TICK_RANGE), int256(TICK_RANGE)));
        eth = bound(eth, 0.01 ether, 50 ether);
        supply = bound(supply, 1e18, 1e27);
        InvariantToken token = new InvariantToken(uint16(bound(buyTax, 0, 1_000)), uint16(bound(sellTax, 0, 1_000)));
        token.mint(address(graduator), supply);
        vm.deal(address(graduator), eth);

        uint256 before = pm.positionCount();
        graduator.graduate(address(token), makeAddr("creator"), makeAddr("curve"), TickMath.getSqrtPriceAtTick(tick));
        for (uint256 i = before; i < pm.positionCount(); i++) {
            tokenOfPosition[pm.positionKeys(i)] = address(token);
        }
        tokens.push(token);
        _checkpoint();
    }

    function graduateAgain(uint256 index) external {
        if (tokens.length == 0) return;
        InvariantToken token = tokens[index % tokens.length];
        try graduator.graduate(address(token), address(this), address(this), TickMath.getSqrtPriceAtTick(0)) {
            outsiderReachedLiquidity = true;
        } catch {}
        _checkpoint();
    }

    function accrueFees(uint256 index, uint256 eth, uint256 amount) external {
        uint256 count = pm.positionCount();
        if (count == 0) return;
        bytes32 key = pm.positionKeys(index % count);
        eth = bound(eth, 0, 5 ether);
        amount = bound(amount, 0, 1e24);
        vm.deal(address(pm), address(pm).balance + eth);
        InvariantToken(tokenOfPosition[key]).mint(address(pm), amount);
        pm.accrueFees(key, eth, amount);
    }

    function collectFees(uint256 index) external {
        if (tokens.length == 0) return;
        InvariantToken token = tokens[index % tokens.length];
        (uint256 eth, uint256 amount) = graduator.collectFees(address(token));
        ethFeesCollected += eth;
        tokenFeesCollected[address(token)] += amount;
        _checkpoint();
    }

    function movePrice(uint256 index, int24 tick) external {
        if (tokens.length == 0) return;
        tick = int24(bound(int256(tick), -int256(TICK_RANGE), int256(TICK_RANGE)));
        pm.setTick(graduator.poolKeyOf(address(tokens[index % tokens.length])).toId(), tick);
    }

    /// Calls the PoolManager callback directly, as anyone could, with both actions.
    function callbackFromOutside(uint256 index, bool graduateAction) external {
        if (tokens.length == 0) return;
        address token = address(tokens[index % tokens.length]);
        bytes memory payload = graduateAction
            ? abi.encode(uint8(0), abi.encode(graduator.poolKeyOf(token)))
            : abi.encode(uint8(1), abi.encode(token));
        try graduator.unlockCallback(payload) {
            outsiderReachedLiquidity = true;
        } catch {}
        _checkpoint();
    }

    function _checkpoint() private {
        uint256 count = pm.positionCount();
        for (uint256 i = 0; i < count; i++) {
            bytes32 key = pm.positionKeys(i);
            int256 current = pm.positionLiquidity(key);
            if (current < lastLiquidity[key]) liquidityDecreased = true;
            lastLiquidity[key] = current;
        }
    }
}

/// GT-06: liquidity the graduator adds is locked for good, and token fees only ever burn.
contract GotonV4GraduatorInvariantTest is Test {
    address constant HOOK_ADDRESS = 0xC0fFEE00000000000000000000000000000020cc;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    V4SettlingPoolManager pm;
    GotonV4Hook hook;
    GotonV4Graduator graduator;
    GraduatorHandler handler;

    function setUp() public {
        pm = new V4SettlingPoolManager();
        deployCodeTo("GotonV4Hook.sol:GotonV4Hook", abi.encode(address(pm), address(this)), HOOK_ADDRESS);
        hook = GotonV4Hook(HOOK_ADDRESS);
        graduator = new GotonV4Graduator(
            IPoolManagerV4(address(pm)),
            hook,
            new GotonFeeSplitterDeployer(),
            payable(makeAddr("treasury")),
            GotonFeeSplitter.Split({
                protocolBps: 3_000, holdersBps: 5_000, burnBps: 0, creatorBps: 5_000, liquidityBps: 0
            })
        );
        hook.setFactory(address(graduator));
        handler = new GraduatorHandler(graduator, pm);
        graduator.setLauncher(address(handler));
        targetContract(address(handler));
    }

    /// No call ever removes liquidity: no negative change reached the PoolManager, and no
    /// position the graduator owns is smaller than it was after any earlier call.
    function invariant_LockedLiquidityNeverDecreases() public view {
        assertEq(pm.negativeLiquidityChanges(), 0, "liquidity removed");
        assertFalse(handler.liquidityDecreased(), "position shrank");
    }

    /// Only the launcher graduates, once per token, and only the PoolManager drives the callback.
    function invariant_OnlyThePoolManagerReachesLiquidity() public view {
        assertFalse(handler.outsiderReachedLiquidity());
    }

    /// Token-side LP fees go to 0xdEaD and nowhere else; the graduator keeps no tokens or ETH.
    function invariant_TokenFeesOnlyBurn() public view {
        for (uint256 i = 0; i < handler.tokenCount(); i++) {
            address token = address(handler.tokens(i));
            assertEq(pm.takenElsewhere(token), 0, "token fees left to a non-burn address");
            assertEq(pm.takenToBurn(token), handler.tokenFeesCollected(token), "burn total");
            assertEq(InvariantToken(token).balanceOf(address(graduator)), 0, "graduator kept tokens");
        }
        assertEq(address(graduator).balance, 0, "graduator kept ETH");
    }
}
