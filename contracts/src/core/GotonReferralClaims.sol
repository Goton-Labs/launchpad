// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

/**
 * @title GotonReferralClaims
 * @notice Referral rewards claims (ADR 004, phase 2). One contract per chain, paying the chain's
 *         native currency (ETH on Robinhood Chain, USDC on Arc).
 *
 *   - Each month the owner (the team Safe) publishes a Merkle root of every referrer's
 *     cumulative reward to date, after reviewing the top referrers for wash trading and shared
 *     funding sources. Leaves follow OpenZeppelin's StandardMerkleTree for ['address','uint256']:
 *     keccak256(bytes.concat(keccak256(abi.encode(account, cumulativeAmount)))).
 *   - A referrer claims with a proof from its own wallet; the contract pays that wallet the
 *     difference between its cumulative amount and what it was already paid. Amounts only grow,
 *     so a missed month is claimed with the next root.
 *   - A root is accepted only if the contract already holds enough to pay every unclaimed amount
 *     under it, and the published total never decreases. The owner can withdraw only the surplus
 *     above what is owed, so funds allocated to referrers cannot be taken back.
 *   - The owner can pause claims (for example while a wrong root is replaced); a pause never
 *     unlocks allocated funds.
 */
contract GotonReferralClaims {
    address public owner;
    address public pendingOwner;

    /// @notice Root of the current cumulative-rewards tree.
    bytes32 public merkleRoot;
    /// @notice Sum of every cumulative amount in the current tree.
    uint256 public totalCumulative;
    /// @notice Sum of everything paid out so far.
    uint256 public totalClaimed;
    /// @notice Increments with every root; lets the API and UI tell which tree is live.
    uint64 public epoch;
    bool public paused;

    /// @notice Amount already paid to each account.
    mapping(address => uint256) public claimed;

    uint256 private _locked;

    event RootUpdated(uint64 indexed epoch, bytes32 root, uint256 totalCumulative, string uri);
    event Claimed(address indexed account, uint256 amount, uint256 cumulativeAmount, uint64 indexed epoch);
    event Funded(address indexed from, uint256 amount);
    event SurplusWithdrawn(address indexed to, uint256 amount);
    event PausedSet(bool paused);
    event OwnershipTransferProposed(address indexed proposed);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    error Unauthorized();
    error ZeroAddress();
    error ClaimsPaused();
    error InvalidProof();
    error NothingToClaim();
    error Underfunded(uint256 needed, uint256 available);
    error TotalDecreased();
    error ExceedsSurplus(uint256 surplus);
    error TransferFailed();
    error Reentrancy();

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    modifier nonReentrant() {
        if (_locked == 1) revert Reentrancy();
        _locked = 1;
        _;
        _locked = 0;
    }

    constructor(address _owner) {
        if (_owner == address(0)) revert ZeroAddress();
        owner = _owner;
        emit OwnershipTransferred(address(0), _owner);
    }

    /// @notice Funding: protocol fees sent by the Safe or the fee recipient.
    receive() external payable {
        emit Funded(msg.sender, msg.value);
    }

    // ---------------------------------------------------------------------------
    // Claims
    // ---------------------------------------------------------------------------

    /**
     * @notice Pays the caller everything it is owed under the current root. Only the referrer's
     *         own wallet can claim: the leaf is checked against msg.sender and the payment goes
     *         to msg.sender, so no one else can claim, redirect or trigger it.
     * @param cumulativeAmount The caller's cumulative reward in the current tree.
     * @param proof Merkle proof of the leaf (msg.sender, cumulativeAmount).
     * @return amount What was paid now.
     */
    function claim(uint256 cumulativeAmount, bytes32[] calldata proof) external nonReentrant returns (uint256 amount) {
        if (paused) revert ClaimsPaused();
        address account = msg.sender;
        if (!_verify(proof, merkleRoot, _leaf(account, cumulativeAmount))) revert InvalidProof();
        uint256 already = claimed[account];
        if (cumulativeAmount <= already) revert NothingToClaim();
        amount = cumulativeAmount - already;

        claimed[account] = cumulativeAmount;
        totalClaimed += amount;
        emit Claimed(account, amount, cumulativeAmount, epoch);

        (bool ok,) = account.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    /// @notice What `account` would receive by claiming with `cumulativeAmount` now (no proof check).
    function claimable(address account, uint256 cumulativeAmount) external view returns (uint256) {
        uint256 already = claimed[account];
        return cumulativeAmount > already ? cumulativeAmount - already : 0;
    }

    /// @notice Unclaimed amount the contract owes under the current root.
    function outstanding() public view returns (uint256) {
        return totalCumulative - totalClaimed;
    }

    /// @notice Balance above what is owed; the only part the owner can withdraw.
    function surplus() public view returns (uint256) {
        uint256 owed = outstanding();
        uint256 balance = address(this).balance;
        return balance > owed ? balance - owed : 0;
    }

    // ---------------------------------------------------------------------------
    // Owner (team Safe)
    // ---------------------------------------------------------------------------

    /**
     * @notice Publishes a new cumulative-rewards root.
     * @param root Merkle root of (account, cumulativeAmount) leaves.
     * @param newTotalCumulative Sum of every cumulative amount in the tree. Never below the
     *        previous total; the contract must already hold `newTotalCumulative - totalClaimed`.
     * @param uri Where the full tree is published (for anyone to verify their amount).
     */
    function setRoot(bytes32 root, uint256 newTotalCumulative, string calldata uri) external onlyOwner {
        if (newTotalCumulative < totalCumulative) revert TotalDecreased();
        uint256 needed = newTotalCumulative - totalClaimed;
        if (address(this).balance < needed) revert Underfunded(needed, address(this).balance);
        merkleRoot = root;
        totalCumulative = newTotalCumulative;
        uint64 next = epoch + 1;
        epoch = next;
        emit RootUpdated(next, root, newTotalCumulative, uri);
    }

    function setPaused(bool _paused) external onlyOwner {
        paused = _paused;
        emit PausedSet(_paused);
    }

    /// @notice Withdraws funds above what referrers are owed.
    function withdrawSurplus(address payable to, uint256 amount) external onlyOwner nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        uint256 available = surplus();
        if (amount > available) revert ExceedsSurplus(available);
        emit SurplusWithdrawn(to, amount);
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferProposed(newOwner);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert Unauthorized();
        emit OwnershipTransferred(owner, msg.sender);
        owner = msg.sender;
        pendingOwner = address(0);
    }

    // ---------------------------------------------------------------------------
    // Merkle
    // ---------------------------------------------------------------------------

    function _leaf(address account, uint256 cumulativeAmount) private pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(account, cumulativeAmount))));
    }

    /// @dev OpenZeppelin MerkleProof.verify: pairs are hashed in sorted order.
    function _verify(bytes32[] calldata proof, bytes32 root, bytes32 leaf) private pure returns (bool) {
        bytes32 hash = leaf;
        for (uint256 i; i < proof.length; i++) {
            bytes32 sibling = proof[i];
            hash = hash < sibling
                ? keccak256(abi.encodePacked(hash, sibling))
                : keccak256(abi.encodePacked(sibling, hash));
        }
        return hash == root;
    }
}
