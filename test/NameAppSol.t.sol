// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import {Test, Vm} from "forge-std/Test.sol";
import {AdjudicatorSol} from "env/armada-sol/AdjudicatorSol.sol";
import {HubCustodianSol} from "env/armada-sol/HubCustodianSol.sol";
import {NameAppSol} from "env/armada-sol/NameAppSol.sol";

interface IFrostOffchainSigner {
    function sign(uint256 scalar, bytes32 messageHash)
        external
        returns (uint256 rx, uint256 ry, uint256 z);
}

/**
 * @dev Minimal test-only authority registry standing in for `AuthorityAuctionSol.ownerOf(bytes32)`
 * during `NameAppSol` unit/Adjudicator integration tests (Task 2.1). Full `AuthorityAuctionSol ->
 * NameAppSol -> AdjudicatorSol` end-to-end tests live in `test/AuthorityAuctionSol.t.sol` (Task 2.2).
 */
contract TestAuthorityRegistry {
    mapping(bytes32 => address) internal owners;

    function setOwner(bytes32 authorityHash, address owner) external {
        owners[authorityHash] = owner;
    }

    function ownerOf(bytes32 authorityHash) external view returns (address) {
        return owners[authorityHash];
    }
}

/**
 * @notice End-to-end Foundry tests for Charter-emitted `NameAppSol` (Task 2.1) wired live as an
 * `IForceMoveApp` under the REAL Charter-emitted `AdjudicatorSol` and `HubCustodianSol`.
 */
contract NameAppSolTest is Test {
    address internal constant FROST_LIB = 0x0000000000000000000000000000000000f2057E;
    address internal constant POSEIDON_T3 = 0x00000000000000000000000000000000000e0503;
    address internal constant POSEIDON_T4 = 0x00000000000000000000000000000000000E0504;
    uint256 internal constant STATUS_OF_SLOT = 3;

    uint256 internal constant OWNER_KEY = uint256(keccak256("NameApp authority owner"));
    uint256 internal constant ATTACKER_KEY = uint256(keccak256("NameApp attacker"));
    uint256 internal constant CUSTODIAN_SCALAR =
        uint256(keccak256("NameApp FROST authority custodian"));

    bytes32 internal constant AUTH_EQUANIMITY = keccak256("equanimity");
    bytes32 internal constant AUTH_OTHER = keccak256("other-authority");
    bytes32 internal constant LRN_BRAIN_V1 = keccak256("lrn://equanimity/brains/alpha");
    bytes32 internal constant CID_V1 = keccak256("bafyreia1111111111111111111111111111");
    bytes32 internal constant CID_V2 = keccak256("bafyreia2222222222222222222222222222");

    address internal owner;
    address internal attacker;
    IFrostOffchainSigner internal signer;
    HubCustodianSol internal custodianOwner;
    AdjudicatorSol internal adjudicator;
    TestAuthorityRegistry internal registry;
    NameAppSol internal nameApp;

    function setUp() public {
        deployCodeTo("FROSTExternal.sol:FROST", FROST_LIB);
        signer = IFrostOffchainSigner(deployCode("FrostOffchainSigner.sol:FrostOffchainSigner"));

        owner = vm.addr(OWNER_KEY);
        attacker = vm.addr(ATTACKER_KEY);

        Vm.Wallet memory custWallet = vm.createWallet(CUSTODIAN_SCALAR);
        custodianOwner = new HubCustodianSol(custWallet.publicKeyX, custWallet.publicKeyY);

        _placePoseidon();
        address[] memory assets = new address[](0);
        adjudicator = new AdjudicatorSol(address(0x1111), assets);

        registry = new TestAuthorityRegistry();
        registry.setOwner(AUTH_EQUANIMITY, owner);
        registry.setOwner(AUTH_OTHER, owner);

        nameApp = new NameAppSol(address(registry));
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

    function _fixedPart(address participant, uint64 nonce)
        internal
        view
        returns (AdjudicatorSol.FixedPart memory)
    {
        address[] memory ps = new address[](1);
        ps[0] = participant;
        return AdjudicatorSol.FixedPart({
            participants: ps,
            channelNonce: nonce,
            appDefinition: address(nameApp),
            challengeDuration: 3600
        });
    }

    function _encodeNameState(
        bytes32 authHash,
        bytes32 lrnHash,
        NameAppSol.NameOpKind op,
        bytes32 targetCid
    ) internal pure returns (bytes memory) {
        return abi.encode(
            NameAppSol.NameState({
                authorityHash: authHash, lrnHash: lrnHash, op: op, targetCid: targetCid
            })
        );
    }

    function _variablePart(uint48 turnNum, bytes memory appData, bool isFinal)
        internal
        pure
        returns (AdjudicatorSol.VariablePart memory)
    {
        return AdjudicatorSol.VariablePart({
            outcome: new AdjudicatorSol.SingleAssetExit[](0),
            appData: appData,
            turnNum: turnNum,
            isFinal: isFinal
        });
    }

    function _stateHash(bytes32 channelId, AdjudicatorSol.VariablePart memory vp)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(channelId, vp.appData, vp.outcome, vp.turnNum, vp.isFinal));
    }

    function _signEoa(uint256 privKey, bytes32 digest)
        internal
        pure
        returns (AdjudicatorSol.ChannelSignature memory)
    {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privKey, digest);
        return AdjudicatorSol.ChannelSignature({v: v, r: r, s: s, raw: ""});
    }

    function _signCustodian(bytes32 digest)
        internal
        returns (AdjudicatorSol.ChannelSignature memory)
    {
        (uint256 rx, uint256 ry, uint256 z) = signer.sign(CUSTODIAN_SCALAR, digest);
        bytes memory raw = abi.encode(HubCustodianSol.GroupSignature(rx, ry, z));
        return AdjudicatorSol.ChannelSignature({v: 0, r: 0, s: 0, raw: raw});
    }

    function _signedVp(bytes32 channelId, AdjudicatorSol.VariablePart memory vp, uint256 privKey)
        internal
        pure
        returns (AdjudicatorSol.SignedVariablePart memory)
    {
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](1);
        sigs[0] = _signEoa(privKey, _stateHash(channelId, vp));
        return AdjudicatorSol.SignedVariablePart({variablePart: vp, sigs: sigs});
    }

    function _statusTurnNum(bytes32 channelId) internal view returns (uint256) {
        bytes32 base = keccak256(abi.encode(channelId, STATUS_OF_SLOT));
        return uint256(vm.load(address(adjudicator), base));
    }

    function test_selectorMatchesAdjudicator() public pure {
        assertEq(NameAppSol.stateIsSupported.selector, bytes4(0x9936d812));
    }

    function test_checkpoint_setAndDeleteName_viaRealAdjudicatorSol() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(owner, 1);
        bytes32 channelId = adjudicator.getChannelId(fp);

        // Turn 1: SetName (direct owner checkpoint, empty proof)
        AdjudicatorSol.VariablePart memory vp1 = _variablePart(
            1,
            _encodeNameState(AUTH_EQUANIMITY, LRN_BRAIN_V1, NameAppSol.NameOpKind.setName, CID_V1),
            false
        );
        AdjudicatorSol.SignedVariablePart memory svp1 = _signedVp(channelId, vp1, OWNER_KEY);
        AdjudicatorSol.SignedVariablePart[] memory emptyProof =
            new AdjudicatorSol.SignedVariablePart[](0);

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.Checkpointed(channelId, 1);
        adjudicator.checkpoint(fp, emptyProof, svp1);
        assertEq(_statusTurnNum(channelId), 1);

        // Turn 2: DeleteName (explicit chained proof = [turn 1] -> turn 2)
        AdjudicatorSol.VariablePart memory vp2 = _variablePart(
            2,
            _encodeNameState(
                AUTH_EQUANIMITY, LRN_BRAIN_V1, NameAppSol.NameOpKind.deleteName, bytes32(0)
            ),
            false
        );
        AdjudicatorSol.SignedVariablePart memory svp2 = _signedVp(channelId, vp2, OWNER_KEY);
        AdjudicatorSol.SignedVariablePart[] memory chainProof =
            new AdjudicatorSol.SignedVariablePart[](1);
        chainProof[0] = svp1;

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.Checkpointed(channelId, 2);
        adjudicator.checkpoint(fp, chainProof, svp2);
        assertEq(_statusTurnNum(channelId), 2);

        // Turn 5: SetName direct jump to CID_V2 (empty proof)
        AdjudicatorSol.VariablePart memory vp5 = _variablePart(
            5,
            _encodeNameState(AUTH_EQUANIMITY, LRN_BRAIN_V1, NameAppSol.NameOpKind.setName, CID_V2),
            false
        );
        AdjudicatorSol.SignedVariablePart memory svp5 = _signedVp(channelId, vp5, OWNER_KEY);

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.Checkpointed(channelId, 5);
        adjudicator.checkpoint(fp, emptyProof, svp5);
        assertEq(_statusTurnNum(channelId), 5);

        // Replaying turnNum <= 5 is rejected by AdjudicatorSol's strict turnNumRecord monotonicity.
        vm.expectRevert(AdjudicatorSol.wrongChannelMode.selector);
        adjudicator.checkpoint(fp, emptyProof, svp5);
    }

    function test_checkpoint_viaEip1271HubCustodianOwner() public {
        bytes32 authFrost = keccak256("equanimity-frost-authority");
        registry.setOwner(authFrost, address(custodianOwner));

        AdjudicatorSol.FixedPart memory fp = _fixedPart(address(custodianOwner), 7);
        bytes32 channelId = adjudicator.getChannelId(fp);

        AdjudicatorSol.VariablePart memory vp1 = _variablePart(
            1,
            _encodeNameState(authFrost, LRN_BRAIN_V1, NameAppSol.NameOpKind.setName, CID_V1),
            false
        );
        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](1);
        sigs[0] = _signCustodian(_stateHash(channelId, vp1));
        AdjudicatorSol.SignedVariablePart memory svp1 =
            AdjudicatorSol.SignedVariablePart({variablePart: vp1, sigs: sigs});
        AdjudicatorSol.SignedVariablePart[] memory emptyProof =
            new AdjudicatorSol.SignedVariablePart[](0);

        adjudicator.checkpoint(fp, emptyProof, svp1);
        assertEq(_statusTurnNum(channelId), 1);
    }

    function test_refusesNonOwnerAndOwnershipTransfer() public {
        // Attacker cannot checkpoint a channel for AUTH_EQUANIMITY even if they sign it themselves.
        AdjudicatorSol.FixedPart memory attackerFp = _fixedPart(attacker, 1);
        bytes32 attackerChannelId = adjudicator.getChannelId(attackerFp);
        AdjudicatorSol.VariablePart memory vp1 = _variablePart(
            1,
            _encodeNameState(AUTH_EQUANIMITY, LRN_BRAIN_V1, NameAppSol.NameOpKind.setName, CID_V1),
            false
        );
        AdjudicatorSol.SignedVariablePart memory attackerSvp =
            _signedVp(attackerChannelId, vp1, ATTACKER_KEY);
        AdjudicatorSol.SignedVariablePart[] memory emptyProof =
            new AdjudicatorSol.SignedVariablePart[](0);

        vm.expectRevert(AdjudicatorSol.notSupported.selector);
        adjudicator.checkpoint(attackerFp, emptyProof, attackerSvp);

        // Ownership transfer in registry immediately revokes previous owner's checkpoint ability.
        registry.setOwner(AUTH_EQUANIMITY, attacker);
        AdjudicatorSol.FixedPart memory oldOwnerFp = _fixedPart(owner, 1);
        bytes32 oldOwnerChannelId = adjudicator.getChannelId(oldOwnerFp);
        AdjudicatorSol.SignedVariablePart memory oldOwnerSvp =
            _signedVp(oldOwnerChannelId, vp1, OWNER_KEY);

        vm.expectRevert(AdjudicatorSol.notSupported.selector);
        adjudicator.checkpoint(oldOwnerFp, emptyProof, oldOwnerSvp);

        // New owner can now checkpoint.
        adjudicator.checkpoint(attackerFp, emptyProof, attackerSvp);
        assertEq(_statusTurnNum(attackerChannelId), 1);
    }

    function test_refusesMalformedNameStateAndInvalidChainedTransitions() public {
        address[] memory ps = new address[](1);
        ps[0] = owner;
        NameAppSol.FixedPart memory fp = NameAppSol.FixedPart({
            participants: ps,
            channelNonce: 1,
            appDefinition: address(nameApp),
            challengeDuration: 3600
        });
        NameAppSol.RecoveredVariablePart[] memory emptyProof =
            new NameAppSol.RecoveredVariablePart[](0);
        NameAppSol.SingleAssetExit[] memory emptyOutcome = new NameAppSol.SingleAssetExit[](0);

        // 1. emptyAuthorityHash
        NameAppSol.RecoveredVariablePart memory badAuth = NameAppSol.RecoveredVariablePart({
            variablePart: NameAppSol.VariablePart({
                outcome: emptyOutcome,
                appData: _encodeNameState(
                    bytes32(0), LRN_BRAIN_V1, NameAppSol.NameOpKind.setName, CID_V1
                ),
                turnNum: 1,
                isFinal: false
            }),
            signedBy: 1
        });
        vm.expectRevert(NameAppSol.emptyAuthorityHash.selector);
        nameApp.stateIsSupported(fp, emptyProof, badAuth);

        // 2. emptyLrnHash
        NameAppSol.RecoveredVariablePart memory badLrn = NameAppSol.RecoveredVariablePart({
            variablePart: NameAppSol.VariablePart({
                outcome: emptyOutcome,
                appData: _encodeNameState(
                    AUTH_EQUANIMITY, bytes32(0), NameAppSol.NameOpKind.setName, CID_V1
                ),
                turnNum: 1,
                isFinal: false
            }),
            signedBy: 1
        });
        vm.expectRevert(NameAppSol.emptyLrnHash.selector);
        nameApp.stateIsSupported(fp, emptyProof, badLrn);

        // 3. setName with zero targetCid
        NameAppSol.RecoveredVariablePart memory emptyCidSet = NameAppSol.RecoveredVariablePart({
            variablePart: NameAppSol.VariablePart({
                outcome: emptyOutcome,
                appData: _encodeNameState(
                    AUTH_EQUANIMITY, LRN_BRAIN_V1, NameAppSol.NameOpKind.setName, bytes32(0)
                ),
                turnNum: 1,
                isFinal: false
            }),
            signedBy: 1
        });
        vm.expectRevert(NameAppSol.emptyTargetCid.selector);
        nameApp.stateIsSupported(fp, emptyProof, emptyCidSet);

        // 4. deleteName with non-zero targetCid
        NameAppSol.RecoveredVariablePart memory nonZeroDelete = NameAppSol.RecoveredVariablePart({
            variablePart: NameAppSol.VariablePart({
                outcome: emptyOutcome,
                appData: _encodeNameState(
                    AUTH_EQUANIMITY, LRN_BRAIN_V1, NameAppSol.NameOpKind.deleteName, CID_V1
                ),
                turnNum: 1,
                isFinal: false
            }),
            signedBy: 1
        });
        vm.expectRevert(NameAppSol.nonZeroDeleteCid.selector);
        nameApp.stateIsSupported(fp, emptyProof, nonZeroDelete);

        // 5. Chained authority switch rejected (even when same owner owns both authorities)
        NameAppSol.RecoveredVariablePart memory prevValid = NameAppSol.RecoveredVariablePart({
            variablePart: NameAppSol.VariablePart({
                outcome: emptyOutcome,
                appData: _encodeNameState(
                    AUTH_EQUANIMITY, LRN_BRAIN_V1, NameAppSol.NameOpKind.setName, CID_V1
                ),
                turnNum: 1,
                isFinal: false
            }),
            signedBy: 1
        });
        NameAppSol.RecoveredVariablePart memory switchedAuth = NameAppSol.RecoveredVariablePart({
            variablePart: NameAppSol.VariablePart({
                outcome: emptyOutcome,
                appData: _encodeNameState(
                    AUTH_OTHER, LRN_BRAIN_V1, NameAppSol.NameOpKind.setName, CID_V2
                ),
                turnNum: 2,
                isFinal: false
            }),
            signedBy: 1
        });
        NameAppSol.RecoveredVariablePart[] memory oneProof =
            new NameAppSol.RecoveredVariablePart[](1);
        oneProof[0] = prevValid;
        vm.expectRevert(NameAppSol.authorityMismatch.selector);
        nameApp.stateIsSupported(fp, oneProof, switchedAuth);

        // 6. Chained non-sequential turnNum (1 -> 3) rejected
        NameAppSol.RecoveredVariablePart memory skippedTurn = NameAppSol.RecoveredVariablePart({
            variablePart: NameAppSol.VariablePart({
                outcome: emptyOutcome,
                appData: _encodeNameState(
                    AUTH_EQUANIMITY, LRN_BRAIN_V1, NameAppSol.NameOpKind.setName, CID_V2
                ),
                turnNum: 3,
                isFinal: false
            }),
            signedBy: 1
        });
        vm.expectRevert(NameAppSol.nonSequentialTurnNum.selector);
        nameApp.stateIsSupported(fp, oneProof, skippedTurn);

        // 7. proof.length == 2 rejected
        NameAppSol.RecoveredVariablePart[] memory twoProof =
            new NameAppSol.RecoveredVariablePart[](2);
        twoProof[0] = prevValid;
        twoProof[1] = prevValid;
        vm.expectRevert(NameAppSol.invalidProofLength.selector);
        nameApp.stateIsSupported(fp, twoProof, skippedTurn);
    }
}
