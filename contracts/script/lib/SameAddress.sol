// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {LaunchpadToken} from "../../src/core/LaunchpadToken.sol";

interface ICreateX {
    function deployCreate3(bytes32 salt, bytes memory initCode) external payable returns (address newContract);
    function computeCreate3Address(bytes32 salt) external view returns (address computedAddress);
}

/**
 * @title SameAddress
 * @notice Deploys a launch factory through CreateX CREATE3 so it lands at the same address on every
 *         chain, whatever its constructor arguments (ADR 006). Tokens are CREATE2 children of the
 *         factory, so the same factory address gives a creator the same token address everywhere.
 *
 * The salt is permissioned: its first 20 bytes are the deployer and byte 21 is 0x00 (no chain id),
 * so only the deployer can take the address, and it takes the same one on every chain. Bump TAG to
 * deploy a new generation of factories.
 */
library SameAddress {
    address internal constant CREATEX = 0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed;
    bytes11 internal constant TAG = "goton.fac.1";
    /// @dev keccak256(type(LaunchpadToken).creationCode). A different hash on some chain's build
    ///      would give different token addresses there, so the deploy stops instead.
    bytes32 internal constant TOKEN_INIT_CODE_HASH = 0x15c0a686b06b9a30fd80afa7d6f89211e77ebeff5357ae88553baade1b1874b3; // gitleaks:allow (public bytecode hash)

    function salt(address deployer) internal pure returns (bytes32) {
        return bytes32(abi.encodePacked(deployer, bytes1(0x00), TAG));
    }

    function predict(address deployer) internal view returns (address) {
        bytes32 guarded = keccak256(abi.encode(bytes32(uint256(uint160(deployer))), salt(deployer)));
        return ICreateX(CREATEX).computeCreate3Address(guarded);
    }

    /// @dev Must run inside the deployer's broadcast: CreateX checks msg.sender against the salt.
    function deploy(address deployer, bytes memory initCode) internal returns (address factory) {
        require(CREATEX.code.length > 0, "CreateX is not deployed on this chain");
        require(keccak256(type(LaunchpadToken).creationCode) == TOKEN_INIT_CODE_HASH, "LaunchpadToken bytecode changed");
        address predicted = predict(deployer);
        require(predicted.code.length == 0, "factory address already taken: bump SameAddress.TAG");
        factory = ICreateX(CREATEX).deployCreate3(salt(deployer), initCode);
        require(factory == predicted, "factory landed at an unexpected address");
    }
}
