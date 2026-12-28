// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {GotonInPoolV4Factory} from "../../core/GotonInPoolV4Factory.sol";
import {GotonFeeSplitterDeployer} from "../../core/GotonFeeSplitter.sol";
import {GotonV4Hook} from "../../core/GotonV4Hook.sol";
import {IVestingVault} from "../../interfaces/IVestingVault.sol";
import {IPoolManagerV4} from "../../interfaces/external/IUniswapV4Core.sol";

/**
 * @title LaunchpadV2FactoryElysium
 * @notice In-pool Uniswap v4 launch portal for Elysium (Kinetiq, Chain ID: 99901; testnet 99801).
 *         Pools pair the token with native HYPE (currency0 = address(0)), paid 1:1 from msg.value.
 *         All launch logic lives in GotonInPoolV4Factory.
 *
 * Defaults (the Arc model priced in HYPE): opening tick 173200 (~30.09 HYPE FDV), bondTick 144200
 * (~546.7 HYPE FDV, the same 18.17x as Arc), 0.05 HYPE minimum prebuy, launch fee capped at 1 HYPE.
 */
contract LaunchpadV2FactoryElysium is GotonInPoolV4Factory {
    constructor(
        IPoolManagerV4 _poolManager,
        GotonV4Hook _hook,
        GotonFeeSplitterDeployer _splitterDeployer,
        address payable _feeRecipient,
        IVestingVault _vestingVault,
        address _owner
    )
        GotonInPoolV4Factory(
            _poolManager,
            address(0),
            1,
            _hook,
            _splitterDeployer,
            _feeRecipient,
            _vestingVault,
            ChainParams({initialTick: 173_200, bondTick: 144_200, minPrebuy: 0.05 ether, maxLaunchFee: 1 ether}),
            _owner
        )
    {}
}
