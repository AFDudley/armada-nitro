// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import {Test, Vm} from 'forge-std/Test.sol';
import {DailyAggregatorSol} from 'env/armada-sol/DailyAggregatorSol.sol';
import {RootChainSol} from 'env/armada-sol/RootChainSol.sol';

/**
 * @notice End-to-end integration tests for Charter-emitted `DailyAggregatorSol` and `RootChainSol`
 * (Task 1.1, MetaLeX / Nitro Hub §5.2, §5.5, §6.1, §6.2; D-3, D-16, D-21, I-60), linked against
 * the real `src/FROSTExternal.sol` and `src/BlobHashExternal.sol` (EIP-4844 `BLOBHASH` opcode).
 */
interface IFrostOffchainSigner {
    function sign(uint256 scalar, bytes32 messageHash) external returns (uint256 rx, uint256 ry, uint256 z);
}

contract RootChainSolTest is Test {
    address internal constant FROST_LIB = 0x0000000000000000000000000000000000f2057E;
    address internal constant BLOBHASH_LIB = 0x0000000000000000000000000000000000b10b49;

    uint256 internal constant PARTY_SCALAR = uint256(keccak256('RootChainSol watcher party'));
    uint256 internal constant ROGUE_SCALAR = uint256(keccak256('RootChainSol rogue signer'));

    bytes32 internal constant CHAIN_CONFIG_HASH = keccak256('issuer-chain-config-v1');
    bytes32 internal constant GENESIS_ROOT = keccak256('issuer-genesis-root');
    bytes32 internal constant BLOB_H0 = bytes32(uint256(0x01) << 248 | uint256(keccak256('blob-0')) >> 8);
    bytes32 internal constant BLOB_H1 = bytes32(uint256(0x01) << 248 | uint256(keccak256('blob-1')) >> 8);
    bytes32 internal constant BLOB_UNPUBLISHED = bytes32(uint256(0x01) << 248 | uint256(keccak256('blob-unpub')) >> 8);

    IFrostOffchainSigner internal signer;
    DailyAggregatorSol internal aggregator;
    RootChainSol internal rootChain;
    uint256 internal partyX;
    uint256 internal partyY;

    function setUp() public {
        deployCodeTo('FROSTExternal.sol:FROST', FROST_LIB);
        deployCodeTo('BlobHashExternal.sol:BlobHash', BLOBHASH_LIB);
        signer = IFrostOffchainSigner(deployCode('FrostOffchainSigner.sol:FrostOffchainSigner'));

        Vm.Wallet memory wallet = vm.createWallet(PARTY_SCALAR);
        partyX = wallet.publicKeyX;
        partyY = wallet.publicKeyY;

        aggregator = new DailyAggregatorSol();
        rootChain = new RootChainSol(address(aggregator), CHAIN_CONFIG_HASH, partyX, partyY, GENESIS_ROOT);
    }

    function _signRoot(uint256 scalar, RootChainSol.RootPayload memory payload)
        internal
        returns (RootChainSol.GroupSignature memory sig, bytes32 digest)
    {
        digest = rootChain.rootDigest(payload);
        (uint256 rx, uint256 ry, uint256 z) = signer.sign(scalar, digest);
        sig = RootChainSol.GroupSignature({commitmentX: rx, commitmentY: ry, z: z});
    }

    function _signDeparture(uint256 scalar, bytes32 finalRoot, uint256 finalHeight, address successor)
        internal
        returns (RootChainSol.GroupSignature memory sig)
    {
        bytes32 digest = rootChain.departureDigest(finalRoot, finalHeight, successor);
        (uint256 rx, uint256 ry, uint256 z) = signer.sign(scalar, digest);
        sig = RootChainSol.GroupSignature({commitmentX: rx, commitmentY: ry, z: z});
    }

    function _singleBlobPayload(bytes32 prevRoot, bytes32 newRoot, uint256 height, bytes32 blobHash)
        internal
        pure
        returns (RootChainSol.RootPayload memory)
    {
        RootChainSol.BlobRef[] memory refs = new RootChainSol.BlobRef[](1);
        refs[0] = RootChainSol.BlobRef({versionedHash: blobHash, offset: 0, length: 4096});
        return RootChainSol.RootPayload({
            prevRoot: prevRoot,
            newRoot: newRoot,
            height: height,
            batchCommitment: keccak256(abi.encode('batch', height)),
            eventsRoot: keccak256(abi.encode('events', height)),
            chainConfigHash: CHAIN_CONFIG_HASH,
            blobRefs: refs
        });
    }

    function test_constructor_validatesGenesisAndPartyKey() public {
        vm.expectRevert(RootChainSol.invalidGenesisRoot.selector);
        new RootChainSol(address(aggregator), CHAIN_CONFIG_HASH, partyX, partyY, bytes32(0));

        vm.expectRevert(RootChainSol.invalidPartyKey.selector);
        new RootChainSol(address(aggregator), CHAIN_CONFIG_HASH, 0, 0, GENESIS_ROOT);

        assertEq(rootChain.latestRoot(), GENESIS_ROOT);
        assertEq(rootChain.latestHeight(), 0);
        assertEq(rootChain.getRootAtHeight(0), GENESIS_ROOT);
        assertEq(rootChain.isRetired(), false);
        assertEq(rootChain.successor(), address(0));
        assertEq(rootChain.partyKeyX(), partyX);
        assertEq(rootChain.partyKeyY(), partyY);
    }

    function test_dailyAggregator_recordsBlobsAndPublishesImmutableDayRoot() public {
        bytes32[] memory hashes = new bytes32[](2);
        hashes[0] = BLOB_H0;
        hashes[1] = BLOB_H1;
        vm.blobhashes(hashes);

        bytes32 dayMerkleRoot = keccak256('day-1-merkle-root');
        vm.expectEmit(true, true, false, true, address(aggregator));
        emit DailyAggregatorSol.DayPublished(1, dayMerkleRoot, 2);
        aggregator.publishDay(1, dayMerkleRoot, 2);

        assertEq(aggregator.dayRoot(1), dayMerkleRoot);
        assertTrue(aggregator.isBlobPublished(BLOB_H0));
        assertTrue(aggregator.isBlobPublished(BLOB_H1));
        assertFalse(aggregator.isBlobPublished(BLOB_UNPUBLISHED));

        // D-21: cannot overwrite a published day root.
        vm.expectRevert(DailyAggregatorSol.dayAlreadyPublished.selector);
        aggregator.publishDay(1, keccak256('forged-day-1'), 0);

        // Rejects zero Merkle root.
        vm.expectRevert(DailyAggregatorSol.zeroMerkleRoot.selector);
        aggregator.publishDay(2, bytes32(0), 0);

        // Rejects missing blob when tx has fewer blobs than blobCount.
        vm.expectRevert(DailyAggregatorSol.blobMissing.selector);
        aggregator.recordBlobs(3);
    }

    function test_submitRootDirect_enforcesBlobBindingSingleSuccessorAndPartySig() public {
        bytes32 root1 = keccak256('root-1');
        RootChainSol.RootPayload memory p1 = _singleBlobPayload(GENESIS_ROOT, root1, 1, BLOB_H0);
        (RootChainSol.GroupSignature memory sig1,) = _signRoot(PARTY_SCALAR, p1);

        // Missing blob in tx -> blobNotInTx.
        bytes32[] memory wrongHashes = new bytes32[](1);
        wrongHashes[0] = BLOB_H1;
        vm.blobhashes(wrongHashes);
        vm.expectRevert(RootChainSol.blobNotInTx.selector);
        rootChain.submitRootDirect(p1, sig1, 1);

        // Real blob hash in tx.
        bytes32[] memory txHashes = new bytes32[](1);
        txHashes[0] = BLOB_H0;
        vm.blobhashes(txHashes);

        // D-16: rogue FROST signer rejected.
        (RootChainSol.GroupSignature memory badSig,) = _signRoot(ROGUE_SCALAR, p1);
        vm.expectRevert(RootChainSol.invalidPartySignature.selector);
        rootChain.submitRootDirect(p1, badSig, 1);

        // D-3: skipped height rejected.
        RootChainSol.RootPayload memory badHeight = _singleBlobPayload(GENESIS_ROOT, root1, 2, BLOB_H0);
        (RootChainSol.GroupSignature memory badHeightSig,) = _signRoot(PARTY_SCALAR, badHeight);
        vm.expectRevert(RootChainSol.invalidHeight.selector);
        rootChain.submitRootDirect(badHeight, badHeightSig, 1);

        // D-3: wrong prevRoot rejected.
        RootChainSol.RootPayload memory badPrev = _singleBlobPayload(keccak256('wrong-prev'), root1, 1, BLOB_H0);
        (RootChainSol.GroupSignature memory badPrevSig,) = _signRoot(PARTY_SCALAR, badPrev);
        vm.expectRevert(RootChainSol.invalidPrevRoot.selector);
        rootChain.submitRootDirect(badPrev, badPrevSig, 1);

        // Valid direct submission succeeds.
        vm.expectEmit(true, true, true, true, address(rootChain));
        emit RootChainSol.RootAccepted(1, GENESIS_ROOT, root1, p1.batchCommitment, p1.eventsRoot);
        rootChain.submitRootDirect(p1, sig1, 1);

        assertEq(rootChain.latestRoot(), root1);
        assertEq(rootChain.latestHeight(), 1);
        assertEq(rootChain.getRootAtHeight(1), root1);
        assertEq(rootChain.getRootAtHeight(0), GENESIS_ROOT);

        // D-3: equivocating second successor of GENESIS_ROOT rejected.
        RootChainSol.RootPayload memory fork1 = _singleBlobPayload(GENESIS_ROOT, keccak256('fork-root-1'), 1, BLOB_H0);
        (RootChainSol.GroupSignature memory forkSig,) = _signRoot(PARTY_SCALAR, fork1);
        vm.expectRevert(RootChainSol.invalidPrevRoot.selector);
        rootChain.submitRootDirect(fork1, forkSig, 1);
    }

    function test_submitRootFromAggregator_verifiesMerkleProofAndBlobPublication() public {
        // First advance to height 1 directly.
        bytes32 root1 = keccak256('root-1');
        RootChainSol.RootPayload memory p1 = _singleBlobPayload(GENESIS_ROOT, root1, 1, BLOB_H0);
        (RootChainSol.GroupSignature memory sig1,) = _signRoot(PARTY_SCALAR, p1);
        bytes32[] memory tx1 = new bytes32[](1);
        tx1[0] = BLOB_H0;
        vm.blobhashes(tx1);
        rootChain.submitRootDirect(p1, sig1, 1);

        // Prepare height 2 root to be read lazily from DailyAggregatorSol via a 4-leaf Merkle tree
        // at leafIndex = 2 (binary 10: level 0 is left child of right pair, level 1 is right child).
        bytes32 root2 = keccak256('root-2');
        RootChainSol.RootPayload memory p2 = _singleBlobPayload(root1, root2, 2, BLOB_H1);
        (RootChainSol.GroupSignature memory sig2, bytes32 digest2) = _signRoot(PARTY_SCALAR, p2);

        bytes32 leaf0 = keccak256('other-issuer-0');
        bytes32 leaf1 = keccak256('other-issuer-1');
        bytes32 leaf2 = keccak256(abi.encode(address(rootChain), digest2));
        bytes32 leaf3 = keccak256('other-issuer-3');
        bytes32 node01 = keccak256(abi.encode(leaf0, leaf1));
        bytes32 node23 = keccak256(abi.encode(leaf2, leaf3));
        bytes32 dayMerkleRoot = keccak256(abi.encode(node01, node23));

        bytes32[] memory proof = new bytes32[](2);
        proof[0] = leaf3;
        proof[1] = node01;

        // Unpublished day -> dayNotPublished.
        vm.expectRevert(RootChainSol.dayNotPublished.selector);
        rootChain.submitRootFromAggregator(42, p2, sig2, proof, 2);

        // Publish day 42 with BLOB_H1 in a real blob tx.
        bytes32[] memory aggTx = new bytes32[](1);
        aggTx[0] = BLOB_H1;
        vm.blobhashes(aggTx);
        aggregator.publishDay(42, dayMerkleRoot, 1);

        // Clear tx blobhashes to prove lazy aggregator read does NOT require blobs in caller's tx.
        vm.blobhashes(new bytes32[](0));

        // Wrong leafIndex -> invalidMerkleProof.
        vm.expectRevert(RootChainSol.invalidMerkleProof.selector);
        rootChain.submitRootFromAggregator(42, p2, sig2, proof, 3);

        // Tampered proof sibling -> invalidMerkleProof.
        bytes32[] memory badProof = new bytes32[](2);
        badProof[0] = keccak256('tampered');
        badProof[1] = node01;
        vm.expectRevert(RootChainSol.invalidMerkleProof.selector);
        rootChain.submitRootFromAggregator(42, p2, sig2, badProof, 2);

        // Valid lazy aggregator read succeeds and advances to height 2.
        vm.expectEmit(true, true, true, true, address(rootChain));
        emit RootChainSol.RootAccepted(2, root1, root2, p2.batchCommitment, p2.eventsRoot);
        rootChain.submitRootFromAggregator(42, p2, sig2, proof, 2);

        assertEq(rootChain.latestRoot(), root2);
        assertEq(rootChain.latestHeight(), 2);
        assertEq(rootChain.getRootAtHeight(2), root2);
        assertEq(rootChain.getRootAtHeight(1), root1);
    }

    function test_finalizeDeparture_permanentlyFreezesRootChain() public {
        address successorAddr = address(0x50CCe5501);
        // Zero successor rejected.
        RootChainSol.GroupSignature memory zeroSuccSig = _signDeparture(PARTY_SCALAR, GENESIS_ROOT, 0, address(0));
        vm.expectRevert(RootChainSol.invalidSuccessor.selector);
        rootChain.finalizeDeparture(address(0), zeroSuccSig);

        // Rogue signature rejected.
        RootChainSol.GroupSignature memory rogueSig = _signDeparture(ROGUE_SCALAR, GENESIS_ROOT, 0, successorAddr);
        vm.expectRevert(RootChainSol.invalidPartySignature.selector);
        rootChain.finalizeDeparture(successorAddr, rogueSig);

        // Valid party-signed departure freezes RootChain permanently (I-60).
        RootChainSol.GroupSignature memory depSig = _signDeparture(PARTY_SCALAR, GENESIS_ROOT, 0, successorAddr);
        vm.expectEmit(true, true, true, true, address(rootChain));
        emit RootChainSol.DepartureFinalized(GENESIS_ROOT, 0, successorAddr);
        rootChain.finalizeDeparture(successorAddr, depSig);

        assertTrue(rootChain.isRetired());
        assertEq(rootChain.successor(), successorAddr);

        // Second finalizeDeparture reverts alreadyRetired.
        vm.expectRevert(RootChainSol.alreadyRetired.selector);
        rootChain.finalizeDeparture(address(0xdead), depSig);

        // Direct root submission after retirement reverts alreadyRetired (I-60).
        bytes32 root1 = keccak256('post-retire-root');
        RootChainSol.RootPayload memory p1 = _singleBlobPayload(GENESIS_ROOT, root1, 1, BLOB_H0);
        (RootChainSol.GroupSignature memory sig1,) = _signRoot(PARTY_SCALAR, p1);
        bytes32[] memory tx1 = new bytes32[](1);
        tx1[0] = BLOB_H0;
        vm.blobhashes(tx1);
        vm.expectRevert(RootChainSol.alreadyRetired.selector);
        rootChain.submitRootDirect(p1, sig1, 1);
    }
}
