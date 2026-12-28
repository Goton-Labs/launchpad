// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {LaunchpadToken} from "./LaunchpadToken.sol";
import {EmergencyPause} from "./EmergencyPause.sol";
import {ILaunchpadToken} from "../interfaces/ILaunchpadToken.sol";
import {IVestingVault} from "../interfaces/IVestingVault.sol";
import {PoolKey, PoolIdLibrary} from "../interfaces/IUniswapV4.sol";
import {
    IPoolManagerV4,
    IUnlockCallback,
    ModifyLiquidityParams,
    SwapParams
} from "../interfaces/external/IUniswapV4Core.sol";
import {TickMath} from "../libraries/v4/TickMath.sol";
import {V4Lib} from "../libraries/v4/V4Lib.sol";
import {GotonFeeSplitter, GotonFeeSplitterDeployer} from "./GotonFeeSplitter.sol";
import {GotonV4Hook} from "./GotonV4Hook.sol";

interface IERC20Transfer {
    function transfer(address to, uint256 amount) external returns (bool);
}

/**
 * @title GotonInPoolV4Factory
 * @notice Chain-agnostic in-pool Uniswap v4 launch portal. There is no bonding-curve contract and
 *         no migration:
 *
 *   1. The token is deployed and 100% of supply is added as single-sided liquidity to a
 *      quote/token v4 pool over [-887200, initialTick] (mirrored when the token sorts first).
 *      The position is owned by this factory, which has no way to remove it (locked forever).
 *   2. The creator's prebuy (>= minPrebuy, <= maxDevBuyBps of supply) is swapped atomically. A chain
 *      that charges a launch fee instead sets minPrebuy = 0, and a launch may then skip the prebuy.
 *   3. Trading continues in the same pool forever; GotonV4Hook charges the token's fixed
 *      buy/sell tax in the quote currency and flags graduation when price crosses `bondTick`.
 *
 * Chains differ only in their quote currency and launch defaults, set by a thin subclass in
 * `src/chains/<chain>/`:
 *   - `quoteAsset` is an ERC-20 (Arc USDC) or address(0) for the native gas token (Elysium HYPE).
 *   - `nativeScale` is msg.value wei per quote unit: 1 for a native quote, 1e12 on Arc, where the
 *     18-decimal native USDC balance is also spendable as the 6-decimal USDC ERC-20.
 *
 * Amounts named in quote units (`minPrebuy`, `prebuy`) use the pool currency's own decimals.
 */
abstract contract GotonInPoolV4Factory is IUnlockCallback, EmergencyPause {
    using PoolIdLibrary for PoolKey;

    struct TokenMetadata {
        string name;
        string symbol;
        string logo;
        string description;
        string twitter;
        string telegram;
        string website;
    }

    /// @notice Fixed-forever tax: buy/sell bps plus how the post-protocol remainder is split.
    struct TaxConfig {
        uint16 buyTaxBps;
        uint16 sellTaxBps;
        uint16 holdersBps;
        uint16 burnBps;
        uint16 creatorBps;
        uint16 liquidityBps;
    }

    struct Launch {
        address creator;
        address splitter;
        bytes32 poolId;
        uint64 createdAt;
        bool quoteIsCurrency0;
    }

    /// @notice Per-chain launch defaults passed by the chain subclass.
    struct ChainParams {
        int24 initialTick;
        int24 bondTick;
        uint256 minPrebuy;
        /// @notice Hard cap on the owner-set launch fee, in native wei.
        uint256 maxLaunchFee;
    }

    uint256 private constant BPS = 10_000;
    address private constant DEAD = 0x000000000000000000000000000000000000dEaD;

    uint24 public constant POOL_FEE = 10_000;
    int24 public constant TICK_SPACING = 200;
    int24 public constant FULL_RANGE_TICK = 887_200;
    uint16 public constant MAX_TAX_BPS = 1_000;
    /// @notice Hard cap on the protocol cut of each token's tax, so creators can rely on it.
    uint16 public constant MAX_PROTOCOL_FEE_BPS = 3_000;
    /// @notice Hard cap on the creator prebuy the owner can allow (10% of supply at the opening price).
    uint16 public constant MAX_DEV_BUY_BPS = 1_000;

    IPoolManagerV4 public immutable poolManager;
    /// @notice Pool quote currency: an ERC-20, or address(0) for the chain's native gas token.
    address public immutable quoteAsset;
    /// @notice msg.value wei per quote unit (1 for a native quote).
    uint256 public immutable nativeScale;
    /// @notice Hard cap on the owner-set launch fee, in native wei.
    uint256 public immutable maxLaunchFee;
    GotonV4Hook public immutable hook;
    GotonFeeSplitterDeployer public immutable splitterDeployer;
    /// @notice Locks creators' prebuys for launchTokenWithVesting. This factory must be one of its launchers.
    IVestingVault public immutable vestingVault;

    // Owner-tunable launch parameters (chain defaults set in the constructor).
    int24 public initialTick;
    int24 public bondTick;
    uint256 public minPrebuy;
    uint16 public maxDevBuyBps = 500;
    uint16 public protocolFeeBps = 3_000;
    uint256 public launchFee;

    address payable public protocolFeeRecipient;
    address public buybackVault;
    address public liquidityVault;
    address public owner;
    address public pendingOwner;

    bool private _locked;
    /// @notice Launches so far per keccak256(abi.encode(creator, nameHash, symbolHash)); the index salts the next one.
    mapping(bytes32 => uint256) public launchCountOf;

    mapping(address => Launch) public launches;
    address[] public allLaunches;

    enum Action {
        Launch,
        CollectFees
    }

    event TokenLaunchedV4(
        address indexed token,
        bytes32 indexed poolId,
        address indexed creator,
        address splitter,
        string name,
        string symbol,
        uint256 prebuy,
        uint256 creatorTokens
    );
    event LpFeesCollected(address indexed token, uint256 quoteFees, uint256 tokenFeesBurned);
    event LaunchParamsUpdated(
        int24 initialTick, int24 bondTick, uint256 minPrebuy, uint16 maxDevBuyBps, uint16 protocolFeeBps
    );
    event LaunchFeeUpdated(uint256 oldFee, uint256 newFee);
    event RecipientsUpdated(address protocolFeeRecipient, address buybackVault, address liquidityVault);
    event OwnershipTransferProposed(address indexed proposed);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    error InvalidFee();
    error InvalidPrebuy();
    error InvalidTax();
    error InvalidParams();
    error DevBuyTooLarge();
    error Slippage();
    error UnknownToken();
    error TransferFailed();
    error ZeroAddress();
    error Unauthorized();
    error NoPendingOwner();
    error Reentrancy();

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    modifier nonReentrant() {
        if (_locked) revert Reentrancy();
        _locked = true;
        _;
        _locked = false;
    }

    constructor(
        IPoolManagerV4 _poolManager,
        address _quoteAsset,
        uint256 _nativeScale,
        GotonV4Hook _hook,
        GotonFeeSplitterDeployer _splitterDeployer,
        address payable _feeRecipient,
        IVestingVault _vestingVault,
        ChainParams memory _params,
        address _owner
    ) {
        if (
            address(_poolManager) == address(0) || address(_hook) == address(0)
                || address(_splitterDeployer) == address(0) || _feeRecipient == address(0)
                || address(_vestingVault) == address(0) || _owner == address(0)
        ) revert ZeroAddress();
        // A native quote is paid 1:1 from msg.value.
        if (_nativeScale == 0 || (_quoteAsset == address(0) && _nativeScale != 1)) revert InvalidParams();
        _checkTicks(_params.initialTick, _params.bondTick);
        poolManager = _poolManager;
        quoteAsset = _quoteAsset;
        nativeScale = _nativeScale;
        maxLaunchFee = _params.maxLaunchFee;
        hook = _hook;
        splitterDeployer = _splitterDeployer;
        vestingVault = _vestingVault;
        initialTick = _params.initialTick;
        bondTick = _params.bondTick;
        minPrebuy = _params.minPrebuy;
        protocolFeeRecipient = _feeRecipient;
        buybackVault = _feeRecipient;
        liquidityVault = _feeRecipient;
        // Not msg.sender: deployed through CreateX CREATE3 (ADR 006), where the sender is its proxy.
        owner = _owner;
    }

    // ---------------------------------------------------------------------------
    // Launch
    // ---------------------------------------------------------------------------

    /**
     * @notice Launch a token directly into its Uniswap v4 pool.
     * @dev msg.value = launchFee + prebuy * nativeScale; the prebuy part must be a whole number of
     *      quote units.
     * @param minTokensOut Slippage floor for the creator prebuy.
     */
    function launchToken(TokenMetadata calldata meta, TaxConfig calldata tax, uint256 minTokensOut)
        external
        payable
        nonReentrant
        whenNotPaused
        returns (address tokenAddress, bytes32 poolId)
    {
        (tokenAddress, poolId,) = _launch(meta, tax, minTokensOut, msg.sender);
    }

    /**
     * @notice launchToken that locks the creator's prebuy in `vestingVault` instead of paying it out:
     *         linear over `vestingDuration` seconds from now, nothing claimable for the first
     *         `vestingCliff`. The vault enforces the bounds (cliff <= duration, 7 days to 4 years). A
     *         separate function, so launchToken keeps its selector and never reaches the vault.
     */
    // slither-disable-next-line unused-return (the schedule id is not needed)
    function launchTokenWithVesting(
        TokenMetadata calldata meta,
        TaxConfig calldata tax,
        uint256 minTokensOut,
        uint64 vestingCliff,
        uint64 vestingDuration
    ) external payable nonReentrant whenNotPaused returns (address tokenAddress, bytes32 poolId) {
        uint256 creatorTokens;
        (tokenAddress, poolId, creatorTokens) = _launch(meta, tax, minTokensOut, address(vestingVault));
        vestingVault.createSchedule(tokenAddress, msg.sender, creatorTokens, vestingCliff, vestingDuration);
    }

    // slither-disable-next-line unused-return (unused tuple fields)
    function _launch(TokenMetadata calldata meta, TaxConfig calldata tax, uint256 minTokensOut, address tokenRecipient)
        private
        returns (address tokenAddress, bytes32 poolId, uint256 creatorTokens)
    {
        if (msg.value < launchFee) revert InvalidFee();
        uint256 prebuyWei = msg.value - launchFee;
        if (prebuyWei % nativeScale != 0) revert InvalidPrebuy();
        uint256 prebuy = prebuyWei / nativeScale;
        if (prebuy < minPrebuy) revert InvalidPrebuy();
        _validateTax(tax);

        LaunchpadToken token = new LaunchpadToken{salt: _nextTokenSalt(msg.sender, meta.name, meta.symbol)}();
        tokenAddress = address(token);
        // liquidityPool is intentionally never set: LaunchpadToken's own transfer tax and
        // block restrictions would break v4 settlement. Taxes live in the hook instead.
        token.initialize(
            meta.name,
            meta.symbol,
            meta.logo,
            meta.description,
            ILaunchpadToken.Socials({
                twitter: meta.twitter, telegram: meta.telegram, discord: "", website: meta.website, farcaster: ""
            }),
            msg.sender,
            quoteAsset,
            address(this)
        );

        GotonFeeSplitter splitter = GotonFeeSplitter(
            payable(splitterDeployer.deploy(
                    GotonFeeSplitter.Config({
                        token: tokenAddress,
                        quoteAsset: quoteAsset,
                        hook: address(hook),
                        factory: address(this),
                        poolManager: address(poolManager),
                        excluded: address(0),
                        treasury: protocolFeeRecipient,
                        buybackVault: buybackVault,
                        liquidityVault: liquidityVault,
                        creator: msg.sender
                    }),
                    GotonFeeSplitter.Split({
                        protocolBps: protocolFeeBps,
                        holdersBps: tax.holdersBps,
                        burnBps: tax.burnBps,
                        creatorBps: tax.creatorBps,
                        liquidityBps: tax.liquidityBps
                    })
                ))
        );
        token.setRewardTracker(address(splitter));

        // A native quote (address(0)) always sorts first.
        bool quoteIsCurrency0 = quoteAsset < tokenAddress;
        PoolKey memory key = _poolKey(tokenAddress, quoteIsCurrency0);
        poolId = key.toId();

        launches[tokenAddress] = Launch({
            creator: msg.sender,
            splitter: address(splitter),
            poolId: poolId,
            createdAt: uint64(block.timestamp),
            quoteIsCurrency0: quoteIsCurrency0
        });
        allLaunches.push(tokenAddress);

        hook.registerPool(
            key,
            GotonV4Hook.PoolRegistration({
                token: tokenAddress,
                splitter: address(splitter),
                buyTaxBps: tax.buyTaxBps,
                sellTaxBps: tax.sellTaxBps,
                bondTick: quoteIsCurrency0 ? bondTick : -bondTick,
                bonded: true,
                antiSnipe: true
            })
        );

        (int24 tickLower, int24 tickUpper) = _range(quoteIsCurrency0);
        poolManager.initialize(key, TickMath.getSqrtPriceAtTick(quoteIsCurrency0 ? tickUpper : tickLower));

        if (launchFee > 0) {
            (bool feeOk,) = protocolFeeRecipient.call{value: launchFee}("");
            if (!feeOk) revert TransferFailed();
        }

        creatorTokens = abi.decode(
            poolManager.unlock(abi.encode(Action.Launch, abi.encode(key, quoteIsCurrency0, prebuy, tokenRecipient))),
            (uint256)
        );
        if (creatorTokens < minTokensOut) revert Slippage();
        if (creatorTokens > (token.totalSupply() * maxDevBuyBps) / BPS) revert DevBuyTooLarge();

        // Rounding dust left over from the liquidity calculation is burned.
        uint256 dust = token.balanceOf(address(this));
        // slither-disable-next-line reentrancy-balance (burning our own token dust; nothing reads the balance afterwards)
        if (dust > 0 && !token.transfer(DEAD, dust)) revert TransferFailed();

        emit TokenLaunchedV4(
            tokenAddress, poolId, msg.sender, address(splitter), meta.name, meta.symbol, prebuy, creatorTokens
        );
    }

    /**
     * @notice Collects the locked position's LP fees: the quote side is distributed through the
     *         token's splitter, token-side fees are burned. Callable by anyone.
     */
    function collectFees(address token) external nonReentrant returns (uint256 quoteFees, uint256 tokenFees) {
        Launch memory l = launches[token];
        if (l.splitter == address(0)) revert UnknownToken();
        (quoteFees, tokenFees) = abi.decode(
            poolManager.unlock(
                abi.encode(
                    Action.CollectFees, abi.encode(_poolKey(token, l.quoteIsCurrency0), l.quoteIsCurrency0, l.splitter)
                )
            ),
            (uint256, uint256)
        );
        if (quoteFees > 0) GotonFeeSplitter(payable(l.splitter)).distributeFees(quoteFees);
        emit LpFeesCollected(token, quoteFees, tokenFees);
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert Unauthorized();
        (Action action, bytes memory payload) = abi.decode(data, (Action, bytes));
        if (action == Action.Launch) return _launchCallback(payload);
        return _collectCallback(payload);
    }

    // slither-disable-next-line unused-return (unused tuple fields)
    function _launchCallback(bytes memory payload) private returns (bytes memory) {
        (PoolKey memory key, bool quoteIsCurrency0, uint256 prebuy, address recipient) =
            abi.decode(payload, (PoolKey, bool, uint256, address));
        address token = quoteIsCurrency0 ? key.currency1 : key.currency0;
        (int24 tickLower, int24 tickUpper) = _range(quoteIsCurrency0);

        uint160 sqrtLower = TickMath.getSqrtPriceAtTick(tickLower);
        uint160 sqrtUpper = TickMath.getSqrtPriceAtTick(tickUpper);
        uint256 supply = LaunchpadToken(token).totalSupply();
        uint128 liquidity = quoteIsCurrency0
            ? V4Lib.liquidityForAmount1(sqrtLower, sqrtUpper, supply)
            : V4Lib.liquidityForAmount0(sqrtLower, sqrtUpper, supply);

        (int256 callerDelta,) = poolManager.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: tickLower, tickUpper: tickUpper, liquidityDelta: int256(uint256(liquidity)), salt: bytes32(0)
            }),
            ""
        );
        _settle(token, V4Lib.abs(quoteIsCurrency0 ? V4Lib.amount1(callerDelta) : V4Lib.amount0(callerDelta)));

        // A chain with minPrebuy = 0 (a launch fee instead) allows no prebuy: v4 rejects a zero swap.
        if (prebuy == 0) return abi.encode(uint256(0));

        // Pay the prebuy up front, then swap it (hook tax included) for the creator's tokens (or the vault's).
        _settle(quoteAsset, prebuy);
        int256 swapDelta = poolManager.swap(
            key,
            SwapParams({
                zeroForOne: quoteIsCurrency0,
                amountSpecified: -int256(prebuy),
                sqrtPriceLimitX96: quoteIsCurrency0 ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        uint256 tokensOut = V4Lib.abs(quoteIsCurrency0 ? V4Lib.amount1(swapDelta) : V4Lib.amount0(swapDelta));
        poolManager.take(token, recipient, tokensOut);
        return abi.encode(tokensOut);
    }

    // slither-disable-next-line unused-return (unused tuple fields)
    function _collectCallback(bytes memory payload) private returns (bytes memory) {
        (PoolKey memory key, bool quoteIsCurrency0, address splitter) = abi.decode(payload, (PoolKey, bool, address));
        (int24 tickLower, int24 tickUpper) = _range(quoteIsCurrency0);
        (int256 callerDelta,) = poolManager.modifyLiquidity(
            key,
            ModifyLiquidityParams({tickLower: tickLower, tickUpper: tickUpper, liquidityDelta: 0, salt: bytes32(0)}),
            ""
        );
        uint256 fees0 = uint256(int256(V4Lib.amount0(callerDelta)));
        uint256 fees1 = uint256(int256(V4Lib.amount1(callerDelta)));
        (uint256 quoteFees, uint256 tokenFees) = quoteIsCurrency0 ? (fees0, fees1) : (fees1, fees0);
        if (quoteFees > 0) poolManager.take(quoteAsset, splitter, quoteFees);
        if (tokenFees > 0) poolManager.take(quoteIsCurrency0 ? key.currency1 : key.currency0, DEAD, tokenFees);
        return abi.encode(quoteFees, tokenFees);
    }

    /// @dev Pays `amount` of `currency` to the PoolManager: native value, or an ERC-20 sync/transfer/settle.
    // slither-disable-next-line unused-return (unused tuple fields)
    function _settle(address currency, uint256 amount) private {
        if (amount == 0) return;
        if (currency == address(0)) {
            poolManager.settle{value: amount}();
            return;
        }
        poolManager.sync(currency);
        if (!IERC20Transfer(currency).transfer(address(poolManager), amount)) revert TransferFailed();
        poolManager.settle();
    }

    // ---------------------------------------------------------------------------
    // Views & helpers
    // ---------------------------------------------------------------------------

    function getLaunchCount() external view returns (uint256) {
        return allLaunches.length;
    }

    /**
     * @notice Address of `creator`'s next launch named `name` / `symbol`. The same on every chain
     *         where this factory has the same address (ADR 006).
     */
    function predictTokenAddress(address creator, string calldata name, string calldata symbol)
        external
        view
        returns (address)
    {
        bytes32 key = _launchKey(creator, name, symbol);
        bytes32 hash = keccak256(
            abi.encodePacked(
                bytes1(0xff),
                address(this),
                keccak256(abi.encode(key, launchCountOf[key])),
                keccak256(type(LaunchpadToken).creationCode)
            )
        );
        return address(uint160(uint256(hash)));
    }

    function poolKeyOf(address token) external view returns (PoolKey memory) {
        Launch memory l = launches[token];
        if (l.splitter == address(0)) revert UnknownToken();
        return _poolKey(token, l.quoteIsCurrency0);
    }

    function _poolKey(address token, bool quoteIsCurrency0) private view returns (PoolKey memory) {
        return PoolKey({
            currency0: quoteIsCurrency0 ? quoteAsset : token,
            currency1: quoteIsCurrency0 ? token : quoteAsset,
            fee: POOL_FEE,
            tickSpacing: TICK_SPACING,
            hooks: address(hook)
        });
    }

    /// @dev Range holding only the token at the opening price, mirrored when the token is currency0.
    function _range(bool quoteIsCurrency0) private view returns (int24 tickLower, int24 tickUpper) {
        return quoteIsCurrency0 ? (-FULL_RANGE_TICK, initialTick) : (-initialTick, FULL_RANGE_TICK);
    }

    function _launchKey(address creator, string calldata name, string calldata symbol) private pure returns (bytes32) {
        return keccak256(abi.encode(creator, keccak256(bytes(name)), keccak256(bytes(symbol))));
    }

    /// @dev Same creator, name and symbol give the same salt on every chain; a relaunch takes the next index.
    function _nextTokenSalt(address creator, string calldata name, string calldata symbol) private returns (bytes32) {
        bytes32 key = _launchKey(creator, name, symbol);
        return keccak256(abi.encode(key, launchCountOf[key]++));
    }

    function _validateTax(TaxConfig calldata tax) private pure {
        if (tax.buyTaxBps > MAX_TAX_BPS || tax.sellTaxBps > MAX_TAX_BPS) revert InvalidTax();
        if (tax.buyTaxBps == 0 && tax.sellTaxBps == 0) revert InvalidTax();
        if (uint256(tax.holdersBps) + tax.burnBps + tax.creatorBps + tax.liquidityBps != BPS) revert InvalidTax();
    }

    function _checkTicks(int24 _initialTick, int24 _bondTick) private pure {
        if (
            _initialTick <= 0 || _initialTick % TICK_SPACING != 0 || _initialTick >= FULL_RANGE_TICK
                || _bondTick >= _initialTick
        ) revert InvalidParams();
    }

    // ---------------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------------

    function _pauseOwner() internal view override returns (address) {
        return owner;
    }

    function setLaunchParams(
        int24 _initialTick,
        int24 _bondTick,
        uint256 _minPrebuy,
        uint16 _maxDevBuyBps,
        uint16 _protocolFeeBps
    ) external onlyOwner {
        _checkTicks(_initialTick, _bondTick);
        if (_maxDevBuyBps > MAX_DEV_BUY_BPS || _protocolFeeBps > MAX_PROTOCOL_FEE_BPS) revert InvalidParams();
        initialTick = _initialTick;
        bondTick = _bondTick;
        minPrebuy = _minPrebuy;
        maxDevBuyBps = _maxDevBuyBps;
        protocolFeeBps = _protocolFeeBps;
        emit LaunchParamsUpdated(_initialTick, _bondTick, _minPrebuy, _maxDevBuyBps, _protocolFeeBps);
    }

    function setLaunchFee(uint256 newFee) external onlyOwner {
        if (newFee > maxLaunchFee) revert InvalidFee();
        emit LaunchFeeUpdated(launchFee, newFee);
        launchFee = newFee;
    }

    function setRecipients(address payable _protocolFeeRecipient, address _buybackVault, address _liquidityVault)
        external
        onlyOwner
    {
        if (_protocolFeeRecipient == address(0) || _buybackVault == address(0) || _liquidityVault == address(0)) {
            revert ZeroAddress();
        }
        protocolFeeRecipient = _protocolFeeRecipient;
        buybackVault = _buybackVault;
        liquidityVault = _liquidityVault;
        emit RecipientsUpdated(_protocolFeeRecipient, _buybackVault, _liquidityVault);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferProposed(newOwner);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert NoPendingOwner();
        emit OwnershipTransferred(owner, msg.sender);
        owner = msg.sender;
        pendingOwner = address(0);
    }
}
