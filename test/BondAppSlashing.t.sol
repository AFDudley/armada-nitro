// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import {Test, Vm} from 'forge-std/Test.sol';
import {DailyAggregatorSol} from 'env/armada-sol/DailyAggregatorSol.sol';
import {RootChainSol} from 'env/armada-sol/RootChainSol.sol';
import {HubCustodianSol} from 'env/armada-sol/HubCustodianSol.sol';
import {SlashingArbiterSol} from 'env/armada-sol/SlashingArbiterSol.sol';
import {BondAppSol} from 'env/armada-sol/BondAppSol.sol';

interface IFrostOffchainSigner {
    function sign(uint256 scalar, bytes32 messageHash) external returns (uint256 rx, uint256 ry, uint256 z);
}

/**
 * @notice End-to-end Foundry tests for Charter-emitted `SlashingArbiterSol` and `BondAppSol`
 * (Task 1.3, MetaLeX / Nitro Hub §4.4, D-22), wired with real `FROSTExternal.sol`,
 * `HubCustodianSol`, and `RootChainSol`.
 */
contract BondAppSlashingTest is Test {
    address internal constant FROST_LIB = 0x0000000000000000000000000000000000f2057E;
    address internal constant BLOBHASH_LIB = 0x0000000000000000000000000000000000b10b49;
    bytes4 internal constant EIP1271_VALID = 0x1626ba7e;
    bytes4 internal constant EIP1271_INVALID = 0xffffffff;

    uint256 internal constant PARTY_SCALAR = uint256(keccak256('BondApp watcher party'));
    uint256 internal constant ROGUE_SCALAR = uint256(keccak256('BondApp rogue signer'));
    bytes32 internal constant CHAIN_CONFIG_HASH = keccak256('laconic-bond-config-v1');
    bytes32 internal constant GENESIS_ROOT = keccak256('laconic-bond-genesis');

    IFrostOffchainSigner internal signer;
    DailyAggregatorSol internal aggregator;
    RootChainSol internal rootChain;
    HubCustodianSol internal partyCustodian;
    SlashingArbiterSol internal arbiter;
    BondAppSol internal bondApp;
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
        partyCustodian = new HubCustodianSol(partyX, partyY);
        arbiter = new SlashingArbiterSol(address(rootChain), partyX, partyY);
        bondApp = new BondAppSol(address(rootChain), address(arbiter));
    }

    function _makePayload(bytes32 prevRoot, bytes32 newRoot, uint256 height)
        internal
        pure
        returns (SlashingArbiterSol.RootPayload memory)
    {
        SlashingArbiterSol.BlobRef[] memory refs = new SlashingArbiterSol.BlobRef[](0);
        return SlashingArbiterSol.RootPayload({
            prevRoot: prevRoot,
            newRoot: newRoot,
            height: height,
            batchCommitment: keccak256(abi.encode('batch', newRoot)),
            eventsRoot: keccak256(abi.encode('events', newRoot)),
            chainConfigHash: CHAIN_CONFIG_HASH,
            blobRefs: refs
        });
    }

    function _signArbiterPayload(uint256 scalar, SlashingArbiterSol.RootPayload memory payload)
        internal
        returns (SlashingArbiterSol.GroupSignature memory)
    {
        bytes32 digest = arbiter.rootDigest(payload);
        (uint256 rx, uint256 ry, uint256 z) = signer.sign(scalar, digest);
        return SlashingArbiterSol.GroupSignature({commitmentX: rx, commitmentY: ry, z: z});
    }

    function _bondFixedPart() internal view returns (BondAppSol.FixedPart memory) {
        address[] memory ps = new address[](2);
        ps[0] = address(partyCustodian);
        ps[1] = address(arbiter);
        return BondAppSol.FixedPart({
            participants: ps,
            channelNonce: 1,
            appDefinition: address(bondApp),
            challengeDuration: 3600
        });
    }

    function _bondCandidate(uint256 signedBy) internal pure returns (BondAppSol.RecoveredVariablePart memory) {
        BondAppSol.SingleAssetExit[] memory outcome = new BondAppSol.SingleAssetExit[](0);
        return BondAppSol.RecoveredVariablePart({
            variablePart: BondAppSol.VariablePart({outcome: outcome, appData: '', turnNum: 1, isFinal: true}),
            signedBy: signedBy
        });
    }

    function test_digestMatchesRootChainExact() public view {
        SlashingArbiterSol.RootPayload memory ap = _makePayload(GENESIS_ROOT, keccak256('r1'), 1);
        RootChainSol.BlobRef[] memory refs = new RootChainSol.BlobRef[](0);
        RootChainSol.RootPayload memory rp = RootChainSol.RootPayload({
            prevRoot: ap.prevRoot,
            newRoot: ap.newRoot,
            height: ap.height,
            batchCommitment: ap.batchCommitment,
            eventsRoot: ap.eventsRoot,
            chainConfigHash: ap.chainConfigHash,
            blobRefs: refs
        });
        assertEq(arbiter.rootDigest(ap), rootChain.rootDigest(rp));
    }

    function test_isValidSignature_refusesBeforeEquivocation() public view {
        assertFalse(arbiter.isSlashed());
        assertEq(arbiter.isValidSignature(keccak256('state'), ''), EIP1271_INVALID);
    }

    function test_verifyEquivocation_rejectsInvalidEvidence() public {
        SlashingArbiterSol.RootPayload memory pA = _makePayload(GENESIS_ROOT, keccak256('root-A'), 1);
        SlashingArbiterSol.RootPayload memory pB = _makePayload(GENESIS_ROOT, keccak256('root-B'), 1);
        SlashingArbiterSol.RootPayload memory pDiffPrev =
            _makePayload(keccak256('other-prev'), keccak256('root-B'), 1);

        SlashingArbiterSol.GroupSignature memory sigA = _signArbiterPayload(PARTY_SCALAR, pA);
        SlashingArbiterSol.GroupSignature memory sigB = _signArbiterPayload(PARTY_SCALAR, pB);
        SlashingArbiterSol.GroupSignature memory rogueA = _signArbiterPayload(ROGUE_SCALAR, pA);
        SlashingArbiterSol.GroupSignature memory rogueB = _signArbiterPayload(ROGUE_SCALAR, pB);

        vm.expectRevert(SlashingArbiterSol.differentPrevRoot.selector);
        arbiter.verifyEquivocation(pA, sigA, pDiffPrev, sigB);

        vm.expectRevert(SlashingArbiterSol.identicalRoots.selector);
        arbiter.verifyEquivocation(pA, sigA, pA, sigA);

        vm.expectRevert(SlashingArbiterSol.invalidSignatureA.selector);
        arbiter.verifyEquivocation(pA, rogueA, pB, sigB);

        vm.expectRevert(SlashingArbiterSol.invalidSignatureB.selector);
        arbiter.verifyEquivocation(pA, sigA, pB, rogueB);

        assertFalse(arbiter.isSlashed());
    }

    function test_equivocationSlashesAndBlocksPartyExitForever() public {
        BondAppSol.FixedPart memory fp = _bondFixedPart();
        BondAppSol.RecoveredVariablePart[] memory emptyProof = new BondAppSol.RecoveredVariablePart[](0);

        // Before equivocation, arbiter-only slash (signedBy=2) and party-only exit (signedBy=1) both revert.
        vm.expectRevert(BondAppSol.notSlashed.selector);
        bondApp.stateIsSupported(fp, emptyProof, _bondCandidate(2));

        vm.expectRevert(BondAppSol.notRetired.selector);
        bondApp.stateIsSupported(fp, emptyProof, _bondCandidate(1));

        // Unanimous state (signedBy=3) is always supported.
        (bool okUnan,) = bondApp.stateIsSupported(fp, emptyProof, _bondCandidate(3));
        assertTrue(okUnan);

        // Submit cryptographic equivocation proof signed by the real party FROST key.
        SlashingArbiterSol.RootPayload memory pA = _makePayload(GENESIS_ROOT, keccak256('fork-A'), 1);
        SlashingArbiterSol.RootPayload memory pB = _makePayload(GENESIS_ROOT, keccak256('fork-B'), 1);
        SlashingArbiterSol.GroupSignature memory sigA = _signArbiterPayload(PARTY_SCALAR, pA);
        SlashingArbiterSol.GroupSignature memory sigB = _signArbiterPayload(PARTY_SCALAR, pB);

        address challengerAddr = address(0xCAFE);
        vm.prank(challengerAddr);
        arbiter.verifyEquivocation(pA, sigA, pB, sigB);

        assertTrue(arbiter.isSlashed());
        assertEq(arbiter.slashedPrevRoot(), GENESIS_ROOT);
        assertEq(arbiter.challenger(), challengerAddr);
        assertEq(arbiter.isValidSignature(keccak256('slash-state'), ''), EIP1271_VALID);

        // Duplicate slashing call reverts.
        vm.expectRevert(SlashingArbiterSol.alreadySlashed.selector);
        arbiter.verifyEquivocation(pA, sigA, pB, sigB);

        // Arbiter-only slashing state (signedBy=2) is now supported.
        (bool okSlash,) = bondApp.stateIsSupported(fp, emptyProof, _bondCandidate(2));
        assertTrue(okSlash);

        // Even if the party subsequently retires RootChain, party-only exit (signedBy=1) stays blocked.
        bytes32 depDigest = rootChain.departureDigest(GENESIS_ROOT, 0, address(0xBEEF));
        (uint256 drx, uint256 dry, uint256 dz) = signer.sign(PARTY_SCALAR, depDigest);
        rootChain.finalizeDeparture(
            address(0xBEEF), RootChainSol.GroupSignature({commitmentX: drx, commitmentY: dry, z: dz})
        );
        assertTrue(rootChain.isRetired());

        vm.expectRevert(BondAppSol.alreadySlashed.selector);
        bondApp.stateIsSupported(fp, emptyProof, _bondCandidate(1));
    }

    function test_honestPartyCanExitAfterRootChainRetirement() public {
        BondAppSol.FixedPart memory fp = _bondFixedPart();
        BondAppSol.RecoveredVariablePart[] memory emptyProof = new BondAppSol.RecoveredVariablePart[](0);

        vm.expectRevert(BondAppSol.notRetired.selector);
        bondApp.stateIsSupported(fp, emptyProof, _bondCandidate(1));

        bytes32 depDigest = rootChain.departureDigest(GENESIS_ROOT, 0, address(0xBEEF));
        (uint256 drx, uint256 dry, uint256 dz) = signer.sign(PARTY_SCALAR, depDigest);
        rootChain.finalizeDeparture(
            address(0xBEEF), RootChainSol.GroupSignature({commitmentX: drx, commitmentY: dry, z: dz})
        );

        (bool okExit,) = bondApp.stateIsSupported(fp, emptyProof, _bondCandidate(1));
        assertTrue(okExit);
    }
}
