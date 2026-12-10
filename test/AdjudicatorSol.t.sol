// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import {Test, Vm} from 'forge-std/Test.sol';
import {AdjudicatorSol, PoseidonT3} from 'env/armada-sol/AdjudicatorSol.sol';
import {Groth16Verifier} from 'env/armada-sol/Groth16Verifier.sol';
import {HubCustodianSol} from 'env/armada-sol/HubCustodianSol.sol';
import {PoolSol} from 'env/armada-sol/PoolSol.sol';
import {ConsensusAppSol} from 'env/armada-sol/ConsensusAppSol.sol';

/**
 * @dev A minimal test-only `appDefinition`: unanimous-consensus `stateIsSupported`, declared
 * directly against `AdjudicatorSol`'s own `FixedPart`/`RecoveredVariablePart` types so solc
 * computes the SAME selector (`0x9936d812`) `AdjudicatorSol.checkSupported`'s hardcoded
 * `staticcall` targets -- the REAL vendored `ConsensusAppSol.sol` (armada-laconic-mono @
 * 109790cd1) now compiles to the identical selector too, since both contracts' nested
 * `SingleAssetExit.assetMetadata` share one Lean-declared `struct AssetMetadata` type (the two
 * Charter-emitted contracts previously disagreed on this field's shape; armada-laconic-mono @
 * 109790cd1 unified it). Most tests below still use this lighter-weight stand-in for
 * unanimity/rejection coverage that does not need the real app;
 * `test_challenge_checkpoint_conclude_viaRealConsensusAppSol` below drives the full
 * `challenge`/`checkpoint`/`conclude` lifecycle against the REAL `ConsensusAppSol` instead,
 * zero mock app.
 */
contract TestConsensusApp {
    function stateIsSupported(
        AdjudicatorSol.FixedPart memory fixedPart,
        AdjudicatorSol.RecoveredVariablePart[] memory proof,
        AdjudicatorSol.RecoveredVariablePart memory candidate
    ) external pure returns (bool) {
        if (proof.length != 0) return false;
        uint256 fullMask = (uint256(1) << fixedPart.participants.length) - 1;
        return candidate.signedBy == fullMask;
    }
}

/**
 * @notice Full-stack integration test for the REAL Charter-emitted, full-Nitro-parity, note-native
 * `AdjudicatorSol.sol` (env/armada-sol/AdjudicatorSol.sol, armada-laconic-mono @ 109790cd1 ->
 * unified `SingleAssetExit.assetMetadata` with `ConsensusAppSol.sol` -- env/armada-sol/
 * adjudicator-sol-provenance.json),
 * deployed live alongside the REAL Charter `HubCustodianSol.sol` (a genuine 2-of-3 FROST group),
 * the real `FROSTExternal`, the vendored Charter `PoolSol.sol`, and the real Charter
 * `ConsensusAppSol.sol` as `appDefinition` -- ZERO delegate ECDSA keys, ZERO `ChannelAuth` stub,
 * ZERO legacy `whoSignedWhat`. A 2-party channel `[aliceEOA, hubCustodianSol]` is authorized by
 * `recoverSignedBy` two different ways in the SAME call: Alice's real secp256k1 ECDSA signature
 * recovers directly via `ecrecover`; the hub's real 96-byte FROST threshold signature is checked
 * live through `HubCustodianSol.isValidSignature(digest, raw96)` ->
 * `FROSTExternal.verifySignature(...)` -> the EIP-1271 magic value `0x1626ba7e`.
 * @dev Pinned to solc EXACTLY 0.8.31 by its own `import` of AdjudicatorSol.sol/HubCustodianSol.sol
 * (both pragma'd exactly 0.8.31, not a floor): it cannot share a compilation unit with
 * frost-secp256k1-evm (floor ^0.8.37), so the hub's FROST signatures are produced by a separate
 * contract (test/helpers/FrostOffchainSigner.sol) reached only through `deployCode` and a plain
 * interface -- never a Solidity import of that library (same cross-pragma bridge
 * test/HubCustodianSol.t.sol uses).
 */
interface IFrostOffchainSigner {
    function sign(uint256 scalar, bytes32 messageHash) external returns (uint256 rx, uint256 ry, uint256 z);
}

/**
 * @dev A minimal test-only stand-in for the pool AdjudicatorSol calls (`transact`/`transactOwned`/
 * `preimageOf`), typed directly against AdjudicatorSol's own nested structs so the selectors solc
 * computes for these functions match AdjudicatorSol's hardcoded ones exactly (0x407ae1b2,
 * 0x4b5d810b, 0xaea84375). Needed ONLY for the deposit/transfer tests that do not need a real BN254
 * Groth16 proof: a REAL PoolSol requires one verified through its split Groth16Verifier for either
 * `transact` or `transactOwned` (see test/CharterFullStack.t.sol, which drives that real path end
 * to end), which this narrower test does not produce, so this stand-in accepts any batch
 * unconditionally.
 */
contract DepositTestPool {
    mapping(bytes32 => AdjudicatorSol.CommitmentPreimage) internal preimages;

    function setPreimage(bytes32 commitment, AdjudicatorSol.CommitmentPreimage memory preimage) external {
        preimages[commitment] = preimage;
    }

    function preimageOf(bytes32 commitment) external view returns (AdjudicatorSol.CommitmentPreimage memory) {
        return preimages[commitment];
    }

    function transact(AdjudicatorSol.Transaction[] memory) external {}

    function transactOwned(AdjudicatorSol.Transaction[] memory) external {}
}

contract AdjudicatorSolTest is Test {
    /// @dev Must match foundry.toml's `libraries` pin for `env/armada-sol/HubCustodianSol.sol:FROST`.
    address internal constant FROST_LIB = 0x0000000000000000000000000000000000f2057E;
    /// @dev Must match foundry.toml's `libraries` pin for PoolSol's/AdjudicatorSol's PoseidonT3.
    address internal constant POSEIDON_T3 = 0x00000000000000000000000000000000000e0503;
    address internal constant POSEIDON_T4 = 0x00000000000000000000000000000000000E0504;
    /// @dev `statusOf` is AdjudicatorSol's 4th storage variable (slot 3): `configuredAssets` (0),
    /// `holdings` (1), `holdingsLock` (2), `statusOf` (3); `poolAddr` is immutable, no slot.
    uint256 internal constant STATUS_OF_SLOT = 3;

    uint256 internal constant HUB_SCALAR = uint256(keccak256('AdjudicatorSol hub FROST group'));
    uint256 internal aliceKey;
    uint256 internal wrongKey;
    address internal alice;
    address internal usdc;
    address internal other;

    IFrostOffchainSigner internal signer;
    HubCustodianSol internal hub;
    Groth16Verifier internal verifier;
    PoolSol internal pool;
    AdjudicatorSol internal adjudicator;
    ConsensusAppSol internal consensusApp;
    TestConsensusApp internal testAppDefinition;

    function setUp() public {
        // The real FROSTExternal (src/FROSTExternal.sol), etched at HubCustodianSol.sol's own
        // pinned link address -- never the revert-stub `library FROST` HubCustodianSol.sol
        // defines for standalone compilation.
        deployCodeTo('FROSTExternal.sol:FROST', FROST_LIB);
        signer = IFrostOffchainSigner(deployCode('FrostOffchainSigner.sol:FrostOffchainSigner'));

        aliceKey = uint256(keccak256('AdjudicatorSol alice'));
        alice = vm.addr(aliceKey);
        wrongKey = uint256(keccak256('AdjudicatorSol wrong signer'));
        usdc = makeAddr('usdc');
        other = makeAddr('other-asset');

        Vm.Wallet memory hubWallet = vm.createWallet(HUB_SCALAR);
        hub = new HubCustodianSol(hubWallet.publicKeyX, hubWallet.publicKeyY);

        _placePoseidon();
        verifier = new Groth16Verifier(address(this));
        pool = new PoolSol(address(this), address(this), address(verifier), 8, 0, 1);
        verifier.seal();
        consensusApp = new ConsensusAppSol();
        testAppDefinition = new TestConsensusApp();

        address[] memory assets = new address[](1);
        assets[0] = usdc;
        adjudicator = new AdjudicatorSol(address(pool), assets);
    }

    // ---- views ----------------------------------------------------------------------------

    function test_pool_returnsConfiguredPoolAddress() public view {
        assertEq(adjudicator.pool(), address(pool));
    }

    function test_isAsset_returnsConfiguredStatus() public view {
        assertTrue(adjudicator.isAsset(usdc));
        assertFalse(adjudicator.isAsset(other));
    }

    function test_depositBinding_matchesExpectedEncoding() public view {
        bytes32 channelId = keccak256('a-channel');
        assertEq(adjudicator.depositBinding(channelId, 123), keccak256(abi.encode(channelId, uint256(123))));
    }

    function test_heldValue_zeroForUnknownChannel() public view {
        assertEq(adjudicator.heldValue(usdc, keccak256('an-unknown-channel')), 0);
    }

    function test_getChannelId_matchesExpectedEncoding() public view {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        assertEq(adjudicator.getChannelId(fp), _channelId(fp));
    }

    /// @notice `armada-laconic-mono` @ `109790cd1` unified `ConsensusAppSol.sol`'s and
    /// `AdjudicatorSol.sol`'s `SingleAssetExit.assetMetadata` onto one shared Lean-declared
    /// `struct AssetMetadata` type, so `ConsensusAppSol.stateIsSupported`'s real compiled
    /// selector (`0x9936d812`, `forge inspect env/armada-sol/ConsensusAppSol.sol:ConsensusAppSol
    /// methods`) now matches `AdjudicatorSol.checkSupported`'s own hardcoded `staticcall` target
    /// exactly -- the REAL `ConsensusAppSol` now serves as a genuinely working `appDefinition`
    /// for this REAL `AdjudicatorSol`, zero mock app. Drives `challenge` -> `checkpoint` ->
    /// `conclude` against it end to end, with a real unanimous (alice ECDSA + hub FROST)
    /// candidate at every step.
    function test_challenge_checkpoint_conclude_viaRealConsensusAppSol() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPartFor(address(consensusApp), 1000);
        bytes32 channelId = _channelId(fp);

        // challenge: turnNum 1, unanimous, empty proof -- ConsensusAppSol.stateIsSupported
        // requires proof.length == 0 and candidate.signedBy == the full participant mask.
        AdjudicatorSol.VariablePart memory vp1 = _variablePart(1, false);
        bytes32 h1 = _stateHash(channelId, vp1);
        AdjudicatorSol.ChannelSignature[] memory sigs1 = new AdjudicatorSol.ChannelSignature[](2);
        sigs1[0] = _aliceSig(h1);
        sigs1[1] = _hubSig(h1);
        AdjudicatorSol.SignedVariablePart memory candidate1 =
            AdjudicatorSol.SignedVariablePart({variablePart: vp1, sigs: sigs1});
        AdjudicatorSol.SignedVariablePart[] memory proof = new AdjudicatorSol.SignedVariablePart[](0);

        vm.expectEmit(true, false, false, false, address(adjudicator));
        emit AdjudicatorSol.ChallengeRegistered(channelId, 0, proof, candidate1);
        adjudicator.challenge(fp, proof, candidate1, _aliceSig(keccak256(abi.encode(h1, 'forceMove'))));

        (uint256 turnNumRecordAfterChallenge, uint256 finalizesAtAfterChallenge, ) =
            _statusOf(address(adjudicator), channelId);
        assertEq(turnNumRecordAfterChallenge, 1);
        assertGt(finalizesAtAfterChallenge, 0);

        // checkpoint: turnNum 2, unanimous, empty proof -- clears the outstanding challenge.
        AdjudicatorSol.VariablePart memory vp2 = _variablePart(2, false);
        bytes32 h2 = _stateHash(channelId, vp2);
        AdjudicatorSol.ChannelSignature[] memory sigs2 = new AdjudicatorSol.ChannelSignature[](2);
        sigs2[0] = _aliceSig(h2);
        sigs2[1] = _hubSig(h2);
        AdjudicatorSol.SignedVariablePart memory candidate2 =
            AdjudicatorSol.SignedVariablePart({variablePart: vp2, sigs: sigs2});

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.ChallengeCleared(channelId, 2);
        adjudicator.checkpoint(fp, proof, candidate2);

        (uint256 turnNumRecordAfterCheckpoint, uint256 finalizesAtAfterCheckpoint, ) =
            _statusOf(address(adjudicator), channelId);
        assertEq(turnNumRecordAfterCheckpoint, 2);
        assertEq(finalizesAtAfterCheckpoint, 0);

        // conclude: a final state, unanimous -- `conclude` never calls `appDefinition`, but is
        // exercised here on the SAME real-ConsensusAppSol channel to close the full
        // challenge/checkpoint/conclude lifecycle against it end to end.
        AdjudicatorSol.VariablePart memory vp3 = _variablePart(3, true);
        bytes32 h3 = _stateHash(channelId, vp3);
        AdjudicatorSol.ChannelSignature[] memory sigs3 = new AdjudicatorSol.ChannelSignature[](2);
        sigs3[0] = _aliceSig(h3);
        sigs3[1] = _hubSig(h3);
        AdjudicatorSol.SignedVariablePart memory candidate3 =
            AdjudicatorSol.SignedVariablePart({variablePart: vp3, sigs: sigs3});

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.Concluded(channelId, block.timestamp);
        adjudicator.conclude(fp, candidate3);

        (uint256 turnNumRecordAfterConclude, uint256 finalizesAtAfterConclude, ) =
            _statusOf(address(adjudicator), channelId);
        assertEq(turnNumRecordAfterConclude, 0);
        assertEq(finalizesAtAfterConclude, block.timestamp);
    }

    // ---- challenge --------------------------------------------------------------------------

    function test_challenge_registersAndEmitsEvent() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.VariablePart memory vp = _variablePart(1, false);
        bytes32 h = _stateHash(channelId, vp);

        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(h);
        sigs[1] = _hubSig(h);
        AdjudicatorSol.SignedVariablePart memory candidate =
            AdjudicatorSol.SignedVariablePart({variablePart: vp, sigs: sigs});
        AdjudicatorSol.SignedVariablePart[] memory proof = new AdjudicatorSol.SignedVariablePart[](0);

        bytes32 challengeDigest = keccak256(abi.encode(h, 'forceMove'));
        AdjudicatorSol.ChannelSignature memory challengerSig = _aliceSig(challengeDigest);

        vm.expectEmit(true, false, false, false, address(adjudicator));
        emit AdjudicatorSol.ChallengeRegistered(channelId, 0, proof, candidate);
        adjudicator.challenge(fp, proof, candidate, challengerSig);

        (uint256 turnNumRecord, uint256 finalizesAt, ) = _statusOf(address(adjudicator), channelId);
        assertEq(turnNumRecord, 1);
        assertEq(finalizesAt, block.timestamp + 1000);
    }

    function test_challenge_rejectsUnauthorizedCandidateSignature() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.VariablePart memory vp = _variablePart(1, false);
        bytes32 h = _stateHash(channelId, vp);

        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _wrongSig(h); // signed by a key that is NOT alice's: unanimity fails
        sigs[1] = _hubSig(h);
        AdjudicatorSol.SignedVariablePart memory candidate =
            AdjudicatorSol.SignedVariablePart({variablePart: vp, sigs: sigs});
        AdjudicatorSol.SignedVariablePart[] memory proof = new AdjudicatorSol.SignedVariablePart[](0);
        AdjudicatorSol.ChannelSignature memory challengerSig = _hubSig(keccak256(abi.encode(h, 'forceMove')));

        vm.expectRevert(AdjudicatorSol.notSupported.selector);
        adjudicator.challenge(fp, proof, candidate, challengerSig);
    }

    function test_challenge_rejectsStaleTurnNum() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        AdjudicatorSol.VariablePart memory vp = _variablePart(1, false);
        bytes32 channelId = _channelId(fp);
        bytes32 h = _stateHash(channelId, vp);
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(h);
        sigs[1] = _hubSig(h);
        AdjudicatorSol.SignedVariablePart memory candidate =
            AdjudicatorSol.SignedVariablePart({variablePart: vp, sigs: sigs});
        AdjudicatorSol.SignedVariablePart[] memory proof = new AdjudicatorSol.SignedVariablePart[](0);
        AdjudicatorSol.ChannelSignature memory challengerSig = _aliceSig(keccak256(abi.encode(h, 'forceMove')));
        adjudicator.challenge(fp, proof, candidate, challengerSig);

        // Same turnNum again: not an increase over the stored turnNumRecord (1).
        vm.expectRevert(AdjudicatorSol.wrongChannelMode.selector);
        adjudicator.challenge(fp, proof, candidate, challengerSig);
    }

    // ---- checkpoint -------------------------------------------------------------------------

    function test_checkpoint_clearsChallengeAndEmits() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.VariablePart memory vp1 = _variablePart(1, false);
        bytes32 h1 = _stateHash(channelId, vp1);
        AdjudicatorSol.ChannelSignature[] memory sigs1 = new AdjudicatorSol.ChannelSignature[](2);
        sigs1[0] = _aliceSig(h1);
        sigs1[1] = _hubSig(h1);
        AdjudicatorSol.SignedVariablePart memory candidate1 =
            AdjudicatorSol.SignedVariablePart({variablePart: vp1, sigs: sigs1});
        AdjudicatorSol.SignedVariablePart[] memory proof = new AdjudicatorSol.SignedVariablePart[](0);
        adjudicator.challenge(fp, proof, candidate1, _aliceSig(keccak256(abi.encode(h1, 'forceMove'))));

        (, uint256 finalizesAtBefore, ) = _statusOf(address(adjudicator), channelId);
        assertGt(finalizesAtBefore, 0);

        AdjudicatorSol.VariablePart memory vp2 = _variablePart(2, false);
        bytes32 h2 = _stateHash(channelId, vp2);
        AdjudicatorSol.ChannelSignature[] memory sigs2 = new AdjudicatorSol.ChannelSignature[](2);
        sigs2[0] = _aliceSig(h2);
        sigs2[1] = _hubSig(h2);
        AdjudicatorSol.SignedVariablePart memory candidate2 =
            AdjudicatorSol.SignedVariablePart({variablePart: vp2, sigs: sigs2});

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.ChallengeCleared(channelId, 2);
        adjudicator.checkpoint(fp, proof, candidate2);

        (uint256 turnNumRecord, uint256 finalizesAt, ) = _statusOf(address(adjudicator), channelId);
        assertEq(turnNumRecord, 2);
        assertEq(finalizesAt, 0);
    }

    // ---- conclude ---------------------------------------------------------------------------

    function test_conclude_finalizesImmediatelyWithFinalState() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.VariablePart memory vp = _variablePart(1, true);
        bytes32 h = _stateHash(channelId, vp);
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(h);
        sigs[1] = _hubSig(h);
        AdjudicatorSol.SignedVariablePart memory candidate =
            AdjudicatorSol.SignedVariablePart({variablePart: vp, sigs: sigs});

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.Concluded(channelId, block.timestamp);
        adjudicator.conclude(fp, candidate);

        (uint256 turnNumRecord, uint256 finalizesAt, ) = _statusOf(address(adjudicator), channelId);
        assertEq(turnNumRecord, 0);
        assertEq(finalizesAt, block.timestamp);
    }

    function test_conclude_rejectsNonFinalState() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        AdjudicatorSol.VariablePart memory vp = _variablePart(1, false);
        bytes32 channelId = _channelId(fp);
        bytes32 h = _stateHash(channelId, vp);
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(h);
        sigs[1] = _hubSig(h);
        AdjudicatorSol.SignedVariablePart memory candidate =
            AdjudicatorSol.SignedVariablePart({variablePart: vp, sigs: sigs});

        vm.expectRevert(AdjudicatorSol.notFinalState.selector);
        adjudicator.conclude(fp, candidate);
    }

    // ---- depositFromNote --------------------------------------------------------------------

    function test_depositFromNote_rejectsNoCommitmentOutput() public {
        DepositTestPool mockPool = new DepositTestPool();
        address[] memory assets = new address[](1);
        assets[0] = usdc;
        AdjudicatorSol mockAdjudicator = new AdjudicatorSol(address(mockPool), assets);

        bytes32 channelId = keccak256('deposit-no-output');
        bytes32 binding = mockAdjudicator.depositBinding(channelId, 0);
        bytes32 expectedNpk = _ownedNpk(address(mockAdjudicator), 0);
        AdjudicatorSol.Transaction memory depositTx = _depositTx(
            binding, expectedNpk, AdjudicatorSol.TokenType.erc20, usdc, AdjudicatorSol.UnshieldType.none, address(mockAdjudicator)
        );
        depositTx.boundParams.publicOutputs[0].value = 1000;
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = depositTx;

        // `depositTx.commitments` is left empty: `mockPool.transact(...)` (a no-op stand-in, so
        // the real pool's own validation is not under test here -- see `_depositedMockChannel`
        // for the real success path) returns, but AdjudicatorSol's own post-call guard
        // (`0 < transaction.commitments.length`) still reverts.
        vm.expectRevert(AdjudicatorSol.noOutput.selector);
        mockAdjudicator.depositFromNote(channelId, 0, 0, 0, txs, new AdjudicatorSol.Transaction[](0));
    }

    function test_depositFromNote_rejectsUnshieldNormal() public {
        bytes32 channelId = keccak256('deposit-unshield-normal');
        bytes32 binding = adjudicator.depositBinding(channelId, 0);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            binding,
            _ownedNpk(address(adjudicator), 0),
            AdjudicatorSol.TokenType.erc20,
            usdc,
            AdjudicatorSol.UnshieldType.normal, // must be `none`
            address(adjudicator)
        );
        vm.expectRevert(AdjudicatorSol.mustNotUnshield.selector);
        adjudicator.depositFromNote(channelId, 0, 0, 0, txs, new AdjudicatorSol.Transaction[](0));
    }

    function test_depositFromNote_rejectsWrongAdaptContract() public {
        bytes32 channelId = keccak256('deposit-wrong-adapt-contract');
        bytes32 binding = adjudicator.depositBinding(channelId, 0);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            binding,
            _ownedNpk(address(adjudicator), 0),
            AdjudicatorSol.TokenType.erc20,
            usdc,
            AdjudicatorSol.UnshieldType.none,
            address(0xBEEF) // NOT the adjudicator
        );
        vm.expectRevert(AdjudicatorSol.wrongAdaptContract.selector);
        adjudicator.depositFromNote(channelId, 0, 0, 0, txs, new AdjudicatorSol.Transaction[](0));
    }

    function test_depositFromNote_rejectsWrongAdaptParams() public {
        bytes32 channelId = keccak256('deposit-wrong-adapt-params');
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            keccak256('not-the-real-binding'),
            _ownedNpk(address(adjudicator), 0),
            AdjudicatorSol.TokenType.erc20,
            usdc,
            AdjudicatorSol.UnshieldType.none,
            address(adjudicator)
        );
        vm.expectRevert(AdjudicatorSol.wrongAdaptParams.selector);
        adjudicator.depositFromNote(channelId, 0, 0, 0, txs, new AdjudicatorSol.Transaction[](0));
    }

    function test_depositFromNote_rejectsUnconfiguredAsset() public {
        bytes32 channelId = keccak256('deposit-unconfigured-asset');
        bytes32 binding = adjudicator.depositBinding(channelId, 0);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            binding,
            _ownedNpk(address(adjudicator), 0),
            AdjudicatorSol.TokenType.erc20,
            other, // NOT configured
            AdjudicatorSol.UnshieldType.none,
            address(adjudicator)
        );
        vm.expectRevert(AdjudicatorSol.assetNotConfigured.selector);
        adjudicator.depositFromNote(channelId, 0, 0, 0, txs, new AdjudicatorSol.Transaction[](0));
    }

    function test_depositFromNote_rejectsWrongExpectedHeld() public {
        bytes32 channelId = keccak256('deposit-wrong-expected-held');
        uint256 expectedHeld = 100; // nothing was ever deposited: actual held is 0
        bytes32 binding = adjudicator.depositBinding(channelId, expectedHeld);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            binding,
            _ownedNpk(address(adjudicator), 0),
            AdjudicatorSol.TokenType.erc20,
            usdc,
            AdjudicatorSol.UnshieldType.none,
            address(adjudicator)
        );
        vm.expectRevert(AdjudicatorSol.heldMismatch.selector);
        adjudicator.depositFromNote(channelId, expectedHeld, 0, 0, txs, new AdjudicatorSol.Transaction[](0));
    }

    function test_depositFromNote_rejectsNonErc20() public {
        bytes32 channelId = keccak256('deposit-non-erc20');
        bytes32 binding = adjudicator.depositBinding(channelId, 0);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            binding,
            _ownedNpk(address(adjudicator), 0),
            AdjudicatorSol.TokenType.erc721,
            usdc,
            AdjudicatorSol.UnshieldType.none,
            address(adjudicator)
        );
        vm.expectRevert(AdjudicatorSol.notErc20.selector);
        adjudicator.depositFromNote(channelId, 0, 0, 0, txs, new AdjudicatorSol.Transaction[](0));
    }

    // ---- deposit against a real mock pool, then transfer guards ----------------------------

    function test_transfer_rejectsIndices() public {
        bytes32 channelId = keccak256('indices-not-supported-channel');
        AdjudicatorSol.SingleAssetExit[] memory outcome = new AdjudicatorSol.SingleAssetExit[](1);
        outcome[0] = _emptyExit(usdc);
        bytes memory outcomeBytes = abi.encode(outcome);
        // `indices.length == 0` is checked before the channel's finalization status, so an
        // unfinalized (even unknown) channel still reaches `indicesNotSupported`.
        vm.expectRevert(AdjudicatorSol.indicesNotSupported.selector);
        adjudicator.transfer(0, channelId, outcomeBytes, bytes32(0), new uint256[](1), 0, new AdjudicatorSol.Transaction[](0));
    }

    function test_depositFromNote_thenTransfer_rejectsNotSingleTransaction() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPartNoncedFor(address(testAppDefinition), 1000, 7);
        (AdjudicatorSol mockAdjudicator, bytes32 channelId, uint120 depositValue) = _depositedMockChannel(fp);

        AdjudicatorSol.Allocation[] memory allocations = new AdjudicatorSol.Allocation[](1);
        allocations[0] = AdjudicatorSol.Allocation({
            destination: bytes32(uint256(uint160(alice))),
            amount: uint256(depositValue),
            allocationType: 0,
            metadata: ''
        });
        AdjudicatorSol.SingleAssetExit[] memory outcome = new AdjudicatorSol.SingleAssetExit[](1);
        outcome[0] = AdjudicatorSol.SingleAssetExit({
            asset: usdc,
            assetMetadata: AdjudicatorSol.AssetMetadata({assetType: AdjudicatorSol.AssetType.defaultAsset, metadata: ''}),
            allocations: allocations
        });
        bytes memory outcomeBytes = abi.encode(outcome);
        AdjudicatorSol.VariablePart memory vp =
            AdjudicatorSol.VariablePart({outcome: outcome, appData: '', turnNum: 1, isFinal: true});
        bytes32 stateHash = _stateHash(channelId, vp);
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(stateHash);
        sigs[1] = _hubSig(stateHash);
        mockAdjudicator.conclude(fp, AdjudicatorSol.SignedVariablePart({variablePart: vp, sigs: sigs}));

        vm.expectRevert(AdjudicatorSol.notSingleTransaction.selector);
        mockAdjudicator.transfer(0, channelId, outcomeBytes, stateHash, new uint256[](0), 0, new AdjudicatorSol.Transaction[](0));
    }

    function test_transfer_rejectsPreFinalization() public {
        bytes32 channelId = keccak256('never-finalized-channel');
        AdjudicatorSol.SingleAssetExit[] memory outcome = new AdjudicatorSol.SingleAssetExit[](1);
        outcome[0] = _emptyExit(usdc);
        bytes memory outcomeBytes = abi.encode(outcome);
        vm.expectRevert(AdjudicatorSol.notFinalized.selector);
        adjudicator.transfer(0, channelId, outcomeBytes, bytes32(0), new uint256[](0), 0, new AdjudicatorSol.Transaction[](0));
    }

    function test_transfer_rejectsWrongFingerprint() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.SingleAssetExit[] memory outcome = new AdjudicatorSol.SingleAssetExit[](1);
        outcome[0] = _emptyExit(usdc);
        bytes memory outcomeBytes = abi.encode(outcome);
        AdjudicatorSol.VariablePart memory vp =
            AdjudicatorSol.VariablePart({outcome: outcome, appData: '', turnNum: 1, isFinal: true});
        bytes32 realStateHash = _stateHash(channelId, vp);
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(realStateHash);
        sigs[1] = _hubSig(realStateHash);
        adjudicator.conclude(fp, AdjudicatorSol.SignedVariablePart({variablePart: vp, sigs: sigs}));

        bytes32 wrongStateHash = keccak256('not-the-real-signed-state');
        vm.expectRevert(AdjudicatorSol.fingerprintMismatch.selector);
        adjudicator.transfer(0, channelId, outcomeBytes, wrongStateHash, new uint256[](0), 0, new AdjudicatorSol.Transaction[](0));
    }

    // ---- helpers ------------------------------------------------------------------------------

    /// @dev Deploys a fresh AdjudicatorSol against a `DepositTestPool` mock, deposits `1000` of
    /// `usdc` into the channel `fp` (by `getChannelId`) identifies through a real
    /// `depositFromNote` call, and returns the setup for a `conclude`/`transfer` test to build on.
    function _depositedMockChannel(AdjudicatorSol.FixedPart memory fp)
        internal
        returns (AdjudicatorSol mockAdjudicator, bytes32 channelId, uint120 depositValue)
    {
        DepositTestPool mockPool = new DepositTestPool();
        address[] memory assets = new address[](1);
        assets[0] = usdc;
        mockAdjudicator = new AdjudicatorSol(address(mockPool), assets);
        channelId = _channelId(fp);
        depositValue = 1000;
        bytes32 newCommitment = keccak256('deposited-note');
        bytes32 expectedNpk = _ownedNpk(address(mockAdjudicator), 0);
        mockPool.setPreimage(
            newCommitment,
            AdjudicatorSol.CommitmentPreimage({
                npk: expectedNpk,
                token: AdjudicatorSol.TokenData({
                    tokenType: AdjudicatorSol.TokenType.erc20,
                    tokenAddress: usdc,
                    tokenSubID: 0
                }),
                value: depositValue
            })
        );

        bytes32 binding = mockAdjudicator.depositBinding(channelId, 0);
        AdjudicatorSol.Transaction memory depositTx = _depositTx(
            binding, expectedNpk, AdjudicatorSol.TokenType.erc20, usdc, AdjudicatorSol.UnshieldType.none, address(mockAdjudicator)
        );
        depositTx.boundParams.publicOutputs[0].value = depositValue;
        bytes32[] memory commitments = new bytes32[](1);
        commitments[0] = newCommitment;
        depositTx.commitments = commitments;
        AdjudicatorSol.Transaction[] memory deposits = new AdjudicatorSol.Transaction[](1);
        deposits[0] = depositTx;
        mockAdjudicator.depositFromNote(channelId, 0, 0, 0, deposits, new AdjudicatorSol.Transaction[](0));
        assertEq(mockAdjudicator.heldValue(usdc, channelId), uint256(depositValue));
    }

    /// @dev Put the circomlib Poseidon libraries at the addresses PoolSol.sol/AdjudicatorSol.sol
    /// link against (foundry.toml's `libraries` pin), the same way test/helpers/ArmadaNotes.sol's
    /// `placePoseidon` does -- inlined here since that library's pragma (0.8.17) cannot be
    /// imported into this file's exact 0.8.31 pin.
    function _placePoseidon() internal {
        string memory json = vm.readFile('lib/armada-poc/lib/poseidon_bytecode.json');
        _etch(POSEIDON_T3, vm.parseJsonBytes(json, '.PoseidonT3.bytecode'));
        _etch(POSEIDON_T4, vm.parseJsonBytes(json, '.PoseidonT4.bytecode'));
    }

    function _etch(address target, bytes memory creationCode) internal {
        address deployed;
        assembly {
            deployed := create(0, add(creationCode, 0x20), mload(creationCode))
        }
        require(deployed != address(0), 'Poseidon deployment failed');
        vm.etch(target, deployed.code);
    }

    /// @dev Mirrors AdjudicatorSol's own (internal) `ownedNpk`: `PoseidonT3.poseidon([address, random])`
    /// where `address` is the adjudicator contract whose `depositFromNote`/`transfer` is under test
    /// -- NOT this test contract's own address. Linked against the SAME real circomlib PoseidonT3
    /// bytecode `_placePoseidon` etches (foundry.toml's `env/armada-sol/AdjudicatorSol.sol:PoseidonT3` pin).
    function _ownedNpk(address adjudicatorAddr, uint256 random) internal pure returns (bytes32) {
        return PoseidonT3.poseidon([bytes32(uint256(uint160(adjudicatorAddr))), bytes32(random)]);
    }

    function _fixedPart(uint256 duration) internal view returns (AdjudicatorSol.FixedPart memory) {
        return _fixedPartFor(address(testAppDefinition), duration);
    }

    function _fixedPartFor(address appDefinition, uint256 duration)
        internal
        view
        returns (AdjudicatorSol.FixedPart memory)
    {
        return _fixedPartNoncedFor(appDefinition, duration, 1);
    }

    function _fixedPartNoncedFor(address appDefinition, uint256 duration, uint64 nonce)
        internal
        view
        returns (AdjudicatorSol.FixedPart memory fp)
    {
        address[] memory participants = new address[](2);
        participants[0] = alice;
        participants[1] = address(hub);
        fp = AdjudicatorSol.FixedPart({
            participants: participants,
            channelNonce: nonce,
            appDefinition: appDefinition,
            challengeDuration: uint48(duration)
        });
    }

    function _variablePart(uint256 turnNum, bool isFinal) internal pure returns (AdjudicatorSol.VariablePart memory) {
        return
            AdjudicatorSol.VariablePart({
                outcome: new AdjudicatorSol.SingleAssetExit[](0),
                appData: '',
                turnNum: uint48(turnNum),
                isFinal: isFinal
            });
    }

    function _emptyExit(address asset) internal pure returns (AdjudicatorSol.SingleAssetExit memory) {
        return
            AdjudicatorSol.SingleAssetExit({
                asset: asset,
                assetMetadata: AdjudicatorSol.AssetMetadata({assetType: AdjudicatorSol.AssetType.defaultAsset, metadata: ''}),
                allocations: new AdjudicatorSol.Allocation[](0)
            });
    }

    function _depositTx(
        bytes32 adaptParams,
        bytes32 npk,
        AdjudicatorSol.TokenType tokenType,
        address asset,
        AdjudicatorSol.UnshieldType unshieldType,
        address adaptContract
    ) internal pure returns (AdjudicatorSol.Transaction memory) {
        AdjudicatorSol.CommitmentPreimage[] memory publicOutputs = new AdjudicatorSol.CommitmentPreimage[](1);
        publicOutputs[0] = AdjudicatorSol.CommitmentPreimage({
            npk: npk,
            token: AdjudicatorSol.TokenData({tokenType: tokenType, tokenAddress: asset, tokenSubID: 0}),
            value: 0
        });
        AdjudicatorSol.BoundParams memory bp = AdjudicatorSol.BoundParams({
            treeNumber: 0,
            minGasPrice: 0,
            unshield: unshieldType,
            chainID: 0,
            adaptContract: adaptContract,
            adaptParams: adaptParams,
            commitmentCiphertext: new AdjudicatorSol.CommitmentCiphertext[](0),
            ownerField: bytes32(0),
            publicOutputs: publicOutputs
        });
        return
            AdjudicatorSol.Transaction({
                proof: AdjudicatorSol.SnarkProof({
                    a: AdjudicatorSol.G1Point(0, 0),
                    b: AdjudicatorSol.G2Point([uint256(0), 0], [uint256(0), 0]),
                    c: AdjudicatorSol.G1Point(0, 0)
                }),
                merkleRoot: bytes32(0),
                nullifiers: new bytes32[](0),
                commitments: new bytes32[](0),
                boundParams: bp,
                unshieldPreimage: AdjudicatorSol.CommitmentPreimage({
                    npk: bytes32(0),
                    token: AdjudicatorSol.TokenData({tokenType: AdjudicatorSol.TokenType.erc20, tokenAddress: address(0), tokenSubID: 0}),
                    value: 0
                })
            });
    }

    /// @dev Mirrors AdjudicatorSol's own (internal, unreachable from a test) `getChannelIdOf`.
    function _channelId(AdjudicatorSol.FixedPart memory fp) internal pure returns (bytes32) {
        return keccak256(abi.encode(fp.participants, fp.channelNonce, fp.appDefinition, fp.challengeDuration));
    }

    /// @dev Mirrors AdjudicatorSol's own (internal) `stateHashOf`.
    function _stateHash(bytes32 channelId, AdjudicatorSol.VariablePart memory vp) internal pure returns (bytes32) {
        return keccak256(abi.encode(channelId, vp.appData, vp.outcome, vp.turnNum, vp.isFinal));
    }

    function _statusOf(address at, bytes32 channelId)
        internal
        view
        returns (uint256 turnNumRecord, uint256 finalizesAt, bytes32 fingerprint)
    {
        bytes32 base = keccak256(abi.encode(channelId, STATUS_OF_SLOT));
        turnNumRecord = uint256(vm.load(at, base));
        finalizesAt = uint256(vm.load(at, bytes32(uint256(base) + 1)));
        fingerprint = vm.load(at, bytes32(uint256(base) + 2));
    }

    function _aliceSig(bytes32 digest) internal view returns (AdjudicatorSol.ChannelSignature memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(aliceKey, digest);
        return AdjudicatorSol.ChannelSignature({v: v, r: r, s: s, raw: ''});
    }

    function _wrongSig(bytes32 digest) internal view returns (AdjudicatorSol.ChannelSignature memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(wrongKey, digest);
        return AdjudicatorSol.ChannelSignature({v: v, r: r, s: s, raw: ''});
    }

    function _hubSig(bytes32 digest) internal returns (AdjudicatorSol.ChannelSignature memory) {
        (uint256 rx, uint256 ry, uint256 z) = signer.sign(HUB_SCALAR, digest);
        bytes memory raw = abi.encode(HubCustodianSol.GroupSignature(rx, ry, z));
        return AdjudicatorSol.ChannelSignature({v: 0, r: 0, s: 0, raw: raw});
    }
}
