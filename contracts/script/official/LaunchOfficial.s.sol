// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {GotonInPoolV4Factory} from "../../src/core/GotonInPoolV4Factory.sol";

/**
 * @title LaunchOfficial
 * @notice Launches the official goton token with identical metadata on every chain, so it gets the
 *         same address everywhere (ADR 006). Metadata and tax come from script/official/token.json
 *         and are never typed per chain: one character of difference in name or symbol changes the
 *         address.
 *
 * Env:
 *   OFFICIAL_FACTORY    the factory, at the same CREATE3 address on every chain (required)
 *   OFFICIAL_TOKEN      the expected token address; the script stops if the prediction differs
 *                       (required for every chain after the first)
 *   PREBUY_WEI          optional creator prebuy in msg.value units (default 0)
 *   MIN_TOKENS_OUT      optional slippage floor for the prebuy (default 0)
 *
 * Usage (same EOA on every chain, never a Safe: its address can differ per chain):
 *   OFFICIAL_FACTORY=0x... forge script script/official/LaunchOfficial.s.sol \
 *     --rpc-url <chain> --account deployer --sender <EOA>            # dry run, prints the address
 *   OFFICIAL_FACTORY=0x... OFFICIAL_TOKEN=0x... forge script ... --broadcast
 */
contract LaunchOfficial is Script {
    function run() external returns (address token, bytes32 poolId) {
        (GotonInPoolV4Factory.TokenMetadata memory meta, GotonInPoolV4Factory.TaxConfig memory tax) = _load();
        GotonInPoolV4Factory factory = GotonInPoolV4Factory(vm.envAddress("OFFICIAL_FACTORY"));
        require(address(factory).code.length > 0, "factory not deployed on this chain");

        address sender = msg.sender;
        require(sender.code.length == 0, "use an EOA, not a contract wallet");

        address predicted = factory.predictTokenAddress(sender, meta.name, meta.symbol);
        address expected = vm.envOr("OFFICIAL_TOKEN", address(0));
        console.log("Chain ID        :", block.chainid);
        console.log("Factory         :", address(factory));
        console.log("Sender          :", sender);
        console.log("Name / symbol   :", meta.name, meta.symbol);
        console.log("Predicted token :", predicted);
        if (expected != address(0)) require(predicted == expected, "predicted address differs from OFFICIAL_TOKEN");
        require(predicted.code.length == 0, "already launched here");

        uint256 prebuyWei = vm.envOr("PREBUY_WEI", uint256(0));
        uint256 scale = factory.nativeScale();
        require(prebuyWei % scale == 0, "PREBUY_WEI must be a whole quote unit");
        require(prebuyWei / scale >= factory.minPrebuy(), "PREBUY_WEI below the chain's minimum prebuy");
        uint256 value = factory.launchFee() + prebuyWei;
        console.log("msg.value (wei) :", value);

        vm.startBroadcast(sender);
        (token, poolId) = factory.launchToken{value: value}(meta, tax, vm.envOr("MIN_TOKENS_OUT", uint256(0)));
        vm.stopBroadcast();

        require(token == predicted, "launched at an unexpected address");
        console.log("Launched token  :", token);
        console.logBytes32(poolId);
    }

    function _load()
        internal
        view
        returns (GotonInPoolV4Factory.TokenMetadata memory meta, GotonInPoolV4Factory.TaxConfig memory tax)
    {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/script/official/token.json"));
        meta = GotonInPoolV4Factory.TokenMetadata({
            name: vm.parseJsonString(json, ".name"),
            symbol: vm.parseJsonString(json, ".symbol"),
            logo: vm.parseJsonString(json, ".logo"),
            description: vm.parseJsonString(json, ".description"),
            twitter: vm.parseJsonString(json, ".twitter"),
            telegram: vm.parseJsonString(json, ".telegram"),
            website: vm.parseJsonString(json, ".website")
        });
        require(bytes(meta.name).length > 0 && bytes(meta.symbol).length > 0, "fill name and symbol in token.json");
        require(bytes(meta.logo).length > 0, "fill an https logo URL in token.json");
        tax = GotonInPoolV4Factory.TaxConfig({
            buyTaxBps: uint16(vm.parseJsonUint(json, ".buyTaxBps")),
            sellTaxBps: uint16(vm.parseJsonUint(json, ".sellTaxBps")),
            holdersBps: uint16(vm.parseJsonUint(json, ".holdersBps")),
            burnBps: uint16(vm.parseJsonUint(json, ".burnBps")),
            creatorBps: uint16(vm.parseJsonUint(json, ".creatorBps")),
            liquidityBps: uint16(vm.parseJsonUint(json, ".liquidityBps"))
        });
    }
}
