// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GotonReferralClaims} from "../../src/core/GotonReferralClaims.sol";

/// @dev Builds OpenZeppelin StandardMerkleTree-compatible roots and proofs for small trees.
library TestMerkle {
    function leaf(address account, uint256 amount) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(account, amount))));
    }

    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    /// Root of a tree whose levels pair neighbours and carry an odd last node up.
    function root(bytes32[] memory leaves) internal pure returns (bytes32) {
        bytes32[] memory level = leaves;
        while (level.length > 1) {
            bytes32[] memory next = new bytes32[]((level.length + 1) / 2);
            for (uint256 i; i < level.length; i += 2) {
                next[i / 2] = i + 1 < level.length ? hashPair(level[i], level[i + 1]) : level[i];
            }
            level = next;
        }
        return level[0];
    }

    function proof(bytes32[] memory leaves, uint256 index) internal pure returns (bytes32[] memory) {
        bytes32[] memory out = new bytes32[](8);
        uint256 n;
        bytes32[] memory level = leaves;
        while (level.length > 1) {
            uint256 sibling = index ^ 1;
            if (sibling < level.length) out[n++] = level[sibling];
            bytes32[] memory next = new bytes32[]((level.length + 1) / 2);
            for (uint256 i; i < level.length; i += 2) {
                next[i / 2] = i + 1 < level.length ? hashPair(level[i], level[i + 1]) : level[i];
            }
            level = next;
            index /= 2;
        }
        bytes32[] memory p = new bytes32[](n);
        for (uint256 i; i < n; i++) {
            p[i] = out[i];
        }
        return p;
    }
}

contract ReenteringReferrer {
    GotonReferralClaims public claims;
    bytes32[] public proof;
    uint256 public amount;
    bool public reentered;

    function arm(GotonReferralClaims _claims, uint256 _amount, bytes32[] memory _proof) external {
        claims = _claims;
        amount = _amount;
        proof = _proof;
    }

    function start() external {
        claims.claim(amount, proof);
    }

    receive() external payable {
        if (reentered) return;
        reentered = true;
        claims.claim(amount, proof);
    }
}

contract GotonReferralClaimsTest is Test {
    GotonReferralClaims claims;
    address safe = makeAddr("safe");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");

    function setUp() public {
        claims = new GotonReferralClaims(safe);
    }

    function _tree(address[] memory accounts, uint256[] memory amounts)
        internal
        pure
        returns (bytes32[] memory leaves, bytes32 root, uint256 total)
    {
        leaves = new bytes32[](accounts.length);
        for (uint256 i; i < accounts.length; i++) {
            leaves[i] = TestMerkle.leaf(accounts[i], amounts[i]);
            total += amounts[i];
        }
        root = TestMerkle.root(leaves);
    }

    function _three(uint256 a, uint256 b, uint256 c)
        internal
        view
        returns (address[] memory accounts, uint256[] memory amounts)
    {
        accounts = new address[](3);
        amounts = new uint256[](3);
        (accounts[0], accounts[1], accounts[2]) = (alice, bob, carol);
        (amounts[0], amounts[1], amounts[2]) = (a, b, c);
    }

    function _claimAs(address account, uint256 amount, bytes32[] memory proof) internal returns (uint256) {
        vm.prank(account);
        return claims.claim(amount, proof);
    }

    function _fund(uint256 amount) internal {
        vm.deal(safe, amount);
        vm.prank(safe);
        (bool ok,) = address(claims).call{value: amount}("");
        assertTrue(ok);
    }

    function _publish(address[] memory accounts, uint256[] memory amounts) internal returns (bytes32[] memory) {
        (bytes32[] memory leaves, bytes32 root, uint256 total) = _tree(accounts, amounts);
        vm.prank(safe);
        claims.setRoot(root, total, "ipfs://tree");
        return leaves;
    }

    function test_ClaimPaysTheAccountItsAmount() public {
        (address[] memory accounts, uint256[] memory amounts) = _three(1 ether, 2 ether, 3 ether);
        _fund(6 ether);
        bytes32[] memory leaves = _publish(accounts, amounts);

        uint256 paid = _claimAs(bob, 2 ether, TestMerkle.proof(leaves, 1));
        assertEq(paid, 2 ether);
        assertEq(bob.balance, 2 ether);
        assertEq(claims.claimed(bob), 2 ether);
        assertEq(claims.totalClaimed(), 2 ether);
        assertEq(claims.outstanding(), 4 ether);
        assertEq(claims.epoch(), 1);
    }

    function test_CannotClaimTwiceOrWithAWrongAmountOrProof() public {
        (address[] memory accounts, uint256[] memory amounts) = _three(1 ether, 2 ether, 3 ether);
        _fund(6 ether);
        bytes32[] memory leaves = _publish(accounts, amounts);

        _claimAs(alice, 1 ether, TestMerkle.proof(leaves, 0));
        vm.expectRevert(GotonReferralClaims.NothingToClaim.selector);
        _claimAs(alice, 1 ether, TestMerkle.proof(leaves, 0));

        bytes32[] memory bobProof = TestMerkle.proof(leaves, 1);
        vm.expectRevert(GotonReferralClaims.InvalidProof.selector);
        _claimAs(bob, 3 ether, bobProof);
        vm.expectRevert(GotonReferralClaims.InvalidProof.selector);
        _claimAs(carol, 2 ether, bobProof);
    }

    /// Only the account's own wallet can claim: anyone else with its proof gets nothing.
    function test_OnlyTheAccountItselfCanClaim() public {
        (address[] memory accounts, uint256[] memory amounts) = _three(1 ether, 2 ether, 3 ether);
        _fund(6 ether);
        bytes32[] memory leaves = _publish(accounts, amounts);
        bytes32[] memory aliceProof = TestMerkle.proof(leaves, 0);

        for (uint256 i; i < 3; i++) {
            address thief = i == 0 ? bob : i == 1 ? carol : makeAddr("thief");
            vm.expectRevert(GotonReferralClaims.InvalidProof.selector);
            _claimAs(thief, 1 ether, aliceProof);
        }
        assertEq(claims.claimed(alice), 0);
        assertEq(address(claims).balance, 6 ether);

        assertEq(_claimAs(alice, 1 ether, aliceProof), 1 ether);
        assertEq(alice.balance, 1 ether);
    }

    function test_CumulativeRootsPayOnlyTheIncrease() public {
        (address[] memory accounts, uint256[] memory amounts) = _three(1 ether, 2 ether, 3 ether);
        _fund(6 ether);
        bytes32[] memory leaves = _publish(accounts, amounts);
        _claimAs(alice, 1 ether, TestMerkle.proof(leaves, 0));

        // Month two: alice earned 0.5 more, bob never claimed and earned 1 more.
        (accounts, amounts) = _three(1.5 ether, 3 ether, 3 ether);
        _fund(1.5 ether);
        leaves = _publish(accounts, amounts);
        assertEq(claims.epoch(), 2);

        assertEq(_claimAs(alice, 1.5 ether, TestMerkle.proof(leaves, 0)), 0.5 ether);
        assertEq(_claimAs(bob, 3 ether, TestMerkle.proof(leaves, 1)), 3 ether);
        assertEq(alice.balance, 1.5 ether);
        assertEq(bob.balance, 3 ether);
        assertEq(claims.outstanding(), 3 ether);
        assertEq(address(claims).balance, 3 ether);
    }

    function test_RootRequiresFundsAndANonDecreasingTotal() public {
        (address[] memory accounts, uint256[] memory amounts) = _three(1 ether, 2 ether, 3 ether);
        (, bytes32 root, uint256 total) = _tree(accounts, amounts);
        _fund(5 ether);
        vm.prank(safe);
        vm.expectRevert(abi.encodeWithSelector(GotonReferralClaims.Underfunded.selector, 6 ether, 5 ether));
        claims.setRoot(root, total, "");

        _fund(1 ether);
        vm.prank(safe);
        claims.setRoot(root, total, "");

        vm.prank(safe);
        vm.expectRevert(GotonReferralClaims.TotalDecreased.selector);
        claims.setRoot(bytes32(uint256(1)), total - 1, "");
    }

    function test_OnlyTheOwnerPublishesPausesAndWithdraws() public {
        vm.startPrank(alice);
        vm.expectRevert(GotonReferralClaims.Unauthorized.selector);
        claims.setRoot(bytes32(0), 0, "");
        vm.expectRevert(GotonReferralClaims.Unauthorized.selector);
        claims.setPaused(true);
        vm.expectRevert(GotonReferralClaims.Unauthorized.selector);
        claims.withdrawSurplus(payable(alice), 0);
        vm.expectRevert(GotonReferralClaims.Unauthorized.selector);
        claims.transferOwnership(alice);
        vm.stopPrank();
    }

    function test_WithdrawOnlyTheSurplus() public {
        (address[] memory accounts, uint256[] memory amounts) = _three(1 ether, 2 ether, 3 ether);
        _fund(10 ether);
        bytes32[] memory leaves = _publish(accounts, amounts);
        assertEq(claims.surplus(), 4 ether);

        vm.prank(safe);
        vm.expectRevert(abi.encodeWithSelector(GotonReferralClaims.ExceedsSurplus.selector, 4 ether));
        claims.withdrawSurplus(payable(safe), 4 ether + 1);

        vm.prank(safe);
        claims.withdrawSurplus(payable(safe), 4 ether);
        assertEq(claims.surplus(), 0);

        // Everything owed is still claimable.
        _claimAs(alice, 1 ether, TestMerkle.proof(leaves, 0));
        _claimAs(bob, 2 ether, TestMerkle.proof(leaves, 1));
        _claimAs(carol, 3 ether, TestMerkle.proof(leaves, 2));
        assertEq(address(claims).balance, 0);
    }

    function test_PauseStopsClaimsButKeepsFundsLocked() public {
        (address[] memory accounts, uint256[] memory amounts) = _three(1 ether, 2 ether, 3 ether);
        _fund(6 ether);
        bytes32[] memory leaves = _publish(accounts, amounts);
        vm.prank(safe);
        claims.setPaused(true);

        vm.expectRevert(GotonReferralClaims.ClaimsPaused.selector);
        _claimAs(alice, 1 ether, TestMerkle.proof(leaves, 0));
        assertEq(claims.surplus(), 0);

        vm.prank(safe);
        claims.setPaused(false);
        _claimAs(alice, 1 ether, TestMerkle.proof(leaves, 0));
    }

    function test_ReentrantClaimPaysOnce() public {
        ReenteringReferrer attacker = new ReenteringReferrer();
        address[] memory accounts = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        (accounts[0], accounts[1]) = (address(attacker), alice);
        (amounts[0], amounts[1]) = (1 ether, 1 ether);
        _fund(2 ether);
        bytes32[] memory leaves = _publish(accounts, amounts);
        attacker.arm(claims, 1 ether, TestMerkle.proof(leaves, 0));

        vm.expectRevert(GotonReferralClaims.TransferFailed.selector);
        attacker.start();
        assertEq(address(attacker).balance, 0);
        assertEq(claims.claimed(address(attacker)), 0);
    }

    function test_TwoStepOwnership() public {
        vm.prank(safe);
        claims.transferOwnership(bob);
        assertEq(claims.owner(), safe);
        vm.prank(alice);
        vm.expectRevert(GotonReferralClaims.Unauthorized.selector);
        claims.acceptOwnership();
        vm.prank(bob);
        claims.acceptOwnership();
        assertEq(claims.owner(), bob);
        assertEq(claims.pendingOwner(), address(0));
    }

    /// Any split of a funded tree can be claimed in full, and never beyond it.
    function testFuzz_ClaimsNeverExceedTheTree(uint96 a, uint96 b, uint96 c, uint96 extra) public {
        (address[] memory accounts, uint256[] memory amounts) = _three(uint256(a) + 1, uint256(b) + 1, uint256(c) + 1);
        uint256 total = uint256(a) + b + c + 3;
        _fund(total + extra);
        bytes32[] memory leaves = _publish(accounts, amounts);
        for (uint256 i; i < 3; i++) {
            _claimAs(accounts[i], amounts[i], TestMerkle.proof(leaves, i));
        }
        assertEq(claims.totalClaimed(), total);
        assertEq(address(claims).balance, extra);
        assertEq(claims.surplus(), extra);
    }
}
