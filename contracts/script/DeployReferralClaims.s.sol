// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {GotonReferralClaims} from "../src/core/GotonReferralClaims.sol";

/**
 * @title DeployReferralClaims
 * @notice Deploys GotonReferralClaims (ADR 004 phase 2) on the current chain, owned by the team
 *         Safe (same address on Robinhood Chain, Arc and Elysium). Any key can deploy: ownership is
 *         set in the constructor and the deployer keeps no rights.
 *
 *         After deployment the Safe funds the contract by plain transfer and publishes the first
 *         root with setRoot(root, totalCumulative, uri) once the month's tree is reviewed.
 *
 * Env: optional OWNER (defaults to the team Safe)
 *
 * Usage:
 *   forge script script/DeployReferralClaims.s.sol --rpc-url <chain rpc> --account deployer --broadcast
 */
contract DeployReferralClaims is Script {
    address private constant TEAM_SAFE = 0xCdE0e8c83D44ACd96636567027637CaC065A043a;

    function run() external returns (GotonReferralClaims claims) {
        address owner = vm.envOr("OWNER", TEAM_SAFE);
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast();
        claims = new GotonReferralClaims(owner);
        vm.stopBroadcast();

        console.log("GotonReferralClaims:", address(claims));
        console.log("  chainId:", block.chainid);
        console.log("  owner:", owner);
    }
}
