// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GotonReferralClaims} from "../../src/core/GotonReferralClaims.sol";

/// @dev Monthly cycles: fund, publish a growing cumulative tree of four referrers (as sorted
///      pairs, so each proof is one sibling plus the other pair's hash), claim, pause and
///      withdraw surplus, plus claims and admin calls from strangers.
contract ClaimsHandler is Test {
    GotonReferralClaims public immutable claims;
    address public immutable safe;
    address[4] public accounts;
    uint256[4] public cumulative;
    bytes32[4] private _leaves;

    uint256 public paidOut;
    uint256 public withdrawn;
    uint256 public funded;
    bool public strangerSucceeded;

    constructor(GotonReferralClaims _claims, address _safe) {
        claims = _claims;
        safe = _safe;
        for (uint256 i; i < 4; i++) {
            accounts[i] = address(uint160(0xA000 + i));
        }
    }

    function fund(uint256 amount) external {
        amount = bound(amount, 0, 50 ether);
        vm.deal(address(this), amount);
        (bool ok,) = address(claims).call{value: amount}("");
        require(ok);
        funded += amount;
    }

    function publish(uint256[4] memory increases) external {
        uint256 total;
        for (uint256 i; i < 4; i++) {
            cumulative[i] += bound(increases[i], 0, 5 ether);
            total += cumulative[i];
            _leaves[i] = keccak256(bytes.concat(keccak256(abi.encode(accounts[i], cumulative[i]))));
        }
        bytes32 root = _pair(_pair(_leaves[0], _leaves[1]), _pair(_leaves[2], _leaves[3]));
        vm.prank(safe);
        try claims.setRoot(root, total, "") {}
            catch {
            // Underfunded: the month is published once funds arrive.
        }
    }

    function claim(uint256 index) external {
        index = bound(index, 0, 3);
        bytes32[] memory proof = new bytes32[](2);
        uint256 sibling = index ^ 1;
        proof[0] = _leaves[sibling];
        proof[1] = index < 2 ? _pair(_leaves[2], _leaves[3]) : _pair(_leaves[0], _leaves[1]);
        uint256 before = accounts[index].balance;
        vm.prank(accounts[index]);
        try claims.claim(cumulative[index], proof) returns (uint256 amount) {
            paidOut += amount;
            assertEq(accounts[index].balance - before, amount);
        } catch {}
    }

    function withdraw(uint256 amount) external {
        amount = bound(amount, 0, claims.surplus());
        vm.prank(safe);
        claims.withdrawSurplus(payable(safe), amount);
        withdrawn += amount;
    }

    function pause(bool on) external {
        vm.prank(safe);
        claims.setPaused(on);
    }

    function stranger(uint256 amount) external {
        address s = address(0xBAD);
        vm.startPrank(s);
        try claims.withdrawSurplus(payable(s), bound(amount, 0, address(claims).balance)) {
            strangerSucceeded = true;
        } catch {}
        try claims.setRoot(bytes32(amount), 0, "") {
            strangerSucceeded = true;
        } catch {}
        // A stranger replaying any referrer's leaf and proof must get nothing.
        bytes32[] memory proof = new bytes32[](2);
        proof[0] = _leaves[1];
        proof[1] = _pair(_leaves[2], _leaves[3]);
        try claims.claim(cumulative[0], proof) {
            strangerSucceeded = true;
        } catch {}
        vm.stopPrank();
    }

    function _pair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }
}

/// Referral claims stay solvent: the contract always holds what it owes, pays out no more than
/// the published tree, and only the owner moves surplus.
contract GotonReferralClaimsInvariantTest is Test {
    GotonReferralClaims claims;
    ClaimsHandler handler;
    address safe = makeAddr("safe");

    function setUp() public {
        claims = new GotonReferralClaims(safe);
        handler = new ClaimsHandler(claims, safe);
        targetContract(address(handler));
    }

    function invariant_AlwaysHoldsWhatItOwes() public view {
        assertGe(address(claims).balance, claims.outstanding());
    }

    function invariant_PaysNoMoreThanTheTree() public view {
        assertLe(claims.totalClaimed(), claims.totalCumulative());
        assertEq(claims.totalClaimed(), handler.paidOut());
        for (uint256 i; i < 4; i++) {
            assertLe(claims.claimed(handler.accounts(i)), handler.cumulative(i));
        }
    }

    function invariant_FundsAreConserved() public view {
        assertEq(address(claims).balance, handler.funded() - handler.paidOut() - handler.withdrawn());
    }

    function invariant_OnlyTheOwnerAdministers() public view {
        assertFalse(handler.strangerSucceeded());
    }
}
