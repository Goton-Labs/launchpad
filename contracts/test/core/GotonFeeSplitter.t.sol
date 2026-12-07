// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GotonFeeSplitter} from "../../src/core/GotonFeeSplitter.sol";
import {LaunchpadToken} from "../../src/core/LaunchpadToken.sol";
import {ILaunchpadToken} from "../../src/interfaces/ILaunchpadToken.sol";

/// @dev Native-quote splitter driven directly by this test (acting as hook and factory).
contract GotonFeeSplitterTest is Test {
    LaunchpadToken token;
    GotonFeeSplitter splitter;

    address pool = makeAddr("poolManager");
    address payable treasury = payable(makeAddr("treasury"));
    address buyback = makeAddr("buyback");
    address liquidity = makeAddr("liquidity");
    address creator = makeAddr("creator");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address community = makeAddr("community");

    function setUp() public {
        token = new LaunchpadToken();
        token.initialize("T", "T", "", "", ILaunchpadToken.Socials("", "", "", "", ""), creator, address(0), address(this));
        splitter = new GotonFeeSplitter(
            GotonFeeSplitter.Config({
                token: address(token),
                quoteAsset: address(0),
                hook: address(this),
                factory: address(this),
                poolManager: pool,
                excluded: address(0),
                treasury: treasury,
                buybackVault: buyback,
                liquidityVault: liquidity,
                creator: creator
            }),
            GotonFeeSplitter.Split({protocolBps: 3_000, holdersBps: 5_000, burnBps: 1_000, creatorBps: 3_000, liquidityBps: 1_000})
        );
        token.setRewardTracker(address(splitter));

        // 80% of supply sits in the pool (non-circulating); alice and bob share the rest.
        uint256 supply = token.totalSupply();
        token.transfer(pool, (supply * 80) / 100);
        token.transfer(alice, (supply * 15) / 100);
        token.transfer(bob, (supply * 5) / 100);
    }

    function _distribute(uint256 amount) internal {
        vm.deal(address(this), amount);
        (bool ok,) = address(splitter).call{value: amount}("");
        require(ok);
        splitter.distributeFees(amount);
    }

    /// A taxed transfer credits the tax recipient too: without its own checkpoint first, it could
    /// claim dividends streamed before it held any of those tokens.
    function test_TaxRecipientEarnsNothingFromBeforeItsTax() public {
        token.setInitialTaxConfig(0, 1_000, community);
        token.setLiquidityPool(pool);
        vm.roll(block.number + 10);

        _distribute(10 ether);
        vm.warp(block.timestamp + 1 days); // the 3.5 ETH holder share has fully streamed

        uint256 sold = token.balanceOf(bob) / 2;
        vm.prank(bob);
        token.transfer(pool, sold); // a sell: 10% goes to the community wallet
        assertEq(token.balanceOf(community), sold / 10);
        assertEq(splitter.claimable(community), 0, "no dividends from before it held the tax");

        // What alice and bob earned is still all there for them.
        assertApproxEqAbs(splitter.claimable(alice) + splitter.claimable(bob), 3.5 ether, 1e6);
    }

    function test_SplitsProtocolFirstThenRemainder() public {
        _distribute(10 ether);
        assertEq(splitter.protocolAccrued(), 3 ether, "30% protocol, released later");
        assertEq(treasury.balance, 0, "nothing is pushed during a swap");
        assertEq(splitter.buybackAccrued(), 0.7 ether, "10% of 7 ETH, held for the TWAP buyback");
        assertEq(buyback.balance, 0);
        assertEq(splitter.liquidityAccrued(), 0.7 ether, "10% of 7 ETH");
        assertEq(liquidity.balance, 0);
        assertEq(splitter.creatorAccrued(), 2.1 ether, "30% of 7 ETH, pulled later");
        assertEq(splitter.totalStreamed(), 3.5 ether, "50% of 7 ETH streams to holders");
    }

    function test_ProtocolAndLiquidityShares_ReleasedByAnyone() public {
        _distribute(10 ether);
        vm.prank(address(0xBEEF));
        assertEq(splitter.releaseProtocolFees(), 3 ether);
        assertEq(treasury.balance, 3 ether);
        assertEq(splitter.protocolAccrued(), 0);

        vm.prank(address(0xBEEF));
        assertEq(splitter.releaseLiquidityFees(), 0.7 ether);
        assertEq(liquidity.balance, 0.7 ether);
        assertEq(splitter.releaseLiquidityFees(), 0, "nothing left to release");
    }

    /// A recipient that rejects payments (e.g. USDC-blocklisted on Arc) must not block swaps:
    /// fee distribution only books shares, and the failure stays in the release call.
    function test_RejectingTreasury_DoesNotBlockFeeDistribution() public {
        vm.etch(treasury, hex"5f5ffd"); // PUSH0 PUSH0 REVERT: rejects every call
        _distribute(10 ether);
        _distribute(5 ether);
        assertEq(splitter.protocolAccrued(), 4.5 ether);

        vm.expectRevert(GotonFeeSplitter.TransferFailed.selector);
        splitter.releaseProtocolFees();
        assertEq(splitter.protocolAccrued(), 4.5 ether, "share stays booked until it can be paid");
    }

    function test_DividendsStreamProRataToCirculatingHolders() public {
        _distribute(10 ether);
        assertEq(splitter.claimable(alice), 0, "nothing at t=0");
        vm.warp(block.timestamp + 12 hours);
        assertApproxEqRel(splitter.claimable(alice), 3.5 ether * 75 / 100 / 2, 1e12);
        vm.warp(block.timestamp + 2 days);
        assertApproxEqRel(splitter.claimable(alice), 3.5 ether * 75 / 100, 1e12);
        assertApproxEqRel(splitter.claimable(bob), 3.5 ether * 25 / 100, 1e12);
        assertEq(splitter.claimable(pool), 0, "pool liquidity never earns");

        uint256 owed = splitter.claimable(alice);
        vm.prank(alice);
        splitter.claim(address(0));
        assertEq(alice.balance, owed);
        assertEq(splitter.claimable(alice), 0);
    }

    function test_LateBuyerEarnsOnlyWhileHolding() public {
        _distribute(10 ether);
        vm.warp(block.timestamp + 2 days); // stream fully paid out to alice and bob

        address late = makeAddr("late");
        uint256 aliceBalance = token.balanceOf(alice);
        vm.prank(alice);
        token.transfer(late, aliceBalance);
        assertEq(splitter.claimable(late), 0, "no share of the finished stream");
        assertApproxEqRel(splitter.claimable(alice), 3.5 ether * 75 / 100, 1e12, "seller keeps what it earned");
    }

    function test_CreatorFeesArePulledAndRedirectable() public {
        _distribute(10 ether);

        vm.prank(alice);
        vm.expectRevert(GotonFeeSplitter.Unauthorized.selector);
        splitter.claimCreatorFees();

        vm.prank(creator);
        splitter.proposeCreatorRecipient(community);
        vm.expectRevert(GotonFeeSplitter.TimelockActive.selector);
        vm.prank(community);
        splitter.acceptCreatorRecipient();

        vm.warp(block.timestamp + 48 hours);
        vm.prank(community);
        splitter.acceptCreatorRecipient();
        assertEq(splitter.creatorRecipient(), community);

        vm.prank(community);
        splitter.claimCreatorFees();
        assertEq(community.balance, 2.1 ether);
        assertEq(creator.balance, 0);
    }

    function test_CreatorClaimedAddsUpEveryPayout() public {
        assertEq(splitter.creatorClaimed(), 0);
        _distribute(10 ether);
        vm.prank(creator);
        splitter.claimCreatorFees();
        assertEq(splitter.creatorClaimed(), 2.1 ether);

        vm.prank(creator);
        splitter.claimCreatorFees();
        assertEq(splitter.creatorClaimed(), 2.1 ether, "an empty claim adds nothing");

        _distribute(10 ether);
        vm.prank(creator);
        splitter.claimCreatorFees();
        assertEq(splitter.creatorClaimed(), 4.2 ether);
        assertEq(splitter.creatorAccrued(), 0);
        assertEq(creator.balance, 4.2 ether);
    }

    function test_CancelOnlyRemovesPendingRedirect() public {
        vm.prank(creator);
        vm.expectRevert(GotonFeeSplitter.NoPendingRecipient.selector);
        splitter.cancelCreatorRecipient();

        vm.prank(creator);
        splitter.proposeCreatorRecipient(community);
        vm.prank(creator);
        splitter.cancelCreatorRecipient();
        assertEq(splitter.creatorRecipient(), creator);
    }

    // --- recipient lock ---------------------------------------------------------------

    function test_CreatorCanLockTheRecipient() public {
        vm.prank(alice);
        vm.expectRevert(GotonFeeSplitter.Unauthorized.selector);
        splitter.lockCreatorRecipient();

        vm.prank(creator);
        splitter.proposeCreatorRecipient(community);
        vm.prank(creator);
        splitter.lockCreatorRecipient();
        assertTrue(splitter.creatorRecipientLocked());
        assertEq(splitter.creatorRecipient(), creator, "locks the current recipient");
        assertEq(splitter.pendingCreatorRecipient(), address(0), "and drops the pending one");

        vm.startPrank(creator);
        vm.expectRevert(GotonFeeSplitter.RecipientLocked.selector);
        splitter.proposeCreatorRecipient(community);
        vm.expectRevert(GotonFeeSplitter.RecipientLocked.selector);
        splitter.lockCreatorRecipient();
        vm.stopPrank();
    }

    function test_LockAfterACommunityRedirect() public {
        _distribute(10 ether);
        vm.prank(creator);
        splitter.proposeCreatorRecipient(community);
        vm.warp(block.timestamp + 48 hours);
        vm.prank(community);
        splitter.acceptCreatorRecipient();
        vm.prank(creator);
        splitter.lockCreatorRecipient();

        // The creator can still trigger a claim, but it pays the community.
        vm.prank(creator);
        splitter.claimCreatorFees();
        assertEq(community.balance, 2.1 ether);
        assertEq(creator.balance, 0);
    }

    function test_OnlyHookOrFactoryDistribute() public {
        vm.prank(alice);
        vm.expectRevert(GotonFeeSplitter.Unauthorized.selector);
        splitter.distributeFees(1);
    }

    function test_OnlyTokenCheckpoints() public {
        vm.expectRevert(GotonFeeSplitter.Unauthorized.selector);
        splitter.setShare(alice, bob, 1);
    }

    receive() external payable {}

    function test_OnlyBuybackVaultReleasesBurnShare() public {
        _distribute(10 ether);
        vm.prank(alice);
        vm.expectRevert(GotonFeeSplitter.Unauthorized.selector);
        splitter.releaseBuyback();

        vm.prank(buyback);
        assertEq(splitter.releaseBuyback(), 0.7 ether);
        assertEq(buyback.balance, 0.7 ether);
        assertEq(splitter.buybackAccrued(), 0);
    }
}
