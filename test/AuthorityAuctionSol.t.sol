// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import {Test} from "forge-std/Test.sol";
import {AdjudicatorSol} from "env/armada-sol/AdjudicatorSol.sol";
import {NameAppSol} from "env/armada-sol/NameAppSol.sol";
import {AuthorityAuctionSol} from "env/armada-sol/AuthorityAuctionSol.sol";

/**
 * @dev Minimal ERC-20 test token strictly inside `test/` for AuthorityAuctionSol settlement tests.
 */
contract TestAuctionToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (balanceOf[msg.sender] < amount) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (balanceOf[from] < amount) return false;
        if (allowance[from][msg.sender] < amount) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/**
 * @notice Full end-to-end Foundry tests for Charter-emitted `AuthorityAuctionSol` (Task 2.2)
 * wired directly to REAL Charter-emitted `NameAppSol` and REAL Charter-emitted `AdjudicatorSol`
 * (zero mocks on the protocol path).
 */
contract AuthorityAuctionSolTest is Test {
    address internal constant POSEIDON_T3 = 0x00000000000000000000000000000000000e0503;
    address internal constant POSEIDON_T4 = 0x00000000000000000000000000000000000E0504;
    uint256 internal constant STATUS_OF_SLOT = 3;

    uint256 internal constant ALICE_KEY = uint256(keccak256("AuthorityAuction alice"));
    uint256 internal constant BOB_KEY = uint256(keccak256("AuthorityAuction bob"));
    uint256 internal constant CAROL_KEY = uint256(keccak256("AuthorityAuction carol"));
    uint256 internal constant DAVE_KEY = uint256(keccak256("AuthorityAuction dave"));

    uint256 internal constant COMMIT_DURATION = 100;
    uint256 internal constant REVEAL_DURATION = 100;
    uint256 internal constant COMMIT_FEE = 10;
    uint256 internal constant REVEAL_FEE = 25;
    uint256 internal constant MIN_BID = 100;

    bytes32 internal constant AUTH_EQUANIMITY = keccak256("equanimity");
    bytes32 internal constant AUTH_SOLO = keccak256("solo-auth");
    bytes32 internal constant AUTH_TIED = keccak256("tied-auth");
    bytes32 internal constant AUTH_REOPEN = keccak256("reopen-auth");
    bytes32 internal constant SUB_BRAINS = keccak256("brains.reopen-auth");
    bytes32 internal constant LRN_BRAIN = keccak256("lrn://equanimity/brains/alpha");
    bytes32 internal constant CID_V1 = keccak256("bafyreia1111111111111111111111111111");
    bytes32 internal constant CID_V2 = keccak256("bafyreia2222222222222222222222222222");

    address internal alice;
    address internal bob;
    address internal carol;
    address internal dave;
    address internal treasury;

    TestAuctionToken internal token;
    AuthorityAuctionSol internal auction;
    NameAppSol internal nameApp;
    AdjudicatorSol internal adjudicator;

    function setUp() public {
        alice = vm.addr(ALICE_KEY);
        bob = vm.addr(BOB_KEY);
        carol = vm.addr(CAROL_KEY);
        dave = vm.addr(DAVE_KEY);
        treasury = makeAddr("laconic-treasury");

        token = new TestAuctionToken();
        auction = new AuthorityAuctionSol(
            address(token),
            treasury,
            COMMIT_DURATION,
            REVEAL_DURATION,
            COMMIT_FEE,
            REVEAL_FEE,
            MIN_BID
        );
        nameApp = new NameAppSol(address(auction));

        _placePoseidon();
        address[] memory assets = new address[](0);
        adjudicator = new AdjudicatorSol(address(0x1111), assets);

        address[4] memory bidders = [alice, bob, carol, dave];
        for (uint256 i = 0; i < bidders.length; i++) {
            token.mint(bidders[i], 10_000);
            vm.prank(bidders[i]);
            token.approve(address(auction), type(uint256).max);
        }
    }

    function _placePoseidon() internal {
        string memory json = vm.readFile("lib/armada-poc/lib/poseidon_bytecode.json");
        _etch(POSEIDON_T3, vm.parseJsonBytes(json, ".PoseidonT3.bytecode"));
        _etch(POSEIDON_T4, vm.parseJsonBytes(json, ".PoseidonT4.bytecode"));
    }

    function _etch(address target, bytes memory creationCode) internal {
        address deployed;
        assembly {
            deployed := create(0, add(creationCode, 0x20), mload(creationCode))
        }
        require(deployed != address(0), "Poseidon deployment failed");
        vm.etch(target, deployed.code);
    }

    function _commit(
        address bidder,
        bytes32 authHash,
        uint256 round,
        uint256 bidAmount,
        bytes32 salt
    ) internal {
        bytes32 h = auction.bidCommitment(authHash, round, bidder, bidAmount, salt);
        vm.prank(bidder);
        auction.commitBid(authHash, h);
    }

    function _checkpointName(
        address participant,
        uint256 privKey,
        uint64 nonce,
        bytes32 authHash,
        bytes32 lrnHash,
        bytes32 cid,
        uint48 turnNum
    ) internal returns (bytes32 channelId) {
        address[] memory ps = new address[](1);
        ps[0] = participant;
        AdjudicatorSol.FixedPart memory fp = AdjudicatorSol.FixedPart({
            participants: ps,
            channelNonce: nonce,
            appDefinition: address(nameApp),
            challengeDuration: 3600
        });
        channelId = keccak256(
            abi.encode(fp.participants, fp.channelNonce, fp.appDefinition, fp.challengeDuration)
        );
        bytes memory appData = abi.encode(
            NameAppSol.NameState({
                authorityHash: authHash,
                lrnHash: lrnHash,
                op: NameAppSol.NameOpKind.setName,
                targetCid: cid
            })
        );
        AdjudicatorSol.VariablePart memory vp = AdjudicatorSol.VariablePart({
            outcome: new AdjudicatorSol.SingleAssetExit[](0),
            appData: appData,
            turnNum: turnNum,
            isFinal: false
        });
        bytes32 sh =
            keccak256(abi.encode(channelId, vp.appData, vp.outcome, vp.turnNum, vp.isFinal));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privKey, sh);
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](1);
        sigs[0] = AdjudicatorSol.ChannelSignature({v: v, r: r, s: s, raw: ""});
        AdjudicatorSol.SignedVariablePart memory svp =
            AdjudicatorSol.SignedVariablePart({variablePart: vp, sigs: sigs});
        AdjudicatorSol.SignedVariablePart[] memory emptyProof =
            new AdjudicatorSol.SignedVariablePart[](0);
        adjudicator.checkpoint(fp, emptyProof, svp);
    }

    function _statusTurnNum(bytes32 channelId) internal view returns (uint256) {
        bytes32 base = keccak256(abi.encode(channelId, STATUS_OF_SLOT));
        return uint256(vm.load(address(adjudicator), base));
    }

    function test_ownerOfSelectorMatchesNameApp() public pure {
        assertEq(AuthorityAuctionSol.ownerOf.selector, bytes4(0x7dd56411));
    }

    function test_vickreyAuctionToNameAppCheckpoint_endToEnd() public {
        uint256 round = auction.openAuction(AUTH_EQUANIMITY);
        assertEq(round, 1);

        // Concurrent reopen rejected.
        vm.expectRevert(AuthorityAuctionSol.auctionAlreadyOpen.selector);
        auction.openAuction(AUTH_EQUANIMITY);

        // 4 sealed commits: Alice=500, Bob=300, Carol=200, Dave=999 (unrevealed).
        _commit(alice, AUTH_EQUANIMITY, 1, 500, keccak256("salt-a"));
        _commit(bob, AUTH_EQUANIMITY, 1, 300, keccak256("salt-b"));
        _commit(carol, AUTH_EQUANIMITY, 1, 200, keccak256("salt-c"));
        _commit(dave, AUTH_EQUANIMITY, 1, 999, keccak256("salt-d"));

        // Duplicate commit rejected; early reveal rejected.
        vm.prank(alice);
        vm.expectRevert(AuthorityAuctionSol.bidAlreadyCommitted.selector);
        auction.commitBid(AUTH_EQUANIMITY, keccak256("dup"));

        vm.prank(alice);
        vm.expectRevert(AuthorityAuctionSol.revealPhaseNotStarted.selector);
        auction.revealBid(AUTH_EQUANIMITY, 500, keccak256("salt-a"));

        // Advance into reveal phase.
        vm.warp(block.timestamp + COMMIT_DURATION);

        // Late commit rejected.
        vm.prank(makeAddr("late-bidder"));
        vm.expectRevert(AuthorityAuctionSol.commitPhaseClosed.selector);
        auction.commitBid(AUTH_EQUANIMITY, keccak256("late"));

        // Wrong salt rejected; below minimumBid rejected.
        vm.prank(alice);
        vm.expectRevert(AuthorityAuctionSol.invalidReveal.selector);
        auction.revealBid(AUTH_EQUANIMITY, 500, keccak256("wrong-salt"));

        vm.prank(alice);
        vm.expectRevert(AuthorityAuctionSol.bidBelowMinimum.selector);
        auction.revealBid(AUTH_EQUANIMITY, MIN_BID - 1, keccak256("salt-a"));

        // Alice, Bob, Carol reveal; Dave never reveals.
        vm.prank(carol);
        auction.revealBid(AUTH_EQUANIMITY, 200, keccak256("salt-c"));
        vm.prank(alice);
        auction.revealBid(AUTH_EQUANIMITY, 500, keccak256("salt-a"));
        vm.prank(bob);
        auction.revealBid(AUTH_EQUANIMITY, 300, keccak256("salt-b"));

        // Early settle rejected.
        vm.expectRevert(AuthorityAuctionSol.revealPhaseNotEnded.selector);
        auction.settleAuction(AUTH_EQUANIMITY);

        // Advance past reveal phase and settle.
        vm.warp(block.timestamp + REVEAL_DURATION);
        auction.settleAuction(AUTH_EQUANIMITY);

        // Double settle rejected; reopening owned authority rejected.
        vm.expectRevert(AuthorityAuctionSol.auctionNotOpen.selector);
        auction.settleAuction(AUTH_EQUANIMITY);

        vm.expectRevert(AuthorityAuctionSol.authorityAlreadyOwned.selector);
        auction.openAuction(AUTH_EQUANIMITY);

        // Alice won at Bob's 2nd-highest price (300) and immediately owns AUTH_EQUANIMITY.
        assertEq(auction.ownerOf(AUTH_EQUANIMITY), alice);
        AuthorityAuctionSol.AuctionState memory st = auction.getAuction(AUTH_EQUANIMITY, 1);
        assertEq(st.highestBidder, alice);
        assertEq(st.highestBid, 500);
        assertEq(st.secondHighestBid, 300);
        assertEq(st.winningPrice, 300);
        assertEq(st.revealedCount, 3);

        // Pull refunds: Alice gets (500 - 300 + 25 = 225); Bob gets 325; Carol gets 225.
        uint256 aliceBefore = token.balanceOf(alice);
        vm.prank(alice);
        auction.claimRefund(AUTH_EQUANIMITY, 1);
        assertEq(token.balanceOf(alice), aliceBefore + 225);
        assertEq(token.balanceOf(alice), 10_000 - COMMIT_FEE - 300);

        // Double refund rejected.
        vm.prank(alice);
        vm.expectRevert(AuthorityAuctionSol.alreadyRefunded.selector);
        auction.claimRefund(AUTH_EQUANIMITY, 1);

        vm.prank(bob);
        auction.claimRefund(AUTH_EQUANIMITY, 1);
        assertEq(token.balanceOf(bob), 10_000 - COMMIT_FEE);

        vm.prank(carol);
        auction.claimRefund(AUTH_EQUANIMITY, 1);
        assertEq(token.balanceOf(carol), 10_000 - COMMIT_FEE);

        // Unrevealed bidder Dave cannot claimRefund; revealFee is forfeited to treasury.
        vm.prank(dave);
        vm.expectRevert(AuthorityAuctionSol.bidNotRevealed.selector);
        auction.claimRefund(AUTH_EQUANIMITY, 1);

        auction.forfeitUnrevealed(AUTH_EQUANIMITY, 1, dave);
        assertEq(token.balanceOf(dave), 10_000 - COMMIT_FEE - REVEAL_FEE);

        // Exact token conservation: zero stuck balance in auction; treasury holds all fees + price.
        assertEq(token.balanceOf(address(auction)), 0);
        assertEq(token.balanceOf(treasury), 4 * COMMIT_FEE + REVEAL_FEE + 300);

        // Real NameAppSol + AdjudicatorSol integration: loser Bob is refused, winner Alice checkpoints!
        vm.expectRevert(AdjudicatorSol.notSupported.selector);
        _checkpointName(bob, BOB_KEY, 1, AUTH_EQUANIMITY, LRN_BRAIN, CID_V1, 1);

        bytes32 aliceChannel =
            _checkpointName(alice, ALICE_KEY, 1, AUTH_EQUANIMITY, LRN_BRAIN, CID_V1, 1);
        assertEq(_statusTurnNum(aliceChannel), 1);
    }

    function test_soleRevealerPaysOwnBid_and_tiedBidsBreakToFirstRevealer() public {
        // 1. Sole revealer pays highestBid (250).
        auction.openAuction(AUTH_SOLO);
        _commit(alice, AUTH_SOLO, 1, 250, keccak256("solo-a"));
        vm.warp(block.timestamp + COMMIT_DURATION);
        vm.prank(alice);
        auction.revealBid(AUTH_SOLO, 250, keccak256("solo-a"));
        vm.warp(block.timestamp + REVEAL_DURATION);
        auction.settleAuction(AUTH_SOLO);

        assertEq(auction.ownerOf(AUTH_SOLO), alice);
        assertEq(auction.getAuction(AUTH_SOLO, 1).winningPrice, 250);
        vm.prank(alice);
        auction.claimRefund(AUTH_SOLO, 1);
        assertEq(token.balanceOf(alice), 10_000 - COMMIT_FEE - 250);

        // 2. Tied bids (both 400): first revealer (Bob) wins and pays 400 (secondHighestBid = 400).
        auction.openAuction(AUTH_TIED);
        _commit(bob, AUTH_TIED, 1, 400, keccak256("tied-b"));
        _commit(carol, AUTH_TIED, 1, 400, keccak256("tied-c"));
        vm.warp(block.timestamp + COMMIT_DURATION);
        vm.prank(bob);
        auction.revealBid(AUTH_TIED, 400, keccak256("tied-b"));
        vm.prank(carol);
        auction.revealBid(AUTH_TIED, 400, keccak256("tied-c"));
        vm.warp(block.timestamp + REVEAL_DURATION);
        auction.settleAuction(AUTH_TIED);

        assertEq(auction.ownerOf(AUTH_TIED), bob);
        assertEq(auction.getAuction(AUTH_TIED, 1).winningPrice, 400);
        vm.prank(bob);
        auction.claimRefund(AUTH_TIED, 1);
        vm.prank(carol);
        auction.claimRefund(AUTH_TIED, 1);
        assertEq(token.balanceOf(address(auction)), 0);
    }

    function test_noRevealReopen_subAuthorityDelegation_andTransferRevokesOldOwner() public {
        // Round 1: zero reveals -> settles with no owner, allowing round 2.
        assertEq(auction.openAuction(AUTH_REOPEN), 1);
        vm.warp(block.timestamp + COMMIT_DURATION + REVEAL_DURATION);
        auction.settleAuction(AUTH_REOPEN);
        assertEq(auction.ownerOf(AUTH_REOPEN), address(0));

        // Round 2: Alice wins AUTH_REOPEN.
        assertEq(auction.openAuction(AUTH_REOPEN), 2);
        _commit(alice, AUTH_REOPEN, 2, 150, keccak256("r2-a"));
        vm.warp(block.timestamp + COMMIT_DURATION);
        vm.prank(alice);
        auction.revealBid(AUTH_REOPEN, 150, keccak256("r2-a"));
        vm.warp(block.timestamp + REVEAL_DURATION);
        auction.settleAuction(AUTH_REOPEN);
        assertEq(auction.ownerOf(AUTH_REOPEN), alice);

        // Non-owner cannot delegate sub-authority; Alice delegates SUB_BRAINS label to Bob.
        vm.prank(bob);
        vm.expectRevert(AuthorityAuctionSol.notAuthorityOwner.selector);
        auction.delegateSubAuthority(AUTH_REOPEN, SUB_BRAINS, bob);

        assertEq(auction.SUB_AUTHORITY_DOMAIN(), keccak256("ARMADA_SUB_AUTHORITY_V1"));
        bytes32 expectedSub =
            keccak256(abi.encode(auction.SUB_AUTHORITY_DOMAIN(), AUTH_REOPEN, SUB_BRAINS));

        vm.prank(alice);
        bytes32 derivedSub = auction.delegateSubAuthority(AUTH_REOPEN, SUB_BRAINS, bob);
        assertEq(derivedSub, expectedSub);
        assertEq(auction.ownerOf(derivedSub), bob);
        // Raw label hash is untouched (cannot hijack arbitrary top-level authority keys).
        assertEq(auction.ownerOf(SUB_BRAINS), address(0));

        // Regression test (INV-AUCTION-01): owning AUTH_REOPEN cannot hijack unowned AUTH_EQUANIMITY.
        vm.prank(alice);
        bytes32 nestedEq = auction.delegateSubAuthority(AUTH_REOPEN, AUTH_EQUANIMITY, bob);
        assertEq(
            nestedEq,
            keccak256(abi.encode(auction.SUB_AUTHORITY_DOMAIN(), AUTH_REOPEN, AUTH_EQUANIMITY))
        );
        assertEq(auction.ownerOf(nestedEq), bob);
        assertEq(auction.ownerOf(AUTH_EQUANIMITY), address(0));

        // Duplicate delegation of the same (parentHash, labelHash) reverts.
        vm.prank(alice);
        vm.expectRevert(AuthorityAuctionSol.subAuthorityAlreadyOwned.selector);
        auction.delegateSubAuthority(AUTH_REOPEN, SUB_BRAINS, carol);

        // Bob can checkpoint derivedSub on real AdjudicatorSol via NameAppSol, not AUTH_EQUANIMITY.
        bytes32 subChannel = _checkpointName(bob, BOB_KEY, 9, derivedSub, LRN_BRAIN, CID_V1, 1);
        assertEq(_statusTurnNum(subChannel), 1);

        vm.expectRevert(AdjudicatorSol.notSupported.selector);
        _checkpointName(bob, BOB_KEY, 10, AUTH_EQUANIMITY, LRN_BRAIN, CID_V1, 1);

        // Alice transfers AUTH_REOPEN to Carol -> Alice can no longer checkpoint; Carol can.
        vm.prank(alice);
        auction.transferAuthority(AUTH_REOPEN, carol);
        assertEq(auction.ownerOf(AUTH_REOPEN), carol);

        vm.expectRevert(AdjudicatorSol.notSupported.selector);
        _checkpointName(alice, ALICE_KEY, 2, AUTH_REOPEN, LRN_BRAIN, CID_V1, 1);

        bytes32 carolChannel =
            _checkpointName(carol, CAROL_KEY, 2, AUTH_REOPEN, LRN_BRAIN, CID_V2, 1);
        assertEq(_statusTurnNum(carolChannel), 1);
    }
}
