// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GotonV4Hook} from "../../src/core/GotonV4Hook.sol";
import {PoolKey, PoolIdLibrary} from "../../src/interfaces/IUniswapV4.sol";
import {IPoolManagerV4, IUnlockCallback, SwapParams} from "../../src/interfaces/external/IUniswapV4Core.sol";

/// @dev The PoolManager surface GotonV4Hook touches: ERC-6909 claims, slot0 through extsload,
///      unlock and take. Swaps themselves are played by the handler, which calls the hook's
///      callbacks as the PoolManager would.
contract MockPoolManager {
    bytes32 private constant POOLS_SLOT = bytes32(uint256(6));
    mapping(bytes32 => bytes32) private _slots;
    mapping(address => mapping(uint256 => uint256)) public claims;

    function setTick(bytes32 poolId, int24 tick) external {
        _slots[keccak256(abi.encodePacked(poolId, POOLS_SLOT))] =
            bytes32((uint256(uint24(tick)) << 160) | uint256(1 << 96));
    }

    function extsload(bytes32 slot) external view returns (bytes32) {
        return _slots[slot];
    }

    function mint(address to, uint256 id, uint256 amount) external {
        claims[to][id] += amount;
    }

    function burn(address from, uint256 id, uint256 amount) external {
        claims[from][id] -= amount;
    }

    function take(address currency, address to, uint256 amount) external {
        require(currency == address(0), "native only");
        (bool ok,) = to.call{value: amount}("");
        require(ok, "take");
    }

    function unlock(bytes calldata data) external returns (bytes memory) {
        return IUnlockCallback(msg.sender).unlockCallback(data);
    }

    receive() external payable {}
}

contract MockSplitter {
    uint256 public received;
    uint256 public distributed;

    function distributeFees(uint256 amount) external {
        distributed += amount;
    }

    receive() external payable {
        received += msg.value;
    }
}

/// @dev Random buys and sells (exact in and exact out, from a router or the exempt launcher),
///      price moves, time and flushes.
contract HookHandler is Test {
    using PoolIdLibrary for PoolKey;

    uint256 private constant BPS = 10_000;
    uint256 private constant MAX_TAX_BPS = 9_900; // the anti-snipe tax at t0 tops every fixed tax
    int24 private constant TICK_RANGE = 200_000;

    GotonV4Hook public immutable hook;
    MockPoolManager public immutable pm;
    PoolKey public key;
    bytes32 public immutable poolId;
    address public immutable launcher;
    address public immutable router = makeAddr("router");

    int24 public tick;
    int24 public minTick;
    int24 public maxTick;
    uint256 public taxCollected;
    uint256 public taxFlushed;
    bool public taxAboveCap;
    bool public rebonded;

    constructor(GotonV4Hook _hook, MockPoolManager _pm, PoolKey memory _key, address _launcher, int24 startTick) {
        hook = _hook;
        pm = _pm;
        key = _key;
        poolId = _key.toId();
        launcher = _launcher;
        tick = startTick;
        minTick = startTick;
        maxTick = startTick;
    }

    function swap(bool zeroForOne, bool exactIn, uint256 amount, uint256 quoteOut, int24 move, bool fromLauncher)
        external
    {
        amount = bound(amount, 1, 1_000 ether);
        quoteOut = bound(quoteOut, 0, 1_000 ether);
        address sender = fromLauncher ? launcher : router;
        SwapParams memory params = SwapParams({
            zeroForOne: zeroForOne, amountSpecified: exactIn ? -int256(amount) : int256(amount), sqrtPriceLimitX96: 0
        });
        bool wasBonded = hook.bonded(poolId);

        vm.prank(address(pm));
        (, int256 beforeDelta,) = hook.beforeSwap(sender, key, params, "");
        uint256 beforeTax = uint256(int256(int128(beforeDelta >> 128)));
        if (beforeTax * BPS > amount * MAX_TAX_BPS) taxAboveCap = true;

        // The swap moves the price; the unspecified (quote) leg is what the trader gets or pays.
        int24 next = int24(bound(int256(tick) + int256(move), -int256(TICK_RANGE), int256(TICK_RANGE)));
        _setTick(next);
        int128 q = int128(int256(quoteOut));
        int256 delta = int256((uint256(uint128(q)) << 128) | uint256(uint128(-q)));

        vm.prank(address(pm));
        (, int128 afterTax) = hook.afterSwap(sender, key, params, delta, "");
        if (uint256(int256(afterTax)) * BPS > quoteOut * MAX_TAX_BPS) taxAboveCap = true;

        taxCollected += beforeTax + uint256(int256(afterTax));
        if (!wasBonded && hook.bonded(poolId)) rebonded = true;
    }

    function warp(uint256 seconds_) external {
        vm.warp(block.timestamp + bound(seconds_, 1, 2 hours));
    }

    function flush() external {
        taxFlushed += hook.flushTaxes(poolId);
    }

    function _setTick(int24 next) private {
        tick = next;
        if (next < minTick) minTick = next;
        if (next > maxTick) maxTick = next;
        pm.setTick(poolId, next);
    }
}

/// GT-06: accounting, tax and oracle invariants of GotonV4Hook under random trading.
contract GotonV4HookInvariantTest is Test {
    using PoolIdLibrary for PoolKey;

    address constant HOOK_ADDRESS = 0xC0fFEE00000000000000000000000000000020cc;
    int24 constant BOND_TICK = -60_000;
    int24 constant START_TICK = 0;

    GotonV4Hook hook;
    MockPoolManager pm;
    MockSplitter splitter;
    HookHandler handler;
    PoolKey key;
    bytes32 poolId;

    function setUp() public {
        pm = new MockPoolManager();
        vm.deal(address(pm), 1_000_000 ether);
        deployCodeTo("GotonV4Hook.sol:GotonV4Hook", abi.encode(address(pm), address(this)), HOOK_ADDRESS);
        hook = GotonV4Hook(HOOK_ADDRESS);
        hook.setFactory(address(this));
        splitter = new MockSplitter();

        address token = makeAddr("token");
        // Native quote is currency0; the hook taxes it and books the tax as claims on id 0.
        key = PoolKey({currency0: address(0), currency1: token, fee: 10_000, tickSpacing: 200, hooks: HOOK_ADDRESS});
        poolId = key.toId();
        hook.registerPool(
            key,
            GotonV4Hook.PoolRegistration({
                token: token,
                splitter: address(splitter),
                buyTaxBps: 100,
                sellTaxBps: 200,
                bondTick: BOND_TICK,
                bonded: true,
                antiSnipe: true
            })
        );
        pm.setTick(poolId, START_TICK);

        handler = new HookHandler(hook, pm, key, address(this), START_TICK);
        targetContract(address(handler));
    }

    /// Every unpaid tax unit is a PoolManager claim the hook holds, and nothing else is.
    function invariant_PendingTaxEqualsClaims() public view {
        assertEq(hook.pendingTax(poolId), pm.claims(address(hook), 0));
    }

    /// Collected tax is either still pending or was paid to, and distributed by, the splitter.
    function invariant_TaxIsConserved() public view {
        assertEq(handler.taxCollected(), hook.pendingTax(poolId) + handler.taxFlushed());
        assertEq(splitter.received(), handler.taxFlushed());
        assertEq(splitter.distributed(), handler.taxFlushed());
    }

    /// No swap is taxed above the highest rate (the 99% anti-snipe tax at launch).
    function invariant_TaxNeverAboveCap() public view {
        assertFalse(handler.taxAboveCap());
    }

    /// Graduation is one-way.
    function invariant_BondedOnlyTurnsOff() public view {
        assertFalse(handler.rebonded());
    }

    /// The TWAP is an average of ticks that held, so it never leaves their range.
    function invariant_TwapWithinObservedTicks() public view {
        try hook.consultTick(poolId) returns (int24 twapTick, uint32) {
            assertGe(twapTick, handler.minTick());
            assertLe(twapTick, handler.maxTick());
        } catch {}
    }
}
