// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GotonV4Hook} from "../../src/core/GotonV4Hook.sol";

/// Pause bounds of GotonV4Hook; pausing never touches the PoolManager, so none is needed.
contract GotonV4HookPauseTest is Test {
    address constant HOOK_ADDRESS = 0xC0fFEE00000000000000000000000000000020cc;

    GotonV4Hook hook;
    address guardian = makeAddr("guardian");

    function setUp() public {
        deployCodeTo("GotonV4Hook.sol:GotonV4Hook", abi.encode(makeAddr("poolManager"), address(this)), HOOK_ADDRESS);
        hook = GotonV4Hook(HOOK_ADDRESS);
        hook.setGuardian(guardian);
    }

    function test_PauseLastsAtMostPauseMax() public {
        vm.prank(guardian);
        hook.pause();
        assertEq(hook.pausedUntil(), block.timestamp + hook.PAUSE_MAX());
        assertEq(hook.nextPauseAt(), hook.pausedUntil() + hook.PAUSE_COOLDOWN());
    }

    function test_RevertWhen_PauseIsExtendedWhilePaused() public {
        hook.pause();
        vm.warp(block.timestamp + hook.PAUSE_MAX() - 1);
        vm.prank(guardian);
        vm.expectRevert(GotonV4Hook.PauseCooldown.selector);
        hook.pause();
    }

    function test_RevertWhen_PauseChainsRightAfterItLapses() public {
        hook.pause();
        vm.warp(block.timestamp + hook.PAUSE_MAX());
        vm.expectRevert(GotonV4Hook.PauseCooldown.selector);
        hook.pause();
    }

    function test_RevertWhen_UnpauseAndPauseAgainToReset() public {
        hook.pause();
        hook.unpause();
        assertEq(hook.pausedUntil(), 0);
        vm.expectRevert(GotonV4Hook.PauseCooldown.selector);
        hook.pause();
    }

    function test_PausesAgainAfterTheCooldown() public {
        hook.pause();
        uint256 next = hook.nextPauseAt();
        vm.warp(next);
        vm.prank(guardian);
        hook.pause();
        assertEq(hook.pausedUntil(), next + hook.PAUSE_MAX());
    }

    function testFuzz_DailyPauseAttemptsSucceedOnlyOncePerCycle(uint8 days_) public {
        // Trying every day, a pause starts at most once per PAUSE_MAX + PAUSE_COOLDOWN (6 days).
        uint256 n = uint256(days_) % 60;
        uint256 started;
        // A local clock: under via-IR, block.timestamp read in a loop may not see vm.warp.
        uint256 t = block.timestamp;
        for (uint256 i; i < n; i++) {
            try hook.pause() {
                started++;
            } catch {}
            t += 1 days;
            vm.warp(t);
        }
        uint256 cycleDays = (hook.PAUSE_MAX() + hook.PAUSE_COOLDOWN()) / 1 days;
        assertEq(started, n == 0 ? 0 : (n - 1) / cycleDays + 1);
    }

    function test_RevertWhen_StrangerPauses() public {
        vm.prank(makeAddr("stranger"));
        vm.expectRevert(GotonV4Hook.Unauthorized.selector);
        hook.pause();
    }
}
