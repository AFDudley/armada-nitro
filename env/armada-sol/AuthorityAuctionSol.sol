// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.31;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract AuthorityAuctionSol {
    error invalidPaymentToken();
    error invalidTreasury();
    error invalidDuration();
    error emptyAuthorityHash();
    error authorityAlreadyOwned();
    error auctionAlreadyOpen();
    error emptyCommitHash();
    error auctionNotFound();
    error auctionNotOpen();
    error auctionNotSettled();
    error commitPhaseClosed();
    error revealPhaseNotStarted();
    error revealPhaseClosed();
    error revealPhaseNotEnded();
    error bidBelowMinimum();
    error bidAlreadyCommitted();
    error bidNotCommitted();
    error bidNotRevealed();
    error bidNotForfeitable();
    error invalidReveal();
    error alreadyRefunded();
    error notAuthorityOwner();
    error invalidOwner();
    error subAuthorityAlreadyOwned();
    error tokenRejected();
    error arithmetic();
    event AuctionOpened(bytes32 indexed authorityHash, uint256 indexed round, uint256 commitsEndTime, uint256 revealsEndTime);
    event BidCommitted(bytes32 indexed authorityHash, uint256 indexed round, address indexed bidder, bytes32 commitHash);
    event BidRevealed(bytes32 indexed authorityHash, uint256 indexed round, address indexed bidder, uint256 bidAmount);
    event AuctionSettled(bytes32 indexed authorityHash, uint256 indexed round, address indexed winner, uint256 winningPrice);
    event BidRefunded(bytes32 indexed authorityHash, uint256 indexed round, address indexed bidder, uint256 amount);
    event UnrevealedForfeited(bytes32 indexed authorityHash, uint256 indexed round, address indexed bidder, uint256 amount);
    event AuthorityTransferred(bytes32 indexed authorityHash, address indexed prevOwner, address indexed newOwner);
    event SubAuthorityDelegated(bytes32 indexed parentHash, bytes32 indexed subHash, address indexed subOwner);
    enum AuctionPhase { none, open, settled }
    enum BidStatus { none, committed, revealed }
    enum RefundStatus { pending, refunded }
    struct AuctionState {
        AuctionPhase phase;
        uint256 commitsEndTime;
        uint256 revealsEndTime;
        address highestBidder;
        uint256 highestBid;
        uint256 secondHighestBid;
        uint256 revealedCount;
        uint256 winningPrice;
    }
    struct BidEntry {
        BidStatus status;
        bytes32 commitHash;
        uint256 bidAmount;
        uint256 escrowed;
        RefundStatus refunded;
    }
    bytes32 public constant BID_COMMIT_TYPEHASH = 0x04924ec70e17e436144b6f1a8fd0fba3d8cc6958f7673f55a5b64e4d4ee25a47;
    bytes32 public constant SUB_AUTHORITY_DOMAIN = 0x03feace024c1daa229c3c5911af35f83c51cd59de8344efc44c917f134926352;
    mapping(bytes32 => address) internal authorities;
    mapping(bytes32 => uint256) internal latestRound;
    mapping(bytes32 => AuctionState) internal auctions;
    mapping(bytes32 => BidEntry) internal bids;
    address internal immutable paymentToken;
    address internal immutable treasury;
    uint256 internal immutable commitDuration;
    uint256 internal immutable revealDuration;
    uint256 internal immutable commitFee;
    uint256 internal immutable revealFee;
    uint256 internal immutable minimumBid;

    constructor(address paymentToken_, address treasury_, uint256 commitDuration_, uint256 revealDuration_, uint256 commitFee_, uint256 revealFee_, uint256 minimumBid_) {
        paymentToken = paymentToken_;
        treasury = treasury_;
        commitDuration = commitDuration_;
        revealDuration = revealDuration_;
        commitFee = commitFee_;
        revealFee = revealFee_;
        minimumBid = minimumBid_;
        if (!((paymentToken != address(0)))) revert invalidPaymentToken();
        if (!((treasury != address(0)))) revert invalidTreasury();
        if (!((0 < commitDuration))) revert invalidDuration();
        if (!((0 < revealDuration))) revert invalidDuration();
    }

    function auctionKeyOf(bytes32 authorityHash, uint256 round) internal pure returns (bytes32) {
        bytes32 k = keccak256(abi.encode(authorityHash, round));
        return k;
    }

    function bidKeyOf(bytes32 authorityHash, uint256 round, address bidder) internal pure returns (bytes32) {
        bytes32 k = keccak256(abi.encode(authorityHash, round, bidder));
        return k;
    }

    function computeBidCommitment(bytes32 authorityHash, uint256 round, address bidder, uint256 bidAmount, bytes32 salt) internal view returns (bytes32) {
        uint256 cid = block.chainid;
        address me = address(this);
        bytes32 h = keccak256(abi.encode(BID_COMMIT_TYPEHASH, cid, me, authorityHash, round, bidder, bidAmount, salt));
        return h;
    }

    function bidCommitment(bytes32 authorityHash, uint256 round, address bidder, uint256 bidAmount, bytes32 salt) external view returns (bytes32) {
        bytes32 h = computeBidCommitment(authorityHash, round, bidder, bidAmount, salt);
        return h;
    }

    function ownerOf(bytes32 authorityHash) external view returns (address) {
        address o = authorities[authorityHash];
        return o;
    }

    function getLatestRound(bytes32 authorityHash) external view returns (uint256) {
        uint256 r = latestRound[authorityHash];
        return r;
    }

    function getAuction(bytes32 authorityHash, uint256 round) external view returns (AuctionState memory) {
        bytes32 aKey = auctionKeyOf(authorityHash, round);
        AuctionState memory a = auctions[aKey];
        return a;
    }

    function getBid(bytes32 authorityHash, uint256 round, address bidder) external view returns (BidEntry memory) {
        bytes32 bKey = bidKeyOf(authorityHash, round, bidder);
        BidEntry memory b = bids[bKey];
        return b;
    }

    function openAuction(bytes32 authorityHash) external returns (uint256) {
        if (!((uint256(authorityHash) != 0))) revert emptyAuthorityHash();
        address curOwner = authorities[authorityHash];
        if (!((curOwner == address(0)))) revert authorityAlreadyOwned();
        uint256 prevRound = latestRound[authorityHash];
        if ((prevRound != 0)) {
            bytes32 prevKey = auctionKeyOf(authorityHash, prevRound);
            AuctionState memory prevAuction = auctions[prevKey];
            if (!((prevAuction.phase == AuctionPhase.settled))) revert auctionAlreadyOpen();
        }
        uint256 newRound = 0;
        unchecked { newRound = (prevRound + 1); }
        if (!((newRound >= prevRound))) revert arithmetic();
        uint256 t = block.timestamp;
        uint256 commitsEnd = 0;
        unchecked { commitsEnd = (t + commitDuration); }
        if (!((commitsEnd >= t))) revert arithmetic();
        uint256 revealsEnd = 0;
        unchecked { revealsEnd = (commitsEnd + revealDuration); }
        if (!((revealsEnd >= commitsEnd))) revert arithmetic();
        bytes32 newKey = auctionKeyOf(authorityHash, newRound);
        AuctionState memory fresh = AuctionState(AuctionPhase.open, commitsEnd, revealsEnd, address(0), 0, 0, 0, 0);
        latestRound[authorityHash] = newRound;
        auctions[newKey] = fresh;
        emit AuctionOpened(authorityHash, newRound, commitsEnd, revealsEnd);
        return newRound;
    }

    function commitBid(bytes32 authorityHash, bytes32 commitHash) external {
        if (!((uint256(commitHash) != 0))) revert emptyCommitHash();
        uint256 round = latestRound[authorityHash];
        if (!((round != 0))) revert auctionNotFound();
        bytes32 aKey = auctionKeyOf(authorityHash, round);
        AuctionState memory a = auctions[aKey];
        if (!((a.phase == AuctionPhase.open))) revert auctionNotOpen();
        uint256 t = block.timestamp;
        if (!((t < a.commitsEndTime))) revert commitPhaseClosed();
        address sender = msg.sender;
        bytes32 bKey = bidKeyOf(authorityHash, round, sender);
        BidEntry memory existing = bids[bKey];
        if (!((existing.status == BidStatus.none))) revert bidAlreadyCommitted();
        address me = address(this);
        BidEntry memory entry = BidEntry(BidStatus.committed, commitHash, 0, revealFee, RefundStatus.pending);
        bids[bKey] = entry;
        if ((0 < commitFee)) {
            if (!IERC20(paymentToken).transferFrom(sender, treasury, commitFee)) revert tokenRejected();
        }
        if ((0 < revealFee)) {
            if (!IERC20(paymentToken).transferFrom(sender, me, revealFee)) revert tokenRejected();
        }
        emit BidCommitted(authorityHash, round, sender, commitHash);
    }

    function revealBid(bytes32 authorityHash, uint256 bidAmount, bytes32 salt) external {
        uint256 round = latestRound[authorityHash];
        if (!((round != 0))) revert auctionNotFound();
        bytes32 aKey = auctionKeyOf(authorityHash, round);
        AuctionState memory a = auctions[aKey];
        if (!((a.phase == AuctionPhase.open))) revert auctionNotOpen();
        uint256 t = block.timestamp;
        if (!((a.commitsEndTime <= t))) revert revealPhaseNotStarted();
        if (!((t < a.revealsEndTime))) revert revealPhaseClosed();
        if (!((minimumBid <= bidAmount))) revert bidBelowMinimum();
        address sender = msg.sender;
        bytes32 bKey = bidKeyOf(authorityHash, round, sender);
        BidEntry memory b = bids[bKey];
        if (!((b.status == BidStatus.committed))) revert bidNotCommitted();
        bytes32 expected = computeBidCommitment(authorityHash, round, sender, bidAmount, salt);
        if (!((b.commitHash == expected))) revert invalidReveal();
        uint256 newEscrow = 0;
        unchecked { newEscrow = (b.escrowed + bidAmount); }
        if (!((newEscrow >= b.escrowed))) revert arithmetic();
        uint256 newCount = 0;
        unchecked { newCount = (a.revealedCount + 1); }
        if (!((newCount >= a.revealedCount))) revert arithmetic();
        bool isFirst = (a.revealedCount == 0);
        bool beatsHighest = (!(isFirst) && (a.highestBid < bidAmount));
        bool beatsSecond = (!(isFirst) && (!(beatsHighest) && (a.secondHighestBid < bidAmount)));
        address nextWinner = (isFirst ? sender : (beatsHighest ? sender : a.highestBidder));
        uint256 nextHigh = (isFirst ? bidAmount : (beatsHighest ? bidAmount : a.highestBid));
        uint256 nextSecond = (isFirst ? 0 : (beatsHighest ? a.highestBid : (beatsSecond ? bidAmount : a.secondHighestBid)));
        BidEntry memory updatedBid = BidEntry(BidStatus.revealed, b.commitHash, bidAmount, newEscrow, RefundStatus.pending);
        AuctionState memory updatedAuction = AuctionState(a.phase, a.commitsEndTime, a.revealsEndTime, nextWinner, nextHigh, nextSecond, newCount, 0);
        bids[bKey] = updatedBid;
        auctions[aKey] = updatedAuction;
        if ((0 < bidAmount)) {
            address me = address(this);
            if (!IERC20(paymentToken).transferFrom(sender, me, bidAmount)) revert tokenRejected();
        }
        emit BidRevealed(authorityHash, round, sender, bidAmount);
    }

    function settleAuction(bytes32 authorityHash) external {
        uint256 round = latestRound[authorityHash];
        if (!((round != 0))) revert auctionNotFound();
        bytes32 aKey = auctionKeyOf(authorityHash, round);
        AuctionState memory a = auctions[aKey];
        if (!((a.phase == AuctionPhase.open))) revert auctionNotOpen();
        uint256 t = block.timestamp;
        if (!((a.revealsEndTime <= t))) revert revealPhaseNotEnded();
        if ((a.revealedCount == 0)) {
            AuctionState memory done = AuctionState(AuctionPhase.settled, a.commitsEndTime, a.revealsEndTime, address(0), 0, 0, 0, 0);
            uint256 zeroPrice = 0;
            auctions[aKey] = done;
            emit AuctionSettled(authorityHash, round, address(0), zeroPrice);
        } else {
            uint256 price = ((1 < a.revealedCount) ? a.secondHighestBid : a.highestBid);
            address winner = a.highestBidder;
            bytes32 winKey = bidKeyOf(authorityHash, round, winner);
            BidEntry memory winBid = bids[winKey];
            if (!((price <= winBid.escrowed))) revert arithmetic();
            uint256 remEscrow = 0;
            unchecked { remEscrow = (winBid.escrowed - price); }
            AuctionState memory done = AuctionState(AuctionPhase.settled, a.commitsEndTime, a.revealsEndTime, winner, a.highestBid, a.secondHighestBid, a.revealedCount, price);
            BidEntry memory doneWinBid = BidEntry(winBid.status, winBid.commitHash, winBid.bidAmount, remEscrow, winBid.refunded);
            auctions[aKey] = done;
            bids[winKey] = doneWinBid;
            authorities[authorityHash] = winner;
            if ((0 < price)) {
                if (!IERC20(paymentToken).transfer(treasury, price)) revert tokenRejected();
            }
            emit AuctionSettled(authorityHash, round, winner, price);
        }
    }

    function claimRefund(bytes32 authorityHash, uint256 round) external {
        bytes32 aKey = auctionKeyOf(authorityHash, round);
        AuctionState memory a = auctions[aKey];
        if (!((a.phase == AuctionPhase.settled))) revert auctionNotSettled();
        address sender = msg.sender;
        bytes32 bKey = bidKeyOf(authorityHash, round, sender);
        BidEntry memory b = bids[bKey];
        if (!((b.status == BidStatus.revealed))) revert bidNotRevealed();
        if (!((b.refunded == RefundStatus.pending))) revert alreadyRefunded();
        uint256 amt = b.escrowed;
        BidEntry memory cleared = BidEntry(b.status, b.commitHash, b.bidAmount, 0, RefundStatus.refunded);
        bids[bKey] = cleared;
        if ((0 < amt)) {
            if (!IERC20(paymentToken).transfer(sender, amt)) revert tokenRejected();
        }
        emit BidRefunded(authorityHash, round, sender, amt);
    }

    function forfeitUnrevealed(bytes32 authorityHash, uint256 round, address bidder) external {
        bytes32 aKey = auctionKeyOf(authorityHash, round);
        AuctionState memory a = auctions[aKey];
        if (!((a.phase == AuctionPhase.settled))) revert auctionNotSettled();
        bytes32 bKey = bidKeyOf(authorityHash, round, bidder);
        BidEntry memory b = bids[bKey];
        if (!((b.status == BidStatus.committed))) revert bidNotForfeitable();
        if (!((b.refunded == RefundStatus.pending))) revert alreadyRefunded();
        uint256 amt = b.escrowed;
        BidEntry memory cleared = BidEntry(b.status, b.commitHash, 0, 0, RefundStatus.refunded);
        bids[bKey] = cleared;
        if ((0 < amt)) {
            if (!IERC20(paymentToken).transfer(treasury, amt)) revert tokenRejected();
        }
        emit UnrevealedForfeited(authorityHash, round, bidder, amt);
    }

    function transferAuthority(bytes32 authorityHash, address newOwner) external {
        if (!((newOwner != address(0)))) revert invalidOwner();
        address sender = msg.sender;
        if (!((sender != address(0)))) revert notAuthorityOwner();
        address curOwner = authorities[authorityHash];
        if (!((curOwner == sender))) revert notAuthorityOwner();
        authorities[authorityHash] = newOwner;
        emit AuthorityTransferred(authorityHash, sender, newOwner);
    }

    function delegateSubAuthority(bytes32 parentHash, bytes32 labelHash, address subOwner) external returns (bytes32) {
        if (!((uint256(labelHash) != 0))) revert emptyAuthorityHash();
        if (!((subOwner != address(0)))) revert invalidOwner();
        address sender = msg.sender;
        if (!((sender != address(0)))) revert notAuthorityOwner();
        address parentOwner = authorities[parentHash];
        if (!((parentOwner == sender))) revert notAuthorityOwner();
        bytes32 subHash = keccak256(abi.encode(SUB_AUTHORITY_DOMAIN, parentHash, labelHash));
        address curSubOwner = authorities[subHash];
        if (!((curSubOwner == address(0)))) revert subAuthorityAlreadyOwned();
        authorities[subHash] = subOwner;
        emit SubAuthorityDelegated(parentHash, subHash, subOwner);
        return subHash;
    }
}
