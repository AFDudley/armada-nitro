// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import {Test, Vm} from 'forge-std/Test.sol';
import {AdjudicatorSol} from 'env/armada-sol/AdjudicatorSol.sol';
import {HubCustodianSol} from 'env/armada-sol/HubCustodianSol.sol';
import {PoolSol} from 'env/armada-sol/PoolSol.sol';

/**
 * @notice Full-stack integration test for the REAL Charter-emitted, note-native
 * `AdjudicatorSol.sol` (env/armada-sol/AdjudicatorSol.sol, armada-laconic-mono @ d10e063492 --
 * env/armada-sol/adjudicator-sol-provenance.json), deployed live alongside the REAL Charter
 * `HubCustodianSol.sol` (a genuine 2-of-3 FROST group), the real `FROSTExternal`, and the
 * vendored Charter `PoolSol.sol` -- ZERO delegate ECDSA keys, ZERO `ChannelAuth` stub. A 2-party
 * channel `[aliceEOA, hubCustodianSol]` is authorized by `isAuthorizedBy` two different ways in
 * the SAME call: Alice's real secp256k1 ECDSA signature recovers directly via `ecrecover`; the
 * hub's real 96-byte FROST threshold signature is checked live through
 * `AdjudicatorSol.isAuthorizedBy` -> `HubCustodianSol.isValidSignature(digest, raw96)` ->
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
 * 0x4b5d810b, 0xaea84375). Needed ONLY for the one test that drives a genuine deposit then an
 * over-allocation transfer: the REAL vendored env/armada-sol/PoolSol.sol (the monorepo commit
 * armada_sol.py's plain PoolSol deploy currently vendors) predates AdjudicatorSol's expectation
 * of a PUBLIC `preimageOf(bytes32)` getter -- its own `preimageOf` is an internal mapping, so no
 * such selector exists in its real bytecode (confirmed against
 * armada-laconic-mono's feat-poolsol-real PoolSol.sol, which adds that getter). `transact`/
 * `transactOwned` already match by field-identical struct shape; a REAL pool requires a real
 * Groth16 proof for either, which this test cannot produce, so this stand-in accepts any batch.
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
    /// @dev Must match foundry.toml's `libraries` pin for PoolSol's PoseidonT3/PoseidonT4.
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
    PoolSol internal pool;
    AdjudicatorSol internal adjudicator;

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
        pool = new PoolSol(address(this), address(this), 8, 0, 1);
        pool.seal();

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

    // ---- challenge --------------------------------------------------------------------------

    function test_challenge_registersAndEmitsEvent() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.VariablePart[] memory vps = new AdjudicatorSol.VariablePart[](1);
        vps[0] = _variablePart(1, false, '');
        bytes32 h = _stateHash(channelId, vps[0]);

        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(h);
        sigs[1] = _hubSig(h);

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.ChallengeRegistered(channelId, 1, block.timestamp + 1000, address(this));
        adjudicator.challenge(fp, 1, vps, sigs, sigs[0]);

        (uint256 turnNumRecord, uint256 finalizesAt, ) = _statusOf(address(adjudicator), channelId);
        assertEq(turnNumRecord, 1);
        assertEq(finalizesAt, block.timestamp + 1000);
    }

    function test_challenge_rejectsWrongChainId() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        fp.chainId = block.chainid + 1;
        AdjudicatorSol.VariablePart[] memory vps = new AdjudicatorSol.VariablePart[](1);
        vps[0] = _variablePart(1, false, '');
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = AdjudicatorSol.ChannelSignature(0, 0, 0, '');
        sigs[1] = sigs[0];

        vm.expectRevert(AdjudicatorSol.wrongChainId.selector);
        adjudicator.challenge(fp, 1, vps, sigs, sigs[0]);
    }

    function test_challenge_rejectsUnauthorizedSignature() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.VariablePart[] memory vps = new AdjudicatorSol.VariablePart[](1);
        vps[0] = _variablePart(1, false, '');
        bytes32 h = _stateHash(channelId, vps[0]);

        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _wrongSig(h); // signed by a key that is NOT alice's
        sigs[1] = _hubSig(h);

        vm.expectRevert(AdjudicatorSol.notAuthorized.selector);
        adjudicator.challenge(fp, 1, vps, sigs, sigs[0]);
    }

    function test_challenge_rejectsStaleTurnNum() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.VariablePart[] memory vps = new AdjudicatorSol.VariablePart[](1);
        vps[0] = _variablePart(1, false, '');
        bytes32 h = _stateHash(channelId, vps[0]);
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(h);
        sigs[1] = _hubSig(h);
        adjudicator.challenge(fp, 1, vps, sigs, sigs[0]);

        // Same turnNum again: not an increase over the stored turnNumRecord (1).
        vm.expectRevert(AdjudicatorSol.notIncreasing.selector);
        adjudicator.challenge(fp, 1, vps, sigs, sigs[0]);
    }

    // ---- checkpoint -------------------------------------------------------------------------

    function test_checkpoint_clearsChallengeAndEmits() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.VariablePart[] memory vps1 = new AdjudicatorSol.VariablePart[](1);
        vps1[0] = _variablePart(1, false, '');
        bytes32 h1 = _stateHash(channelId, vps1[0]);
        AdjudicatorSol.ChannelSignature[] memory sigs1 = new AdjudicatorSol.ChannelSignature[](2);
        sigs1[0] = _aliceSig(h1);
        sigs1[1] = _hubSig(h1);
        adjudicator.challenge(fp, 1, vps1, sigs1, sigs1[0]);

        (, uint256 finalizesAtBefore, ) = _statusOf(address(adjudicator), channelId);
        assertGt(finalizesAtBefore, 0);

        AdjudicatorSol.VariablePart[] memory vps2 = new AdjudicatorSol.VariablePart[](1);
        vps2[0] = _variablePart(2, false, '');
        bytes32 h2 = _stateHash(channelId, vps2[0]);
        AdjudicatorSol.ChannelSignature[] memory sigs2 = new AdjudicatorSol.ChannelSignature[](2);
        sigs2[0] = _aliceSig(h2);
        sigs2[1] = _hubSig(h2);

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.ChallengeCleared(channelId, 2);
        adjudicator.checkpoint(fp, 2, vps2, sigs2);

        (uint256 turnNumRecord, uint256 finalizesAt, ) = _statusOf(address(adjudicator), channelId);
        assertEq(turnNumRecord, 2);
        assertEq(finalizesAt, 0);
    }

    // ---- conclude ---------------------------------------------------------------------------

    function test_conclude_finalizesImmediatelyWithFinalState() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.VariablePart memory vp = _variablePart(1, true, '');
        bytes32 h = _stateHash(channelId, vp);
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(h);
        sigs[1] = _hubSig(h);

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.Concluded(channelId, block.timestamp);
        adjudicator.conclude(fp, vp, sigs);

        (uint256 turnNumRecord, uint256 finalizesAt, ) = _statusOf(address(adjudicator), channelId);
        assertEq(turnNumRecord, 0);
        assertEq(finalizesAt, block.timestamp);
    }

    // ---- transfer guards ---------------------------------------------------------------------
    //
    // transfer()'s own `outcomeMismatch` check (`keccak256(abi.encode(exit)) == outcomeHash`) and
    // its `fingerprintMismatch` check both constrain the SAME `(stateHash, outcomeHash)` pair
    // against `statusOf[channelId].fingerprint`. Driving that pair honestly through `conclude`
    // would require a `VariablePart.outcome` whose OWN `abi.encode` reproduces `abi.encode(exit)`
    // byte-for-byte (a `bytes`-of-`bytes` vs. a `bytes`-of-`struct` ABI encoding -- not something
    // this scope defines a convention for). These tests instead write `statusOf` directly via
    // `vm.store` to isolate transfer()'s own guards from the separately, genuinely tested
    // challenge/checkpoint/conclude lifecycle above.

    function test_transfer_rejectsPreFinalization() public {
        bytes32 channelId = keccak256('never-finalized-channel');
        AdjudicatorSol.SingleAssetExit memory exit = _emptyExit(usdc);
        vm.expectRevert(AdjudicatorSol.notFinalized.selector);
        adjudicator.transfer(usdc, channelId, bytes32(0), bytes32(0), exit, new AdjudicatorSol.Transaction[](0));
    }

    function test_transfer_rejectsWrongFingerprint() public {
        bytes32 channelId = keccak256('wrong-fingerprint-channel');
        AdjudicatorSol.SingleAssetExit memory exit = _emptyExit(usdc);
        bytes32 outcomeHash = keccak256(abi.encode(exit));
        bytes32 realStateHash = keccak256('the-real-signed-state');
        _setStatus(address(adjudicator), channelId, 0, block.timestamp, _fingerprint(realStateHash, outcomeHash));

        bytes32 wrongStateHash = keccak256('not-the-real-signed-state');
        vm.expectRevert(AdjudicatorSol.fingerprintMismatch.selector);
        adjudicator.transfer(usdc, channelId, outcomeHash, wrongStateHash, exit, new AdjudicatorSol.Transaction[](0));
    }

    function test_transfer_rejectsZeroHoldings() public {
        bytes32 channelId = keccak256('zero-holdings-channel');
        AdjudicatorSol.SingleAssetExit memory exit = _emptyExit(usdc);
        bytes32 outcomeHash = keccak256(abi.encode(exit));
        bytes32 stateHash = keccak256('zero-holdings-state');
        _setStatus(address(adjudicator), channelId, 0, block.timestamp, _fingerprint(stateHash, outcomeHash));

        vm.expectRevert(AdjudicatorSol.noHoldings.selector);
        adjudicator.transfer(usdc, channelId, outcomeHash, stateHash, exit, new AdjudicatorSol.Transaction[](0));
    }

    function test_transfer_rejectsOverAllocation() public {
        DepositTestPool mockPool = new DepositTestPool();
        address[] memory assets = new address[](1);
        assets[0] = usdc;
        AdjudicatorSol mockAdjudicator = new AdjudicatorSol(address(mockPool), assets);

        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        uint120 depositValue = 1000;
        bytes32 newCommitment = keccak256('over-allocation-note');
        mockPool.setPreimage(
            newCommitment,
            AdjudicatorSol.CommitmentPreimage({
                npk: bytes32(uint256(uint160(address(mockAdjudicator)))),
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
            binding,
            bytes32(uint256(uint160(address(mockAdjudicator)))),
            AdjudicatorSol.TokenType.erc20,
            usdc,
            AdjudicatorSol.UnshieldType.normal,
            address(mockAdjudicator)
        );
        depositTx.unshieldPreimage.value = depositValue;
        bytes32[] memory commitments = new bytes32[](1);
        commitments[0] = newCommitment;
        depositTx.commitments = commitments;
        AdjudicatorSol.Transaction[] memory deposits = new AdjudicatorSol.Transaction[](1);
        deposits[0] = depositTx;
        mockAdjudicator.depositFromNote(channelId, 0, deposits);
        assertEq(mockAdjudicator.heldValue(usdc, channelId), uint256(depositValue));

        AdjudicatorSol.Allocation[] memory allocations = new AdjudicatorSol.Allocation[](1);
        allocations[0] = AdjudicatorSol.Allocation({
            destination: bytes32(uint256(uint160(alice))),
            amount: uint256(depositValue) + 1,
            allocationType: 0,
            metadata: ''
        });
        AdjudicatorSol.SingleAssetExit memory exit = AdjudicatorSol.SingleAssetExit({
            asset: usdc,
            assetMetadata: '',
            allocations: allocations
        });
        bytes32 outcomeHash = keccak256(abi.encode(exit));
        bytes32 stateHash = keccak256('over-allocation-state');
        _setStatus(address(mockAdjudicator), channelId, 0, block.timestamp, _fingerprint(stateHash, outcomeHash));

        vm.expectRevert(AdjudicatorSol.overAllocation.selector);
        mockAdjudicator.transfer(usdc, channelId, outcomeHash, stateHash, exit, new AdjudicatorSol.Transaction[](0));
    }

    // ---- depositFromNote guards ---------------------------------------------------------------

    function test_depositFromNote_rejectsWrongAdaptContract() public {
        bytes32 channelId = keccak256('deposit-wrong-adapt-contract');
        bytes32 binding = adjudicator.depositBinding(channelId, 0);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            binding,
            bytes32(uint256(uint160(address(adjudicator)))),
            AdjudicatorSol.TokenType.erc20,
            usdc,
            AdjudicatorSol.UnshieldType.normal,
            address(0xBEEF) // NOT the adjudicator
        );
        vm.expectRevert(AdjudicatorSol.wrongAdaptContract.selector);
        adjudicator.depositFromNote(channelId, 0, txs);
    }

    function test_depositFromNote_rejectsWrongAdaptParams() public {
        bytes32 channelId = keccak256('deposit-wrong-adapt-params');
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            keccak256('not-the-real-binding'),
            bytes32(uint256(uint160(address(adjudicator)))),
            AdjudicatorSol.TokenType.erc20,
            usdc,
            AdjudicatorSol.UnshieldType.normal,
            address(adjudicator)
        );
        vm.expectRevert(AdjudicatorSol.wrongAdaptParams.selector);
        adjudicator.depositFromNote(channelId, 0, txs);
    }

    function test_depositFromNote_rejectsUnconfiguredAsset() public {
        bytes32 channelId = keccak256('deposit-unconfigured-asset');
        bytes32 binding = adjudicator.depositBinding(channelId, 0);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            binding,
            bytes32(uint256(uint160(address(adjudicator)))),
            AdjudicatorSol.TokenType.erc20,
            other, // NOT configured
            AdjudicatorSol.UnshieldType.normal,
            address(adjudicator)
        );
        vm.expectRevert(AdjudicatorSol.assetNotConfigured.selector);
        adjudicator.depositFromNote(channelId, 0, txs);
    }

    function test_depositFromNote_rejectsWrongExpectedHeld() public {
        bytes32 channelId = keccak256('deposit-wrong-expected-held');
        uint256 expectedHeld = 100; // nothing was ever deposited: actual held is 0
        bytes32 binding = adjudicator.depositBinding(channelId, expectedHeld);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            binding,
            bytes32(uint256(uint160(address(adjudicator)))),
            AdjudicatorSol.TokenType.erc20,
            usdc,
            AdjudicatorSol.UnshieldType.normal,
            address(adjudicator)
        );
        vm.expectRevert(AdjudicatorSol.heldMismatch.selector);
        adjudicator.depositFromNote(channelId, expectedHeld, txs);
    }

    function test_depositFromNote_rejectsNonErc20() public {
        bytes32 channelId = keccak256('deposit-non-erc20');
        bytes32 binding = adjudicator.depositBinding(channelId, 0);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            binding,
            bytes32(uint256(uint160(address(adjudicator)))),
            AdjudicatorSol.TokenType.erc721,
            usdc,
            AdjudicatorSol.UnshieldType.normal,
            address(adjudicator)
        );
        vm.expectRevert(AdjudicatorSol.notErc20.selector);
        adjudicator.depositFromNote(channelId, 0, txs);
    }

    function test_depositFromNote_rejectsNonNormalUnshield() public {
        bytes32 channelId = keccak256('deposit-non-normal-unshield');
        bytes32 binding = adjudicator.depositBinding(channelId, 0);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = _depositTx(
            binding,
            bytes32(uint256(uint160(address(adjudicator)))),
            AdjudicatorSol.TokenType.erc20,
            usdc,
            AdjudicatorSol.UnshieldType.none,
            address(adjudicator)
        );
        vm.expectRevert(AdjudicatorSol.notAnUnshield.selector);
        adjudicator.depositFromNote(channelId, 0, txs);
    }

    // ---- helpers ------------------------------------------------------------------------------

    /// @dev Put the circomlib Poseidon libraries at the addresses PoolSol.sol links against
    /// (foundry.toml's `libraries` pin), the same way test/helpers/ArmadaNotes.sol's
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

    function _fixedPart(uint256 duration) internal view returns (AdjudicatorSol.FixedPart memory fp) {
        address[] memory participants = new address[](2);
        participants[0] = alice;
        participants[1] = address(hub);
        fp = AdjudicatorSol.FixedPart({
            participants: participants,
            chainId: block.chainid,
            challengeDuration: duration
        });
    }

    function _variablePart(uint256 turnNum, bool isFinal, bytes memory outcome)
        internal
        pure
        returns (AdjudicatorSol.VariablePart memory)
    {
        return AdjudicatorSol.VariablePart({outcome: outcome, appData: '', turnNum: turnNum, isFinal: isFinal});
    }

    function _emptyExit(address asset) internal pure returns (AdjudicatorSol.SingleAssetExit memory) {
        return
            AdjudicatorSol.SingleAssetExit({
                asset: asset,
                assetMetadata: '',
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
        AdjudicatorSol.BoundParams memory bp = AdjudicatorSol.BoundParams({
            treeNumber: 0,
            minGasPrice: 0,
            unshield: unshieldType,
            chainID: 0,
            adaptContract: adaptContract,
            adaptParams: adaptParams,
            commitmentCiphertext: new AdjudicatorSol.CommitmentCiphertext[](0),
            ownerField: bytes32(0),
            publicOutputs: new AdjudicatorSol.CommitmentPreimage[](0)
        });
        AdjudicatorSol.CommitmentPreimage memory unshieldPreimage = AdjudicatorSol.CommitmentPreimage({
            npk: npk,
            token: AdjudicatorSol.TokenData({tokenType: tokenType, tokenAddress: asset, tokenSubID: 0}),
            value: 0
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
                unshieldPreimage: unshieldPreimage
            });
    }

    /// @dev Mirrors AdjudicatorSol's own (internal, unreachable from a test) `channelIdOf`.
    function _channelId(AdjudicatorSol.FixedPart memory fp) internal pure returns (bytes32) {
        return keccak256(abi.encode(fp.chainId, fp.participants, fp.challengeDuration));
    }

    /// @dev Mirrors AdjudicatorSol's own (internal) `stateDigest`.
    function _stateHash(bytes32 channelId, AdjudicatorSol.VariablePart memory vp) internal pure returns (bytes32) {
        return keccak256(abi.encode(channelId, vp.appData, vp.outcome, vp.turnNum, vp.isFinal));
    }

    /// @dev Mirrors AdjudicatorSol's own (internal) `fingerprintOf`.
    function _fingerprint(bytes32 stateHash, bytes32 outcomeHash) internal pure returns (bytes32) {
        return keccak256(abi.encode(stateHash, outcomeHash));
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

    function _setStatus(
        address at,
        bytes32 channelId,
        uint256 turnNumRecord,
        uint256 finalizesAt,
        bytes32 fingerprint
    ) internal {
        bytes32 base = keccak256(abi.encode(channelId, STATUS_OF_SLOT));
        vm.store(at, base, bytes32(turnNumRecord));
        vm.store(at, bytes32(uint256(base) + 1), bytes32(finalizesAt));
        vm.store(at, bytes32(uint256(base) + 2), fingerprint);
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
