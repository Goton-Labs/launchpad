// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {GotonInPoolV4Factory} from "../../core/GotonInPoolV4Factory.sol";
import {GotonFeeSplitterDeployer} from "../../core/GotonFeeSplitter.sol";
import {GotonV4Hook} from "../../core/GotonV4Hook.sol";
import {IVestingVault} from "../../interfaces/IVestingVault.sol";
import {IPoolManagerV4} from "../../interfaces/external/IUniswapV4Core.sol";

/**
 * @title LaunchpadV2FactoryRobinhood
 * @notice In-pool Uniswap v4 launch portal for Robinhood Chain (Arbitrum Orbit, Chain ID: 4663). Replaces the bonding curve LaunchpadV2Factory for new launches (ADR 006); curve tokens keep trading on their own contracts.
 *         Pools pair the token with native ETH (currency0 = address(0)), paid 1:1 from msg.value.
 *         All launch logic lives in GotonInPoolV4Factory.
 *
 * Defaults (the Arc model priced in ETH): opening tick 202000 (~1.689 ETH FDV, the Robinhood Chain
 * curve's 1.68 ETH opening), bondTick 173000 (~30.70 ETH FDV, the same 18.17x as Arc and Elysium).
 * Like Ink, it charges a launch fee instead of a mandatory prebuy: minPrebuy is 0, so the prebuy is optional,
 * and the deploy script sets the fee (0.0005 ETH, the Robinhood Chain fee; capped at 0.01 ETH).
 */
contract LaunchpadV2FactoryRobinhood is GotonInPoolV4Factory {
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
            ChainParams({initialTick: 202_000, bondTick: 173_000, minPrebuy: 0, maxLaunchFee: 0.01 ether}),
            _owner
        )
    {}
}
