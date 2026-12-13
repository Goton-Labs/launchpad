// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {VestingVault} from "../../src/core/VestingVault.sol";
import {IVestingVault} from "../../src/interfaces/core/IVestingVault.sol";

/// @dev Minimal launch token: balances, transfer, and no dividend tracker.
contract VestedTokenMock {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function rewardTracker() external pure returns (address) {
        return address(0);
    }
}

/// @dev Opens schedules as the launcher, moves time, and claims as beneficiaries and as strangers.
contract VestingHandler is Test {
    VestingVault public immutable vault;
    address public immutable stranger = makeAddr("stranger");
    VestedTokenMock[] public tokens;
    address[] public beneficiaries;
    uint256 public totalLocked;
    bool public strangerGotTokens;

    constructor(VestingVault _vault) {
        vault = _vault;
        for (uint256 i; i < 3; i++) {
            beneficiaries.push(makeAddr(string(abi.encodePacked("beneficiary", vm.toString(i)))));
        }
    }

    function open(uint256 amount, uint64 cliff, uint64 duration, uint256 beneficiarySeed) external {
        if (tokens.length >= 8) return;
        amount = bound(amount, 1, type(uint128).max);
        duration = uint64(bound(duration, vault.MIN_DURATION(), vault.MAX_DURATION()));
        cliff = uint64(bound(cliff, 0, duration));
        VestedTokenMock token = new VestedTokenMock();
        token.mint(address(vault), amount);
        vault.createSchedule(address(token), beneficiaries[beneficiarySeed % beneficiaries.length], amount, cliff, duration);
        tokens.push(token);
        totalLocked += amount;
    }

    function claim(uint256 idSeed) external {
        uint256 count = vault.scheduleCount();
        if (count == 0) return;
        uint256 id = idSeed % count + 1;
        vm.prank(vault.getSchedule(id).beneficiary);
        vault.claimVested(id);
    }

    function strangerClaims(uint256 idSeed) external {
        uint256 count = vault.scheduleCount();
        if (count == 0) return;
        uint256 id = idSeed % count + 1;
        vm.prank(stranger);
        try vault.claimVested(id) returns (uint256 amount) {
            if (amount > 0) strangerGotTokens = true;
        } catch {}
    }

    function warp(uint256 seconds_) external {
        vm.warp(block.timestamp + bound(seconds_, 1, 180 days));
    }

    function tokenCount() external view returns (uint256) {
        return tokens.length;
    }
}

/// GT-06: locked tokens only ever leave to their beneficiary, and never faster than the schedule.
contract VestingVaultInvariantTest is Test {
    VestingVault vault;
    VestingHandler handler;

    function setUp() public {
        vault = new VestingVault(address(this));
        handler = new VestingHandler(vault);
        vault.setLauncher(address(handler), true);
        targetContract(address(handler));
    }

    /// claimed <= vested <= total, and nothing vests before the cliff.
    function invariant_ClaimsNeverOutrunTheSchedule() public view {
        for (uint256 id = 1; id <= vault.scheduleCount(); id++) {
            IVestingVault.Schedule memory s = vault.getSchedule(id);
            uint256 vested = vault.vestedAmount(id);
            assertLe(s.claimed, vested, "claimed above vested");
            assertLe(vested, s.total, "vested above total");
            if (block.timestamp < s.start + s.cliff) assertEq(vested, 0, "vested before the cliff");
            if (block.timestamp >= s.start + s.duration) assertEq(vested, s.total, "not fully vested at the end");
        }
    }

    /// Every token is either still in the vault or with its schedule's beneficiary.
    function invariant_TokensOnlyLeaveToTheBeneficiary() public view {
        for (uint256 i; i < handler.tokenCount(); i++) {
            VestedTokenMock token = handler.tokens(i);
            IVestingVault.Schedule memory s = vault.getSchedule(vault.scheduleIdOf(address(token)));
            assertEq(token.balanceOf(s.beneficiary), s.claimed, "beneficiary got other than claimed");
            assertEq(token.balanceOf(address(vault)) + s.claimed, s.total, "tokens left the vault elsewhere");
        }
        assertFalse(handler.strangerGotTokens(), "a stranger claimed");
    }
}
