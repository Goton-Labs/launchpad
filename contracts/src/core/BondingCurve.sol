// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {ILaunchpadToken} from "../interfaces/ILaunchpadToken.sol";
import {PoolKey, PoolIdLibrary} from "../interfaces/IUniswapV4.sol";
import {CurveMath} from "../libraries/CurveMath.sol";
import {AntiSnipeLogic} from "../libraries/AntiSnipeLogic.sol";

/**
 * @title BondingCurve
 * @notice Constant-product bonding curve for V2 token launches.
 *
 * Lifecycle:
 *   1. Traders buy and sell through this contract until totalEthRaised >= graduationTarget.
 *   2. Upon graduation, the contract records the pool key and marks itself as graduated.
 *   3. A privileged migration keeper calls migrateLiquidity() once the Uniswap V4 PoolManager
 *      is live on Robinhood Chain, depositing locked ETH and tokens into the pool.
 *   4. If migration has not occurred within MIGRATION_DEADLINE seconds, the factory owner
 *      may call emergencyWithdraw() to recover funds to a specified recipient.
 *
 * Security notes:
 *   - nonReentrant guard on all state-mutating external functions.
 *   - CEI pattern: all state changes precede external calls.
 *   - C-02 fix: funds are no longer permanently locked. Two recovery paths exist:
 *       migrateLiquidity()  — normal path, executed by factory after V4 is live.
 *       emergencyWithdraw() — safety valve, callable by factory after MIGRATION_DEADLINE.
 *   - Initializer pattern: no constructor args. initialize() replaces the constructor
 *     so bytecode is argument-free and identical across all deployments, enabling
 *     CREATE2-based auto-verification on block explorers.
 */
interface IFactoryPause {
    function paused() external view returns (bool);
}

contract BondingCurve {
    using PoolIdLibrary for PoolKey;

    uint256 public constant BPS = 10_000;

    // C-02 fix: maximum time (seconds) the factory may wait before calling
    // emergencyWithdraw if V4 migration cannot be completed.
    uint256 public constant MIGRATION_DEADLINE = 180 days;

    // Storage vars (replacing immutables for CREATE2 + initializer pattern)
    ILaunchpadToken public token;
    address public factory;
    address payable public feeRecipient;
    address payable public creator;

    uint256 public graduationTarget;
    uint256 public poolReserveSupply;
    uint256 public launchTime;

    address public poolManagerV4;
    address public memeHook;

    uint256 public virtualEthReserve;
    uint256 public virtualTokenReserve;
    uint256 public totalEthRaised;
    uint256 public totalVolumeEth;
    bool public graduated;
    uint256 public graduatedAt;
    bytes32 public graduatedPoolId;
    bool public migrationExecuted;

    /// @notice Minimum span of the time-weighted price that stop-loss orders trigger on.
    uint32 public constant ORACLE_PERIOD = 10 minutes;

    /// @dev Spot price accumulator (quote raw per token raw x1e36, times seconds) plus two
    ///      checkpoints at least ORACLE_PERIOD apart, as in GotonV4Hook. uint128 holds the highest
    ///      spot (~2e28) for centuries.
    struct Oracle {
        uint128 cumulative;
        uint32 lastTimestamp;
        uint128 olderCumulative;
        uint32 olderTimestamp;
        uint128 newerCumulative;
        uint32 newerTimestamp;
    }

    Oracle public oracle;

    bool private _initialized;
    uint256 private _locked;

    event Trade(address indexed trader, bool indexed isBuy, uint256 ethAmount, uint256 tokenAmount, uint256 feeEth);
    event Graduated(address indexed token, bytes32 indexed poolId, uint256 ethGraduated, uint256 tokensGraduated);
    event MigrationExecuted(address indexed recipient, uint256 ethAmount, uint256 tokenAmount);
    event EmergencyWithdraw(address indexed recipient, uint256 ethAmount, uint256 tokenAmount);

    error AlreadyInitialized();
    error AlreadyGraduated();
    error Paused();
    error NotGraduated();
    error MigrationAlreadyExecuted();
    error MigrationDeadlineNotReached();
    error InsufficientOutput();
    error InvalidAmount();
    error TransferFailed();
    error Reentrancy();
    error ZeroAddress();
    error Unauthorized();
    error OracleNotReady();

    modifier nonReentrant() {
        if (_locked == 1) revert Reentrancy();
        _locked = 1;
        _;
        _locked = 0;
    }

    modifier onlyFactory() {
        if (msg.sender != factory) revert Unauthorized();
        _;
    }

    // ---------------------------------------------------------------------------
    // Initializer (replaces constructor for CREATE2 auto-verify compatibility)
    // ---------------------------------------------------------------------------

    /**
     * @notice One-time initializer called by the factory immediately after CREATE2 deploy.
     * @dev Reverts if called more than once. Storage vars replace immutables so the
     *      compiled bytecode is identical for every curve, enabling auto-verification.
     */
    function initialize(
        address _token,
        address _factory,
        address payable _feeRecipient,
        address payable _creator,
        uint256 _graduationTarget,
        uint256 _virtualEthReserve,
        uint256 _virtualTokenReserve,
        address _poolManagerV4,
        address _memeHook
    ) external {
        if (_initialized) revert AlreadyInitialized();
        if (_token == address(0) || _factory == address(0) || _feeRecipient == address(0) || _creator == address(0)) {
            revert ZeroAddress();
        }

        _initialized = true;
        token = ILaunchpadToken(_token);
        factory = _factory;
        feeRecipient = _feeRecipient;
        creator = _creator;
        graduationTarget = _graduationTarget;
        virtualEthReserve = _virtualEthReserve;
        virtualTokenReserve = _virtualTokenReserve;
        poolReserveSupply = (_virtualEthReserve * _virtualTokenReserve) / (_virtualEthReserve + _graduationTarget);
        poolManagerV4 = _poolManagerV4;
        memeHook = _memeHook;
        launchTime = block.timestamp;
        oracle.lastTimestamp = uint32(block.timestamp);
        oracle.newerTimestamp = uint32(block.timestamp);
    }

    // ---------------------------------------------------------------------------
    // Price discovery
    // ---------------------------------------------------------------------------

    /**
     * @notice Decaying anti-snipe tax. 99% at t=0, steps down to 0% after 3 seconds.
     * @dev F-02 fix: exemption based on recipient address removed. Any caller could
     *      pass creator/feeRecipient as recipient to bypass the tax. Tax now applies
     *      universally regardless of who the recipient is.
     */
    function currentSnipeTaxBps() public view returns (uint256) {
        return AntiSnipeLogic.calculateSnipeTaxBps(launchTime, block.timestamp);
    }

    /**
     * @notice Tokens out and platform fee for a given ETH input.
     */
    function getAmountOutBuy(uint256 ethIn) public view returns (uint256 tokenOut, uint256 feeEth) {
        uint256 available = token.balanceOf(address(this));
        uint256 reserveTarget = poolReserveSupply;
        if (available <= reserveTarget) {
            return (0, 0);
        }
        uint256 curveAvailable = available - reserveTarget;
        return CurveMath.getAmountOutBuy(ethIn, virtualEthReserve, virtualTokenReserve, curveAvailable);
    }

    /**
     * @notice ETH out and platform fee for a given token input.
     */
    // slither-disable-next-line unused-return (unused tuple fields)
    function getAmountOutSell(uint256 tokenIn) public view returns (uint256 ethOut, uint256 feeEth) {
        (, uint16 sellTaxBps,) = token.taxConfig();
        uint256 netTokenIn = sellTaxBps > 0 ? (tokenIn * (BPS - sellTaxBps)) / BPS : tokenIn;
        return CurveMath.getAmountOutSell(netTokenIn, virtualEthReserve, virtualTokenReserve);
    }

    /**
     * @notice Exact ETH/USDC required to purchase a specific amount of tokens.
     */
    function getEthInForTokens(uint256 tokensOut) external view returns (uint256 grossEth, uint256 feeEth) {
        return CurveMath.getEthInForTokens(tokensOut, virtualEthReserve, virtualTokenReserve);
    }

    /// @notice Spot price: quote raw units per token raw unit, times 1e36.
    function spotPriceX36() public view returns (uint256) {
        return (virtualEthReserve * 1e36) / virtualTokenReserve;
    }

    /**
     * @notice Time-weighted average spot price (x1e36) over the window ending now and starting at
     *         the older checkpoint (between ORACLE_PERIOD and 2 x ORACLE_PERIOD ago while trading).
     * @dev A trade writes the oracle before it moves the price, so a price pushed in this block has
     *      no weight yet. Reverts until the curve has a full ORACLE_PERIOD of history.
     */
    // slither-disable-next-line incorrect-equality (exact zero checks)
    function consultPriceX36() external view returns (uint256 twapX36, uint32 window) {
        Oracle memory o = oracle;
        if (o.olderTimestamp == 0) revert OracleNotReady();
        uint256 cumulativeNow = o.cumulative + spotPriceX36() * (uint32(block.timestamp) - o.lastTimestamp);
        window = uint32(block.timestamp) - o.olderTimestamp;
        if (window == 0) revert OracleNotReady();
        twapX36 = (cumulativeNow - o.olderCumulative) / window;
    }

    /// @dev Accumulates the spot price that prevailed since the last trade (read before this trade moves it).
    // slither-disable-next-line incorrect-equality (same-block check)
    function _writeOracle() private {
        Oracle storage o = oracle;
        uint32 nowTs = uint32(block.timestamp);
        if (nowTs == o.lastTimestamp) return;
        o.cumulative += uint128(spotPriceX36() * (nowTs - o.lastTimestamp));
        o.lastTimestamp = nowTs;
        if (nowTs - o.newerTimestamp >= ORACLE_PERIOD) {
            o.olderCumulative = o.newerCumulative;
            o.olderTimestamp = o.newerTimestamp;
            o.newerCumulative = o.cumulative;
            o.newerTimestamp = nowTs;
        }
    }

    // ---------------------------------------------------------------------------
    // Trading
    // ---------------------------------------------------------------------------

    /**
     * @notice Buy tokens from the bonding curve for msg.sender.
     */
    function buy(uint256 minTokensOut) external payable returns (uint256 tokensOut) {
        return buyFor(msg.sender, minTokensOut);
    }

    /**
     * @notice Buy tokens from the bonding curve for a specified recipient.
     */
    // slither-disable-next-line incorrect-equality (exact zero / same-block / sold-out checks)
    function buyFor(address recipient, uint256 minTokensOut) public payable nonReentrant returns (uint256 tokensOut) {
        if (graduated) revert AlreadyGraduated();
        // DR-01: the factory's circuit breaker stops new buys; sells are never paused.
        if (msg.sender != factory && IFactoryPause(factory).paused()) revert Paused();
        if (msg.value == 0) revert InvalidAmount();
        if (recipient == address(0)) revert ZeroAddress();
        _writeOracle();

        (tokensOut,) = getAmountOutBuy(msg.value);
        if (tokensOut == 0) revert InvalidAmount();

        uint256 grossTokensOut = tokensOut;
        uint256 snipeFeeTokens = 0;
        // CRIT-01 fix: Factory calling buyFor during launchTokenV2 executes the creator's
        // legitimate initial buy. Exempt factory calls from the 99% decaying anti-snipe tax.
        // Third-party callers (snipers/traders) cannot impersonate the factory.
        uint256 snipeBps = (msg.sender == factory) ? 0 : currentSnipeTaxBps();
        if (snipeBps > 0) {
            snipeFeeTokens = (grossTokensOut * snipeBps) / BPS;
            tokensOut = grossTokensOut - snipeFeeTokens;
        }
        if (tokensOut < minTokensOut) revert InsufficientOutput();

        // Calculate exact required ETH and refund excess if purchase reaches the curve cap.
        uint256 effectiveCost = msg.value;
        uint256 fee = (msg.value * 100) / BPS;
        uint256 refundEth = 0;

        uint256 available = token.balanceOf(address(this));
        uint256 reserveTarget = poolReserveSupply;
        uint256 curveAvailable = available > reserveTarget ? available - reserveTarget : 0;

        if (curveAvailable > 0 && grossTokensOut == curveAvailable) {
            (uint256 exactCost, uint256 exactFee) =
                CurveMath.getEthInForTokens(grossTokensOut, virtualEthReserve, virtualTokenReserve);
            if (exactCost < msg.value) {
                effectiveCost = exactCost;
                fee = exactFee;
                refundEth = msg.value - exactCost;
            }
        }
        uint256 netEth = effectiveCost - fee;

        // State changes before external calls (CEI).
        virtualEthReserve += netEth;
        virtualTokenReserve -= grossTokensOut;
        totalEthRaised += netEth;
        totalVolumeEth += effectiveCost;

        bool shouldGraduate =
            totalEthRaised >= graduationTarget || (curveAvailable > 0 && grossTokensOut == curveAvailable);
        if (shouldGraduate) {
            graduated = true;
            graduatedAt = block.timestamp;
        }

        (bool feeOk,) = feeRecipient.call{value: fee}("");
        if (!feeOk) revert TransferFailed();

        bool sent = token.transfer(recipient, tokensOut);
        if (!sent) revert TransferFailed();

        if (snipeFeeTokens > 0) {
            bool feeTokensSent = token.transfer(feeRecipient, snipeFeeTokens);
            if (!feeTokensSent) revert TransferFailed();
        }

        if (refundEth > 0) {
            (bool refundOk,) = payable(msg.sender).call{value: refundEth}("");
            if (!refundOk) revert TransferFailed();
        }

        emit Trade(recipient, true, effectiveCost, tokensOut, fee);

        if (shouldGraduate) {
            _prepareGraduationV4();
        }
    }

    /**
     * @notice Sell tokens back to the bonding curve to receive ETH.
     * @dev F-05 fix: strict CEI — all state mutations occur before any external
     *      call (transferFrom or ETH sends). Previously, state was mutated after
     *      transferFrom, violating CEI. The nonReentrant guard provides a defence-
     *      in-depth layer but CEI is the primary protection.
     */
    // slither-disable-next-line unused-return (unused tuple fields)
    function sell(uint256 tokenIn, uint256 minEthOut) external nonReentrant returns (uint256 ethOut) {
        if (graduated) revert AlreadyGraduated();
        if (tokenIn == 0) revert InvalidAmount();
        _writeOracle();

        uint256 fee;
        (ethOut, fee) = getAmountOutSell(tokenIn);
        uint256 availableEth = address(this).balance;
        if (ethOut + fee > availableEth) {
            // Tolerate minor rounding discrepancies (<= 100 wei) from integer division truncation
            if (ethOut + fee - availableEth <= 100) {
                uint256 diff = ethOut + fee - availableEth;
                ethOut = ethOut >= diff ? ethOut - diff : 0;
            } else {
                revert TransferFailed();
            }
        }
        if (ethOut < minEthOut) revert InsufficientOutput();

        // H-01 fix: compute net tokens received after token sell tax.
        // LaunchpadToken._transfer deducts sellTaxBps and sends it to taxRecipient.
        // The curve only receives netTokenIn, so virtualTokenReserve must be incremented
        // by netTokenIn to preserve the constant-product K invariant.
        (, uint16 sellTaxBps,) = token.taxConfig();
        uint256 netTokenIn = sellTaxBps > 0 ? (tokenIn * (BPS - sellTaxBps)) / BPS : tokenIn;

        // EFFECTS — update all state before any external interaction.
        uint256 grossEthOut = ethOut + fee;
        virtualTokenReserve += netTokenIn;
        virtualEthReserve -= grossEthOut;
        totalEthRaised = totalEthRaised > grossEthOut ? totalEthRaised - grossEthOut : 0;
        totalVolumeEth += grossEthOut;

        // INTERACTIONS — token pull, then ETH pushes.
        bool taken = token.transferFrom(msg.sender, address(this), tokenIn);
        if (!taken) revert TransferFailed();

        (bool feeOk,) = feeRecipient.call{value: fee}("");
        if (!feeOk) revert TransferFailed();

        (bool userOk,) = payable(msg.sender).call{value: ethOut}("");
        if (!userOk) revert TransferFailed();

        emit Trade(msg.sender, false, ethOut, tokenIn, fee);
    }

    // ---------------------------------------------------------------------------
    // Graduation and migration
    // ---------------------------------------------------------------------------

    /**
     * @notice Records the canonical Uniswap v4 pool id and emits the Graduated event.
     *         Funds stay here until the factory's permissionless `graduate` moves them into the
     *         pool through GotonV4Graduator (which initializes the pool behind its hook guard).
     * @dev The key must match GotonV4Graduator._poolKey (native ETH, 1% fee, spacing 200).
     */
    function _prepareGraduationV4() internal {
        PoolKey memory key =
            PoolKey({currency0: address(0), currency1: address(token), fee: 10_000, tickSpacing: 200, hooks: memeHook});
        graduatedPoolId = key.toId();
        emit Graduated(address(token), graduatedPoolId, address(this).balance, token.balanceOf(address(this)));
    }

    /**
     * @notice Final spot price for pool initialization: sqrt(token / ETH) * 2^96, i.e. currency1
     *         (token) per currency0 (native ETH) as Uniswap v4 expects.
     */
    function graduationSqrtPriceX96() external view returns (uint160) {
        return CurveMath.computeSqrtPriceX96(virtualEthReserve, virtualTokenReserve);
    }

    /**
     * @notice Release the graduated curve's ETH and tokens to the factory's v4 graduator.
     * @dev Callable only by the factory once graduation target is reached.
     */
    function migrateLiquidity(address payable recipient) external nonReentrant onlyFactory {
        _executeMigration(recipient);
    }

    // slither-disable-next-line arbitrary-send-eth (recipient is the factory-configured graduator)
    function _executeMigration(address payable recipient) internal {
        if (!graduated) revert NotGraduated();
        if (migrationExecuted) revert MigrationAlreadyExecuted();
        if (recipient == address(0)) revert ZeroAddress();

        migrationExecuted = true;

        uint256 ethAmount = address(this).balance;
        uint256 tokenAmount = token.balanceOf(address(this));

        if (tokenAmount > 0) {
            bool sent = token.transfer(recipient, tokenAmount);
            if (!sent) revert TransferFailed();
        }

        if (ethAmount > 0) {
            (bool ok,) = recipient.call{value: ethAmount}("");
            if (!ok) revert TransferFailed();
        }

        emit MigrationExecuted(recipient, ethAmount, tokenAmount);
    }

    /**
     * @notice Safety valve allowing the factory owner to recover funds if a graduated curve
     *         still has not been migrated MIGRATION_DEADLINE seconds after graduation.
     * @dev C-02 fix: prevents permanent fund lockup if v4 migration keeps failing.
     *      Active (non-graduated) curves are never withdrawable: their ETH backs holders' sells.
     */
    function emergencyWithdraw(address payable recipient) external nonReentrant onlyFactory {
        if (migrationExecuted) revert MigrationAlreadyExecuted();
        if (!graduated) revert NotGraduated();
        if (block.timestamp < graduatedAt + MIGRATION_DEADLINE) revert MigrationDeadlineNotReached();
        if (recipient == address(0)) revert ZeroAddress();

        migrationExecuted = true;

        uint256 ethAmount = address(this).balance;
        uint256 tokenAmount = token.balanceOf(address(this));

        if (tokenAmount > 0) {
            bool sent = token.transfer(recipient, tokenAmount);
            if (!sent) revert TransferFailed();
        }

        if (ethAmount > 0) {
            (bool ok,) = recipient.call{value: ethAmount}("");
            if (!ok) revert TransferFailed();
        }

        emit EmergencyWithdraw(recipient, ethAmount, tokenAmount);
    }

    /**
     * @notice Accept ETH only while the bonding curve is active (not yet graduated).
     * @dev H-01 fix: after graduation all ETH in this contract belongs to the V4
     *      migration pool. Accepting arbitrary ETH post-graduation would distort
     *      the pool's sqrtPriceX96 when migrateLiquidity() forwards address(this).balance.
     */
    receive() external payable {
        revert Unauthorized();
    }
}

/**
 * @title BondingCurveDeployer
 * @notice Deploys BondingCurve instances for LaunchpadV2Factory, which would exceed the EIP-170
 *         size limit if it embedded the curve's bytecode next to the token's. Salts are namespaced
 *         by the caller, so nobody can occupy an address the factory is about to deploy to.
 */
contract BondingCurveDeployer {
    function deploy(bytes32 salt) external returns (address) {
        return address(new BondingCurve{salt: keccak256(abi.encode(msg.sender, salt))}());
    }
}
