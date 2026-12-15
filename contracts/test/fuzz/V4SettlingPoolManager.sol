// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {PoolKey, PoolIdLibrary} from "../../src/interfaces/IUniswapV4.sol";
import {IUnlockCallback, ModifyLiquidityParams, SwapParams} from "../../src/interfaces/external/IUniswapV4Core.sol";
import {TickMath} from "../../src/libraries/v4/TickMath.sol";

interface IERC20Like {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

/// @dev Plain ERC-20 with the extra views the launchpad token exposes to the graduator.
contract InvariantToken {
    mapping(address => uint256) public balanceOf;
    uint256 public totalSupply;
    uint16 public buyTaxBps;
    uint16 public sellTaxBps;

    constructor(uint16 _buyTaxBps, uint16 _sellTaxBps) {
        buyTaxBps = _buyTaxBps;
        sellTaxBps = _sellTaxBps;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function taxConfig() external view returns (uint16, uint16, address) {
        return (buyTaxBps, sellTaxBps, address(0));
    }

    function publicTradingStarted() external pure returns (bool) {
        return false;
    }
}

/**
 * @dev A PoolManager stand-in that keeps the ledger an invariant needs: per-position liquidity,
 *      every token `take` and its recipient, and currency deltas that must net to zero by the end
 *      of each unlock (as the real PoolManager enforces). Liquidity amounts follow the v4 formulas,
 *      rounded in the pool's favour minus one wei so a caller that sized liquidity from its own
 *      balance can always pay. Swaps fill a configurable share of the input at a fixed rate.
 */
contract V4SettlingPoolManager {
    using PoolIdLibrary for PoolKey;

    bytes32 private constant POOLS_SLOT = bytes32(uint256(6));
    uint256 private constant Q96 = 2 ** 96;

    mapping(bytes32 => bytes32) private _slots;
    mapping(bytes32 => int256) public positionLiquidity;
    bytes32[] public positionKeys;
    mapping(bytes32 => bool) private _known;

    mapping(address => int256) public delta;
    address[] private _touched;
    address private _synced;
    uint256 private _syncedBalance;
    bool public unlocked;

    // Fees owed to a position on its next zero-liquidity poke, per currency.
    mapping(bytes32 => uint256) public feesOwed0;
    mapping(bytes32 => uint256) public feesOwed1;

    // Swap behaviour.
    uint256 public fillBps = 10_000;
    uint256 public tokensPerQuote = 1_000;

    // Ledger read by invariants.
    uint256 public negativeLiquidityChanges;
    mapping(address => uint256) public takenToBurn;
    mapping(address => uint256) public takenElsewhere;

    address private constant DEAD = 0x000000000000000000000000000000000000dEaD;

    receive() external payable {}

    // ---------------------------------------------------------------------------
    // Test controls
    // ---------------------------------------------------------------------------

    function setTick(bytes32 poolId, int24 tick) external {
        uint160 sqrtPrice = TickMath.getSqrtPriceAtTick(tick);
        _slots[keccak256(abi.encodePacked(poolId, POOLS_SLOT))] =
            bytes32((uint256(uint24(tick)) << 160) | uint256(sqrtPrice));
    }

    function accrueFees(bytes32 positionKey, uint256 amount0, uint256 amount1) external {
        feesOwed0[positionKey] += amount0;
        feesOwed1[positionKey] += amount1;
    }

    function setSwap(uint256 _fillBps, uint256 _tokensPerQuote) external {
        fillBps = _fillBps;
        tokensPerQuote = _tokensPerQuote;
    }

    function positionCount() external view returns (uint256) {
        return positionKeys.length;
    }

    function positionKey(address owner, int24 tickLower, int24 tickUpper, bytes32 salt) public pure returns (bytes32) {
        return keccak256(abi.encodePacked(owner, tickLower, tickUpper, salt));
    }

    // ---------------------------------------------------------------------------
    // PoolManager surface
    // ---------------------------------------------------------------------------

    function extsload(bytes32 slot) external view returns (bytes32) {
        return _slots[slot];
    }

    /// @dev Expects the price to sit exactly on a tick, which is how the handlers pick it.
    function initialize(PoolKey memory key, uint160 sqrtPriceX96) external returns (int24 tick) {
        bytes32 slot = keccak256(abi.encodePacked(key.toId(), POOLS_SLOT));
        require(_slots[slot] == bytes32(0), "already initialized");
        tick = _tickAt(sqrtPriceX96);
        _slots[slot] = bytes32((uint256(uint24(tick)) << 160) | uint256(sqrtPriceX96));
    }

    function unlock(bytes calldata data) external returns (bytes memory result) {
        require(!unlocked, "already unlocked");
        unlocked = true;
        result = IUnlockCallback(msg.sender).unlockCallback(data);
        for (uint256 i = 0; i < _touched.length; i++) {
            require(delta[_touched[i]] == 0, "CurrencyNotSettled");
        }
        delete _touched;
        unlocked = false;
    }

    function modifyLiquidity(PoolKey memory key, ModifyLiquidityParams memory params, bytes calldata)
        external
        returns (int256 callerDelta, int256 feesAccrued)
    {
        require(unlocked, "locked");
        bytes32 pk = positionKey(msg.sender, params.tickLower, params.tickUpper, params.salt);
        if (!_known[pk]) {
            _known[pk] = true;
            positionKeys.push(pk);
        }
        if (params.liquidityDelta < 0) negativeLiquidityChanges++;
        positionLiquidity[pk] += params.liquidityDelta;
        require(positionLiquidity[pk] >= 0, "negative position");

        int128 a0;
        int128 a1;
        if (params.liquidityDelta > 0) {
            (uint256 owed0, uint256 owed1) = _amountsFor(key, params, uint256(params.liquidityDelta));
            a0 = -int128(int256(owed0));
            a1 = -int128(int256(owed1));
        }
        uint256 f0 = feesOwed0[pk];
        uint256 f1 = feesOwed1[pk];
        feesOwed0[pk] = 0;
        feesOwed1[pk] = 0;
        a0 += int128(int256(f0));
        a1 += int128(int256(f1));

        _account(key.currency0, a0);
        _account(key.currency1, a1);
        callerDelta = _pack(a0, a1);
        feesAccrued = _pack(int128(int256(f0)), int128(int256(f1)));
    }

    /// @dev Exact-in only. Fills `fillBps` of the input; output = filled * tokensPerQuote.
    function swap(PoolKey memory key, SwapParams memory params, bytes calldata) external returns (int256) {
        require(unlocked, "locked");
        require(params.amountSpecified < 0, "exact in only");
        uint256 amountIn = (uint256(-params.amountSpecified) * fillBps) / 10_000;
        uint256 amountOut = amountIn * tokensPerQuote;
        int128 inDelta = -int128(int256(amountIn));
        int128 outDelta = int128(int256(amountOut));
        (int128 a0, int128 a1) = params.zeroForOne ? (inDelta, outDelta) : (outDelta, inDelta);
        _account(key.currency0, a0);
        _account(key.currency1, a1);
        return _pack(a0, a1);
    }

    function sync(address currency) external {
        _synced = currency;
        _syncedBalance = IERC20Like(currency).balanceOf(address(this));
    }

    function settle() external payable returns (uint256 paid) {
        require(unlocked, "locked");
        if (_synced == address(0)) {
            paid = msg.value;
            _account(address(0), int128(int256(paid)));
        } else {
            require(msg.value == 0, "value with token");
            paid = IERC20Like(_synced).balanceOf(address(this)) - _syncedBalance;
            _account(_synced, int128(int256(paid)));
            _synced = address(0);
        }
    }

    function take(address currency, address to, uint256 amount) external {
        require(unlocked, "locked");
        _account(currency, -int128(int256(amount)));
        if (currency == address(0)) {
            (bool ok,) = to.call{value: amount}("");
            require(ok, "take");
        } else {
            require(IERC20Like(currency).transfer(to, amount), "take");
            if (to == DEAD) takenToBurn[currency] += amount;
            else takenElsewhere[currency] += amount;
        }
    }

    // ---------------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------------

    /// @dev `delta` is from the pool's side: positive means the caller still owes it.
    function _account(address currency, int128 callerAmount) private {
        if (callerAmount == 0) return;
        if (delta[currency] == 0) _touched.push(currency);
        delta[currency] -= int256(callerAmount);
    }

    function _amountsFor(PoolKey memory key, ModifyLiquidityParams memory p, uint256 liquidity)
        private
        view
        returns (uint256 amount0, uint256 amount1)
    {
        uint160 sqrtP = uint160(uint256(_slots[keccak256(abi.encodePacked(key.toId(), POOLS_SLOT))]));
        uint256 sqrtL = TickMath.getSqrtPriceAtTick(p.tickLower);
        uint256 sqrtU = TickMath.getSqrtPriceAtTick(p.tickUpper);
        if (sqrtP <= sqrtL) {
            amount0 = _amount0(sqrtL, sqrtU, liquidity);
        } else if (sqrtP >= sqrtU) {
            amount1 = _amount1(sqrtL, sqrtU, liquidity);
        } else {
            amount0 = _amount0(sqrtP, sqrtU, liquidity);
            amount1 = _amount1(sqrtL, sqrtP, liquidity);
        }
    }

    function _amount0(uint256 sqrtA, uint256 sqrtB, uint256 liquidity) private pure returns (uint256 amount) {
        // floor(x) - floor(y) is at most one above floor(x - y); the decrement absorbs it.
        amount = (liquidity * Q96) / sqrtA - (liquidity * Q96) / sqrtB;
        if (amount > 0) amount--;
    }

    function _amount1(uint256 sqrtA, uint256 sqrtB, uint256 liquidity) private pure returns (uint256 amount) {
        amount = (liquidity * (sqrtB - sqrtA)) / Q96;
        if (amount > 0) amount--;
    }

    function _pack(int128 a0, int128 a1) private pure returns (int256) {
        return int256((uint256(uint128(a0)) << 128) | uint256(uint128(a1)));
    }

    /// @dev Inverse of getSqrtPriceAtTick by binary search; prices are always picked on a tick.
    function _tickAt(uint160 sqrtPriceX96) private pure returns (int24) {
        int24 lo = TickMath.MIN_TICK;
        int24 hi = TickMath.MAX_TICK;
        while (lo < hi) {
            int24 mid = int24((int256(lo) + int256(hi) + 1) >> 1);
            if (TickMath.getSqrtPriceAtTick(mid) <= sqrtPriceX96) lo = mid;
            else hi = mid - 1;
        }
        return lo;
    }
}
