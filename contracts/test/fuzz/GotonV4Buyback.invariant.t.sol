// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GotonV4Hook} from "../../src/core/GotonV4Hook.sol";
import {GotonV4Buyback} from "../../src/core/GotonV4Buyback.sol";
import {PoolKey, PoolIdLibrary} from "../../src/interfaces/IUniswapV4.sol";
import {IPoolManagerV4} from "../../src/interfaces/external/IUniswapV4Core.sol";
import {InvariantToken, V4SettlingPoolManager} from "./V4SettlingPoolManager.sol";

/// @dev The two hook views the buyback reads: the pool's config and its TWAP tick.
contract BuybackHookStub {
    address public token;
    address public splitter;
    int24 public twapTick;

    constructor(address _token, address _splitter) {
        token = _token;
        splitter = _splitter;
    }

    function setTwap(int24 tick) external {
        twapTick = tick;
    }

    function pools(bytes32)
        external
        view
        returns (address, address, address, uint16, uint16, int24, bool, bool, bool, uint64)
    {
        // Native quote is currency0, so buying the token is zeroForOne.
        return (token, address(0), splitter, 0, 0, int24(0), true, false, false, uint64(0));
    }

    function consultTick(bytes32) external view returns (int24, uint32) {
        return (twapTick, 1_800);
    }
}

/// @dev Stands in for a token's GotonFeeSplitter: releases its accrued burn share on request.
contract BuybackSourceStub {
    uint256 public accrued;

    function accrue() external payable {
        accrued += msg.value;
    }

    function releaseBuyback() external returns (uint256 amount) {
        amount = accrued;
        accrued = 0;
        if (amount > 0) {
            (bool ok,) = msg.sender.call{value: amount}("");
            require(ok, "release");
        }
    }
}

/// @dev Random burn-share deposits, keepers, spot and TWAP moves, partial fills and direct
///      callback attempts.
contract BuybackHandler is Test {
    using PoolIdLibrary for PoolKey;

    int24 private constant TICK_RANGE = 200_000;

    GotonV4Buyback public immutable buyback;
    V4SettlingPoolManager public immutable pm;
    BuybackHookStub public immutable hookStub;
    BuybackSourceStub public immutable source;
    InvariantToken public immutable token;
    PoolKey public key;

    uint256 public released;
    uint256 public spent;
    uint256 public burned;
    bool public outsiderSwapped;

    constructor(
        GotonV4Buyback _buyback,
        V4SettlingPoolManager _pm,
        BuybackHookStub _hookStub,
        BuybackSourceStub _source,
        InvariantToken _token,
        PoolKey memory _key
    ) {
        buyback = _buyback;
        pm = _pm;
        hookStub = _hookStub;
        source = _source;
        token = _token;
        key = _key;
    }

    function deposit(uint256 amount) external {
        amount = bound(amount, 1, 100 ether);
        vm.deal(address(this), amount);
        source.accrue{value: amount}();
        released += amount;
    }

    function moveSpot(int24 tick) external {
        tick = int24(bound(int256(tick), -int256(TICK_RANGE), int256(TICK_RANGE)));
        pm.setTick(key.toId(), tick);
    }

    function moveTwap(int24 tick) external {
        hookStub.setTwap(int24(bound(int256(tick), -int256(TICK_RANGE), int256(TICK_RANGE))));
    }

    function setFill(uint256 fillBps, uint256 rate) external {
        pm.setSwap(bound(fillBps, 0, 10_000), bound(rate, 0, 1_000_000));
    }

    function runBuyback(address keeper) external {
        uint256 pendingBefore = buyback.pending(address(token));
        uint256 accruedBefore = source.accrued();
        vm.prank(keeper);
        (uint256 s, uint256 b) = buyback.buyback(key);
        assertLe(s, pendingBefore + accruedBefore, "spent more than released");
        spent += s;
        burned += b;
    }

    function callbackFromOutside(uint256 amount) external {
        GotonV4Buyback.SwapRequest memory r = GotonV4Buyback.SwapRequest({
            key: key,
            zeroForOne: true,
            quote: address(0),
            token: address(token),
            amount: bound(amount, 1, 100 ether),
            sqrtPriceLimitX96: 0
        });
        try buyback.unlockCallback(abi.encode(r)) {
            outsiderSwapped = true;
        } catch {}
    }
}

/// GT-06: every token the buyback buys goes to 0xdEaD, and every unit of quote it receives is
///        either spent on that or still pending.
contract GotonV4BuybackInvariantTest is Test {
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    V4SettlingPoolManager pm;
    GotonV4Buyback buyback;
    InvariantToken token;
    BuybackHandler handler;

    function setUp() public {
        pm = new V4SettlingPoolManager();
        token = new InvariantToken(0, 0);
        token.mint(address(pm), 1e36);
        BuybackSourceStub source = new BuybackSourceStub();
        BuybackHookStub hookStub = new BuybackHookStub(address(token), address(source));
        buyback = new GotonV4Buyback(IPoolManagerV4(address(pm)), GotonV4Hook(address(hookStub)));

        PoolKey memory key = PoolKey({
            currency0: address(0), currency1: address(token), fee: 10_000, tickSpacing: 200, hooks: address(hookStub)
        });
        pm.setTick(PoolIdLibrary.toId(key), 0);
        handler = new BuybackHandler(buyback, pm, hookStub, source, token, key);
        targetContract(address(handler));
    }

    function invariant_BoughtTokensOnlyGoToTheBurnAddress() public view {
        assertEq(pm.takenElsewhere(address(token)), 0, "tokens taken to a non-burn address");
        assertEq(token.balanceOf(DEAD), handler.burned(), "burn total");
        assertEq(pm.takenToBurn(address(token)), handler.burned());
        assertEq(token.balanceOf(address(buyback)), 0, "buyback kept tokens");
    }

    function invariant_QuoteIsSpentOrPending() public view {
        uint256 pending = buyback.pending(address(token));
        assertEq(handler.released(), handler.spent() + pending + handler.source().accrued());
        assertEq(address(buyback).balance, pending, "buyback balance differs from pending");
    }

    function invariant_OnlyThePoolManagerSwaps() public view {
        assertFalse(handler.outsiderSwapped());
    }
}
