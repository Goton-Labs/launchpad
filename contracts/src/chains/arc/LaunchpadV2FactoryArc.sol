// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {GotonInPoolV4Factory} from "../../core/GotonInPoolV4Factory.sol";
import {GotonFeeSplitterDeployer} from "../../core/GotonFeeSplitter.sol";
import {GotonV4Hook} from "../../core/GotonV4Hook.sol";
import {IVestingVault} from "../../interfaces/IVestingVault.sol";
import {IPoolManagerV4} from "../../interfaces/external/IUniswapV4Core.sol";

/**
 * @title LaunchpadV2FactoryArc
 * @notice In-pool Uniswap v4 launch portal for Arc Network (Chain ID: 5042), aligned with the
 *         current Argus portal. All launch logic lives in GotonInPoolV4Factory.
 *
 * Defaults (Argus portal): opening tick 405400 (~$2,480 FDV), bondTick 376400 (~$45,079 FDV),
 * 4.50 USDC minimum prebuy, launch fee capped at 10 USDC.
 *
 * Payment: the prebuy is sent as native USDC in msg.value (18 decimals); on Arc the same balance
 * is spendable through the USDC ERC-20 at 0x3600… (6 decimals), the pool's quote currency.
 */
contract LaunchpadV2FactoryArc is GotonInPoolV4Factory {
    /// @notice Native USDC wei (18 decimals) per USDC ERC-20 unit (6 decimals).
    uint256 private constant NATIVE_TO_USDC6 = 1e12;

    constructor(
        IPoolManagerV4 _poolManager,
        address _usdc,
        GotonV4Hook _hook,
        GotonFeeSplitterDeployer _splitterDeployer,
        address payable _feeRecipient,
        IVestingVault _vestingVault,
        address _owner
    )
        GotonInPoolV4Factory(
            _poolManager,
            _usdc,
            NATIVE_TO_USDC6,
            _hook,
            _splitterDeployer,
            _feeRecipient,
            _vestingVault,
            ChainParams({initialTick: 405_400, bondTick: 376_400, minPrebuy: 4_500_000, maxLaunchFee: 10 ether}),
            _owner
        )
    {
        if (_usdc == address(0)) revert ZeroAddress();
    }
}
