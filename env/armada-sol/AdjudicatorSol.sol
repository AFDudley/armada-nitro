// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.31;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

library PoseidonT3 {
    function poseidon(bytes32[2] memory input) public pure returns (bytes32) {
        (input);
        revert("PoseidonT3: library not linked");
    }
}

contract AdjudicatorSol {
    error wrongChannelMode();
    error notSupported();
    error notAuthorized();
    error challengerNotParticipant();
    error notFinalState();
    error notUnanimous();
    error tooManyParticipants();
    error tooManySigs();
    error tooManyProofStates();
    error tooManyAllocations();
    error tooManyAssets();
    error arithmetic();
    error mustNotUnshield();
    error wrongAdaptContract();
    error wrongAdaptParams();
    error depositNoteNotAdjudicatorOwned();
    error notErc20();
    error assetNotConfigured();
    error heldMismatch();
    error reentered();
    error notSingleTransaction();
    error poolCallFailed();
    error noOutput();
    error collateralNotAdjudicatorOwned();
    error collateralNotErc20();
    error collateralWrongAsset();
    error collateralValueMismatch();
    error depositNotIncreasing();
    error notFinalized();
    error badOutcome();
    error badAssetIndex();
    error fingerprintMismatch();
    error indicesNotSupported();
    error payoutWrongDestination();
    error payoutNotErc20();
    error payoutWrongAsset();
    error payoutValueMismatch();
    error payoutCountMismatch();
    error remainderNotAdjudicatorOwned();
    error remainderNotErc20();
    error remainderWrongAsset();
    error remainderValueMismatch();
    error transferNotMint();
    error notOwnedByAdjudicator();
    error notGuarantee();
    error targetAssetMismatch();
    error guaranteeAmountMismatch();
    error newOutcomeLengthMismatch();
    error newOutcomeMismatch();
    error notFoundLeft();
    error notFoundRight();
    error poseidonFailed();
    error malformed();
    error wrongNullifier();
    error unexpectedMergeTx();
    error missingMergeTx();
    event Deposited(bytes32 indexed channelId, address asset, uint256 amountHeld);
    event AllocationUpdated(bytes32 indexed channelId, address asset, uint256 initialHoldings, uint256 finalHoldings);
    event Reclaimed(bytes32 indexed sourceChannelId);
    event ChallengeRegistered(bytes32 indexed channelId, uint256 finalizesAt, SignedVariablePart[] proof, SignedVariablePart candidate);
    event Checkpointed(bytes32 indexed channelId, uint48 newTurnNumRecord);
    event ChallengeCleared(bytes32 indexed channelId, uint48 newTurnNumRecord);
    event Concluded(bytes32 indexed channelId, uint256 finalizesAt);
    enum AssetType { defaultAsset, erc721, erc1155, qualified }
    enum TokenType { erc20, erc721, erc1155 }
    enum UnshieldType { none, normal, redirect }
    struct SignedVariablePart {
        VariablePart variablePart;
        ChannelSignature[] sigs;
    }
    struct VariablePart {
        SingleAssetExit[] outcome;
        bytes appData;
        uint48 turnNum;
        bool isFinal;
    }
    struct SingleAssetExit {
        address asset;
        AssetMetadata assetMetadata;
        Allocation[] allocations;
    }
    struct AssetMetadata {
        AssetType assetType;
        bytes metadata;
    }
    struct Allocation {
        bytes32 destination;
        uint256 amount;
        uint8 allocationType;
        bytes metadata;
    }
    struct ChannelSignature {
        uint8 v;
        bytes32 r;
        bytes32 s;
        bytes raw;
    }
    struct FixedPart {
        address[] participants;
        uint64 channelNonce;
        address appDefinition;
        uint48 challengeDuration;
    }
    struct RecoveredVariablePart {
        VariablePart variablePart;
        uint256 signedBy;
    }
    struct CommitmentPreimage {
        bytes32 npk;
        TokenData token;
        uint120 value;
    }
    struct TokenData {
        TokenType tokenType;
        address tokenAddress;
        uint256 tokenSubID;
    }
    struct ChannelStatus {
        uint48 turnNumRecord;
        uint256 finalizesAt;
        bytes32 fingerprint;
    }
    struct Transaction {
        SnarkProof proof;
        bytes32 merkleRoot;
        bytes32[] nullifiers;
        bytes32[] commitments;
        BoundParams boundParams;
        CommitmentPreimage unshieldPreimage;
    }
    struct SnarkProof {
        G1Point a;
        G2Point b;
        G1Point c;
    }
    struct G1Point {
        uint256 x;
        uint256 y;
    }
    struct G2Point {
        uint256[2] x;
        uint256[2] y;
    }
    struct BoundParams {
        uint16 treeNumber;
        uint72 minGasPrice;
        UnshieldType unshield;
        uint64 chainID;
        address adaptContract;
        bytes32 adaptParams;
        CommitmentCiphertext[] commitmentCiphertext;
        bytes32 ownerField;
        CommitmentPreimage[] publicOutputs;
    }
    struct CommitmentCiphertext {
        bytes32[4] ciphertext;
        bytes32 blindedSenderViewingKey;
        bytes32 blindedReceiverViewingKey;
        bytes annotationData;
        bytes memo;
    }
    struct TransferFoldState {
        uint256 surplus;
        uint256 totalPayouts;
        uint256 outIdx;
    }
    struct GuaranteeMetadata {
        bytes32 left;
        bytes32 right;
    }
    struct ReclaimFoldState {
        uint256 newIdx;
        bool foundLeft;
        bool foundRight;
    }
    struct ReclaimChecks {
        address asset;
        bytes32 targetChannelId;
        uint256 guaranteeAmount;
        bytes32 newSourceFp;
    }
    struct ReclaimArgs {
        bytes32 sourceChannelId;
        FixedPart fixedPart;
        VariablePart variablePart;
        bytes sourceOutcomeBytes;
        uint256 sourceAssetIndex;
        uint256 indexOfTargetInSource;
        bytes32 targetStateHash;
        bytes targetOutcomeBytes;
        uint256 targetAssetIndex;
    }
    uint8 internal constant SIMPLE = 0;
    uint8 internal constant WITHDRAW = 1;
    uint8 internal constant GUARANTEE = 2;
    uint8 internal constant SHIELD = 3;
    bytes4 internal constant EIP1271_MAGIC = bytes4(0x1626ba7e);
    mapping(address => bool) internal configuredAssets;
    mapping(address => mapping(bytes32 => bytes32)) internal holdings;
    mapping(bytes32 => uint256) internal holdingsLock;
    mapping(bytes32 => ChannelStatus) internal statusOf;
    address internal immutable poolAddr;

    constructor(address poolAddr_, address[] memory assets0) {
        poolAddr = poolAddr_;
        if (!((assets0.length <= 16))) revert tooManyAssets();
        for (uint256 assetIndex = 0; assetIndex < assets0.length; ++assetIndex) {
            address asset = assets0[assetIndex];
            configuredAssets[asset] = true;
        }
    }

    function ownedNpk(uint256 random) internal view returns (bytes32) {
        address me = address(this);
        bytes32 h = PoseidonT3.poseidon([bytes32(uint256(uint160(me))), bytes32(uint256(random))]);
        return h;
    }

    function getChannelIdOf(FixedPart memory fixedPart) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(fixedPart.participants, fixedPart.channelNonce, fixedPart.appDefinition, fixedPart.challengeDuration));
        return h;
    }

    function getChannelId(FixedPart memory fixedPart) external pure returns (bytes32) {
        bytes32 r = getChannelIdOf(fixedPart);
        return r;
    }

    function stateHashOf(bytes32 channelId, VariablePart memory vp) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(channelId, vp.appData, vp.outcome, vp.turnNum, vp.isFinal));
        return h;
    }

    function outcomeHashOf(SingleAssetExit[] memory outcome) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(outcome));
        return h;
    }

    function fingerprintOf(bytes32 stateHash, bytes32 outcomeHash) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(stateHash, outcomeHash));
        return h;
    }

    function recoverSignedBy(bytes32 digest, address[] memory participants, ChannelSignature[] memory sigs) internal view returns (uint256) {
        uint256 signedBy = 0;
        if (!((sigs.length <= 16))) revert tooManySigs();
        for (uint256 sigIndex = 0; sigIndex < sigs.length; ++sigIndex) {
            ChannelSignature memory sig = sigs[sigIndex];
            uint256 matched = 0;
            if (!((participants.length <= 16))) revert tooManyParticipants();
            for (uint256 pIndex = 0; pIndex < participants.length; ++pIndex) {
                address p = participants[pIndex];
                address authedSigner = ecrecover(digest, sig.v, sig.r, sig.s);
                (bool authedCallOk, bytes memory authedOut) = p.staticcall(abi.encodeWithSelector(bytes4(0x1626ba7e), digest, sig.raw));
                bool authed = ((authedSigner == p) || (((p.code.length > 0) && authedCallOk) && ((authedOut.length >= 32) && (abi.decode(authedOut, (bytes4)) == bytes4(0x1626ba7e)))));
                uint256 bit = (authed ? (uint256(1) << pIndex) : 0);
                uint256 next = (matched | bit);
                matched = next;
            }
            uint256 combined = (signedBy | matched);
            signedBy = combined;
        }
        return signedBy;
    }

    function recoverVariablePart(bytes32 channelId, address[] memory participants, SignedVariablePart memory svp) internal view returns (RecoveredVariablePart memory) {
        bytes32 sh = stateHashOf(channelId, svp.variablePart);
        uint256 signedBy = recoverSignedBy(sh, participants, svp.sigs);
        RecoveredVariablePart memory r = RecoveredVariablePart(svp.variablePart, signedBy);
        return r;
    }

    function checkSupported(FixedPart memory fixedPart, bytes32 channelId, SignedVariablePart[] memory proof, SignedVariablePart memory candidate) internal view returns (bool) {
        if (!((proof.length <= 3))) revert tooManyProofStates();
        RecoveredVariablePart memory recoveredCandidate = recoverVariablePart(channelId, fixedPart.participants, candidate);
        if ((proof.length == 0)) {
            RecoveredVariablePart[] memory recoveredProof = new RecoveredVariablePart[](0);
            (bool ok, bytes memory out) = fixedPart.appDefinition.staticcall(abi.encodeWithSelector(bytes4(0x9936d812), fixedPart, recoveredProof, recoveredCandidate));
            if (ok) {
                bool supported = abi.decode(out, (bool));
                return supported;
            } else {
                return false;
            }
        } else {
            if ((proof.length == 1)) {
                if (!((0 < proof.length))) revert tooManyProofStates();
                SignedVariablePart memory p0 = proof[0];
                RecoveredVariablePart memory r0 = recoverVariablePart(channelId, fixedPart.participants, p0);
                RecoveredVariablePart[] memory recoveredProof = new RecoveredVariablePart[](1);
                recoveredProof[0] = r0;
                (bool ok, bytes memory out) = fixedPart.appDefinition.staticcall(abi.encodeWithSelector(bytes4(0x9936d812), fixedPart, recoveredProof, recoveredCandidate));
                if (ok) {
                    bool supported = abi.decode(out, (bool));
                    return supported;
                } else {
                    return false;
                }
            } else {
                if ((proof.length == 2)) {
                    if (!((0 < proof.length))) revert tooManyProofStates();
                    SignedVariablePart memory p0 = proof[0];
                    if (!((1 < proof.length))) revert tooManyProofStates();
                    SignedVariablePart memory p1 = proof[1];
                    RecoveredVariablePart memory r0 = recoverVariablePart(channelId, fixedPart.participants, p0);
                    RecoveredVariablePart memory r1 = recoverVariablePart(channelId, fixedPart.participants, p1);
                    RecoveredVariablePart[] memory recoveredProof = new RecoveredVariablePart[](2);
                    recoveredProof[0] = r0;
                    recoveredProof[1] = r1;
                    (bool ok, bytes memory out) = fixedPart.appDefinition.staticcall(abi.encodeWithSelector(bytes4(0x9936d812), fixedPart, recoveredProof, recoveredCandidate));
                    if (ok) {
                        bool supported = abi.decode(out, (bool));
                        return supported;
                    } else {
                        return false;
                    }
                } else {
                    if (!((0 < proof.length))) revert tooManyProofStates();
                    SignedVariablePart memory p0 = proof[0];
                    if (!((1 < proof.length))) revert tooManyProofStates();
                    SignedVariablePart memory p1 = proof[1];
                    if (!((2 < proof.length))) revert tooManyProofStates();
                    SignedVariablePart memory p2 = proof[2];
                    RecoveredVariablePart memory r0 = recoverVariablePart(channelId, fixedPart.participants, p0);
                    RecoveredVariablePart memory r1 = recoverVariablePart(channelId, fixedPart.participants, p1);
                    RecoveredVariablePart memory r2 = recoverVariablePart(channelId, fixedPart.participants, p2);
                    RecoveredVariablePart[] memory recoveredProof = new RecoveredVariablePart[](3);
                    recoveredProof[0] = r0;
                    recoveredProof[1] = r1;
                    recoveredProof[2] = r2;
                    (bool ok, bytes memory out) = fixedPart.appDefinition.staticcall(abi.encodeWithSelector(bytes4(0x9936d812), fixedPart, recoveredProof, recoveredCandidate));
                    if (ok) {
                        bool supported = abi.decode(out, (bool));
                        return supported;
                    } else {
                        return false;
                    }
                }
            }
        }
    }

    function stateIsSupported(FixedPart memory fixedPart, bytes32 channelId, SignedVariablePart[] memory proof, SignedVariablePart memory candidate) external view returns (bool) {
        bool r = checkSupported(fixedPart, channelId, proof, candidate);
        return r;
    }

    function preimageOf(bytes32 commitment) internal view returns (CommitmentPreimage memory) {
        (bool outOk, bytes memory out) = poolAddr.staticcall(abi.encodeWithSelector(bytes4(0xaea84375), commitment));
        if (!outOk) revert poolCallFailed();
        CommitmentPreimage memory preimage = abi.decode(out, (CommitmentPreimage));
        return preimage;
    }

    function ownedNullifierOf(bytes32 commitment) internal view returns (bytes32) {
        address me = address(this);
        (bool outOk, bytes memory out) = poolAddr.staticcall(abi.encodeWithSelector(bytes4(0x99962f02), me, commitment));
        if (!outOk) revert poolCallFailed();
        bytes32 n = abi.decode(out, (bytes32));
        return n;
    }

    function pool() external view returns (address) {
        return poolAddr;
    }

    function isAssetOf(address asset) internal view returns (bool) {
        bool configured = configuredAssets[asset];
        return configured;
    }

    function isAsset(address asset) external view returns (bool) {
        bool r = isAssetOf(asset);
        return r;
    }

    function heldValueOf(address asset, bytes32 channelId) internal view returns (uint256) {
        bytes32 commitment = holdings[asset][channelId];
        if ((uint256(commitment) == 0)) {
            return 0;
        } else {
            CommitmentPreimage memory preimage = preimageOf(commitment);
            uint256 v = preimage.value;
            return v;
        }
    }

    function heldValue(address asset, bytes32 channelId) external view returns (uint256) {
        uint256 r = heldValueOf(asset, channelId);
        return r;
    }

    function depositBindingOf(bytes32 channelId, uint256 expectedHeld) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(channelId, expectedHeld));
        return h;
    }

    function depositBinding(bytes32 channelId, uint256 expectedHeld) external pure returns (bytes32) {
        bytes32 r = depositBindingOf(channelId, expectedHeld);
        return r;
    }

    function depositMergeBindingOf(bytes32 channelId, bytes32 oldCommitment, bytes32 depositCommitment) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(channelId, oldCommitment, depositCommitment));
        return h;
    }

    function depositMergeBinding(bytes32 channelId, bytes32 oldCommitment, bytes32 depositCommitment) external pure returns (bytes32) {
        bytes32 r = depositMergeBindingOf(channelId, oldCommitment, depositCommitment);
        return r;
    }

    function transferBindingOf(bytes32 channelId, address asset, bytes32 currentHolding, bytes32 outcomeHash, bytes32 stateHash) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(channelId, asset, currentHolding, outcomeHash, stateHash));
        return h;
    }

    function reclaimBindingOf(bytes32 sourceChannelId, bytes32 targetChannelId, uint256 guaranteeAmount) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(sourceChannelId, targetChannelId, guaranteeAmount));
        return h;
    }

    function challenge(FixedPart memory fixedPart, SignedVariablePart[] memory proof, SignedVariablePart memory candidate, ChannelSignature memory challengerSig) external {
        bytes32 channelId = getChannelIdOf(fixedPart);
        ChannelStatus memory status = statusOf[channelId];
        uint256 t = block.timestamp;
        uint48 candidateTurnNum = candidate.variablePart.turnNum;
        if ((status.finalizesAt == 0)) {
            if (!((status.turnNumRecord <= candidateTurnNum))) revert wrongChannelMode();
        } else {
            if ((status.finalizesAt <= t)) {
                revert wrongChannelMode();
            } else {
                if (!((status.turnNumRecord < candidateTurnNum))) revert wrongChannelMode();
            }
        }
        bool supported = checkSupported(fixedPart, channelId, proof, candidate);
        if (!(supported)) revert notSupported();
        bytes32 stateHash = stateHashOf(channelId, candidate.variablePart);
        bytes32 challengeDigest = keccak256(abi.encode(stateHash, "forceMove"));
        bool foundChallenger = false;
        if (!((fixedPart.participants.length <= 16))) revert tooManyParticipants();
        for (uint256 participantIndex = 0; participantIndex < fixedPart.participants.length; ++participantIndex) {
            address participant = fixedPart.participants[participantIndex];
            address authedSigner = ecrecover(challengeDigest, challengerSig.v, challengerSig.r, challengerSig.s);
            (bool authedCallOk, bytes memory authedOut) = participant.staticcall(abi.encodeWithSelector(bytes4(0x1626ba7e), challengeDigest, challengerSig.raw));
            bool authed = ((authedSigner == participant) || (((participant.code.length > 0) && authedCallOk) && ((authedOut.length >= 32) && (abi.decode(authedOut, (bytes4)) == bytes4(0x1626ba7e)))));
            bool next = (foundChallenger || authed);
            foundChallenger = next;
        }
        if (!(foundChallenger)) revert challengerNotParticipant();
        bytes32 outcomeHash = outcomeHashOf(candidate.variablePart.outcome);
        bytes32 fp = fingerprintOf(stateHash, outcomeHash);
        uint256 cd = fixedPart.challengeDuration;
        uint256 finalizesAt = 0;
        unchecked { finalizesAt = (t + cd); }
        if (!((finalizesAt >= t))) revert arithmetic();
        ChannelStatus memory newStatus = ChannelStatus(candidateTurnNum, finalizesAt, fp);
        statusOf[channelId] = newStatus;
        emit ChallengeRegistered(channelId, finalizesAt, proof, candidate);
    }

    function checkpoint(FixedPart memory fixedPart, SignedVariablePart[] memory proof, SignedVariablePart memory candidate) external {
        bytes32 channelId = getChannelIdOf(fixedPart);
        ChannelStatus memory status = statusOf[channelId];
        uint256 t = block.timestamp;
        if (!(!(((0 < status.finalizesAt) && (status.finalizesAt <= t))))) revert wrongChannelMode();
        uint48 candidateTurnNum = candidate.variablePart.turnNum;
        if (!((status.turnNumRecord < candidateTurnNum))) revert wrongChannelMode();
        bool supported = checkSupported(fixedPart, channelId, proof, candidate);
        if (!(supported)) revert notSupported();
        bool wasChallenge = (0 < status.finalizesAt);
        ChannelStatus memory newStatus = ChannelStatus(candidateTurnNum, 0, 0);
        statusOf[channelId] = newStatus;
        if (wasChallenge) {
            emit ChallengeCleared(channelId, candidateTurnNum);
        } else {
            emit Checkpointed(channelId, candidateTurnNum);
        }
    }

    function conclude(FixedPart memory fixedPart, SignedVariablePart memory candidate) external {
        if (!(candidate.variablePart.isFinal)) revert notFinalState();
        bytes32 channelId = getChannelIdOf(fixedPart);
        ChannelStatus memory status = statusOf[channelId];
        if (!((status.finalizesAt == 0))) revert wrongChannelMode();
        bytes32 stateHash = stateHashOf(channelId, candidate.variablePart);
        if (!((fixedPart.participants.length <= 16))) revert tooManyParticipants();
        for (uint256 participantIndex = 0; participantIndex < fixedPart.participants.length; ++participantIndex) {
            address participant = fixedPart.participants[participantIndex];
            bool authedBy = false;
            if (!((candidate.sigs.length <= 16))) revert tooManySigs();
            for (uint256 sigIndex = 0; sigIndex < candidate.sigs.length; ++sigIndex) {
                ChannelSignature memory sig = candidate.sigs[sigIndex];
                address authedSigner = ecrecover(stateHash, sig.v, sig.r, sig.s);
                (bool authedCallOk, bytes memory authedOut) = participant.staticcall(abi.encodeWithSelector(bytes4(0x1626ba7e), stateHash, sig.raw));
                bool authed = ((authedSigner == participant) || (((participant.code.length > 0) && authedCallOk) && ((authedOut.length >= 32) && (abi.decode(authedOut, (bytes4)) == bytes4(0x1626ba7e)))));
                bool next = (authedBy || authed);
                authedBy = next;
            }
            if (!(authedBy)) revert notUnanimous();
        }
        bytes32 outcomeHash = outcomeHashOf(candidate.variablePart.outcome);
        bytes32 fp = fingerprintOf(stateHash, outcomeHash);
        uint256 t = block.timestamp;
        ChannelStatus memory newStatus = ChannelStatus(0, t, fp);
        statusOf[channelId] = newStatus;
        emit Concluded(channelId, t);
    }

    function depositMerge(bytes32 channelId, address asset, uint256 held, uint256 depositVal, bytes32 oldCommitment, bytes32 depositCommitment, uint256 mergedRandom, Transaction[] memory mergeTx) internal returns (bytes32) {
        if (!((mergeTx.length == 1))) revert missingMergeTx();
        if (!((0 < mergeTx.length))) revert missingMergeTx();
        Transaction memory mtx = mergeTx[0];
        address me = address(this);
        if (!((mtx.boundParams.adaptContract == me))) revert wrongAdaptContract();
        if (!((mtx.boundParams.unshield == UnshieldType.none))) revert mustNotUnshield();
        bytes32 mergeBinding = depositMergeBindingOf(channelId, oldCommitment, depositCommitment);
        if (!((mtx.boundParams.adaptParams == mergeBinding))) revert wrongAdaptParams();
        if (!((mtx.nullifiers.length == 2))) revert wrongNullifier();
        bytes32 expectedOldNullifier = ownedNullifierOf(oldCommitment);
        bytes32 expectedDepositNullifier = ownedNullifierOf(depositCommitment);
        if (!((0 < mtx.nullifiers.length))) revert wrongNullifier();
        bytes32 oldNullifier = mtx.nullifiers[0];
        if (!((1 < mtx.nullifiers.length))) revert wrongNullifier();
        bytes32 depositNullifier = mtx.nullifiers[1];
        if (!((oldNullifier == expectedOldNullifier))) revert wrongNullifier();
        if (!((depositNullifier == expectedDepositNullifier))) revert wrongNullifier();
        uint256 amount = 0;
        unchecked { amount = (held + depositVal); }
        if (!((amount >= held))) revert arithmetic();
        bytes32 expectedMergedNpk = ownedNpk(mergedRandom);
        if (!((mtx.boundParams.publicOutputs.length == 1))) revert noOutput();
        if (!((0 < mtx.boundParams.publicOutputs.length))) revert noOutput();
        CommitmentPreimage memory mergedOut = mtx.boundParams.publicOutputs[0];
        if (!((mergedOut.npk == expectedMergedNpk))) revert collateralNotAdjudicatorOwned();
        if (!((mergedOut.token.tokenType == TokenType.erc20))) revert collateralNotErc20();
        if (!((mergedOut.token.tokenAddress == asset))) revert collateralWrongAsset();
        uint256 mergedOutVal = mergedOut.value;
        if (!((mergedOutVal == amount))) revert collateralValueMismatch();
        (bool outOk, bytes memory out) = poolAddr.call(abi.encodeWithSelector(bytes4(0x4b5d810b), mergeTx));
        if (!outOk) revert poolCallFailed();
        if (!((out.length == 0))) revert poolCallFailed();
        if (!((0 < mtx.commitments.length))) revert noOutput();
        bytes32 mergedCommitment = mtx.commitments[0];
        CommitmentPreimage memory mergedPreimage = preimageOf(mergedCommitment);
        if (!((mergedPreimage.npk == expectedMergedNpk))) revert collateralNotAdjudicatorOwned();
        if (!((mergedPreimage.token.tokenType == TokenType.erc20))) revert collateralNotErc20();
        if (!((mergedPreimage.token.tokenAddress == asset))) revert collateralWrongAsset();
        uint256 mergedPreimageVal = mergedPreimage.value;
        if (!((mergedPreimageVal == amount))) revert collateralValueMismatch();
        return mergedCommitment;
    }

    function depositFromNote(bytes32 channelId, uint256 expectedHeld, uint256 depositRandom, uint256 mergedRandom, Transaction[] memory transactions, Transaction[] memory mergeTx) external {
        if (!((transactions.length == 1))) revert notSingleTransaction();
        if (!((0 < transactions.length))) revert notSingleTransaction();
        Transaction memory transaction = transactions[0];
        if (!((transaction.boundParams.unshield == UnshieldType.none))) revert mustNotUnshield();
        address me = address(this);
        if (!((transaction.boundParams.adaptContract == me))) revert wrongAdaptContract();
        bytes32 binding = depositBindingOf(channelId, expectedHeld);
        if (!((transaction.boundParams.adaptParams == binding))) revert wrongAdaptParams();
        if (!((0 < transaction.boundParams.publicOutputs.length))) revert noOutput();
        if (!((0 < transaction.boundParams.publicOutputs.length))) revert noOutput();
        CommitmentPreimage memory depositNote = transaction.boundParams.publicOutputs[0];
        bytes32 expectedNpk = ownedNpk(depositRandom);
        if (!((depositNote.npk == expectedNpk))) revert depositNoteNotAdjudicatorOwned();
        if (!((depositNote.token.tokenType == TokenType.erc20))) revert notErc20();
        address asset = depositNote.token.tokenAddress;
        bool configured = isAssetOf(asset);
        if (!(configured)) revert assetNotConfigured();
        uint256 held = heldValueOf(asset, channelId);
        if (!((held == expectedHeld))) revert heldMismatch();
        uint256 lock = holdingsLock[channelId];
        if (!((lock == 0))) revert reentered();
        holdingsLock[channelId] = 1;
        (bool outOk, bytes memory out) = poolAddr.call(abi.encodeWithSelector(bytes4(0x407ae1b2), transactions));
        if (!outOk) revert poolCallFailed();
        if (!((out.length == 0))) revert poolCallFailed();
        if (!((0 < transaction.commitments.length))) revert noOutput();
        bytes32 depositCommitment = transaction.commitments[0];
        CommitmentPreimage memory preimage = preimageOf(depositCommitment);
        if (!((preimage.npk == expectedNpk))) revert collateralNotAdjudicatorOwned();
        if (!((preimage.token.tokenType == TokenType.erc20))) revert collateralNotErc20();
        if (!((preimage.token.tokenAddress == asset))) revert collateralWrongAsset();
        uint256 depositVal = depositNote.value;
        uint256 preimageValue = preimage.value;
        if (!((preimageValue == depositVal))) revert collateralValueMismatch();
        if ((held == 0)) {
            if (!((mergeTx.length == 0))) revert unexpectedMergeTx();
            holdings[asset][channelId] = depositCommitment;
            holdingsLock[channelId] = 0;
            emit Deposited(channelId, asset, depositVal);
        } else {
            bytes32 oldCommitment = holdings[asset][channelId];
            bytes32 mergedCommitment = depositMerge(channelId, asset, held, depositVal, oldCommitment, depositCommitment, mergedRandom, mergeTx);
            uint256 amount = 0;
            unchecked { amount = (held + depositVal); }
            if (!((amount >= held))) revert arithmetic();
            holdings[asset][channelId] = mergedCommitment;
            holdingsLock[channelId] = 0;
            emit Deposited(channelId, asset, amount);
        }
    }

    function transfer(uint256 assetIndex, bytes32 fromChannelId, bytes memory outcomeBytes, bytes32 stateHash, uint256[] memory indices, uint256 remainderRandom, Transaction[] memory spendTx) external {
        if (!((indices.length == 0))) revert indicesNotSupported();
        ChannelStatus memory status = statusOf[fromChannelId];
        uint256 t = block.timestamp;
        if (!((0 < status.finalizesAt))) revert notFinalized();
        if (!((status.finalizesAt <= t))) revert notFinalized();
        bytes32 outcomeHash = keccak256(outcomeBytes);
        bytes32 fp = fingerprintOf(stateHash, outcomeHash);
        if (!((status.fingerprint == fp))) revert fingerprintMismatch();
        SingleAssetExit[] memory outcome = abi.decode(outcomeBytes, (SingleAssetExit[]));
        if (!((assetIndex < outcome.length))) revert badAssetIndex();
        if (!((assetIndex < outcome.length))) revert badAssetIndex();
        SingleAssetExit memory exit = outcome[assetIndex];
        address asset = exit.asset;
        uint256 lock = holdingsLock[fromChannelId];
        if (!((lock == 0))) revert reentered();
        holdingsLock[fromChannelId] = 1;
        uint256 held = heldValueOf(asset, fromChannelId);
        address me = address(this);
        if (!((spendTx.length == 1))) revert notSingleTransaction();
        if (!((0 < spendTx.length))) revert notSingleTransaction();
        Transaction memory tx0 = spendTx[0];
        if (!((tx0.boundParams.adaptContract == me))) revert wrongAdaptContract();
        if (!((tx0.boundParams.unshield == UnshieldType.none))) revert transferNotMint();
        bytes32 currentHolding = holdings[asset][fromChannelId];
        if (!((tx0.nullifiers.length == 1))) revert wrongNullifier();
        bytes32 expectedNullifier = ownedNullifierOf(currentHolding);
        if (!((0 < tx0.nullifiers.length))) revert wrongNullifier();
        bytes32 nullifier0 = tx0.nullifiers[0];
        if (!((nullifier0 == expectedNullifier))) revert wrongNullifier();
        bytes32 binding = transferBindingOf(fromChannelId, asset, currentHolding, outcomeHash, stateHash);
        if (!((tx0.boundParams.adaptParams == binding))) revert wrongAdaptParams();
        bytes32 expectedRemainderNpk = ownedNpk(remainderRandom);
        TransferFoldState memory st = TransferFoldState(held, 0, 0);
        if (!((exit.allocations.length <= 16))) revert tooManyAllocations();
        for (uint256 aIndex = 0; aIndex < exit.allocations.length; ++aIndex) {
            Allocation memory a = exit.allocations[aIndex];
            uint256 afford = ((a.allocationType == GUARANTEE) ? 0 : ((a.amount <= st.surplus) ? a.amount : st.surplus));
            if (!((afford == 0))) {
                if (!((st.outIdx < tx0.boundParams.publicOutputs.length))) revert noOutput();
                CommitmentPreimage memory outPreimage = tx0.boundParams.publicOutputs[st.outIdx];
                if (!((outPreimage.npk == a.destination))) revert payoutWrongDestination();
                if (!((outPreimage.token.tokenType == TokenType.erc20))) revert payoutNotErc20();
                if (!((outPreimage.token.tokenAddress == asset))) revert payoutWrongAsset();
                uint256 outVal = outPreimage.value;
                if (!((outVal == afford))) revert payoutValueMismatch();
            }
            if (!((afford <= st.surplus))) revert arithmetic();
            uint256 surplus2 = 0;
            unchecked { surplus2 = (st.surplus - afford); }
            uint256 total2 = 0;
            unchecked { total2 = (st.totalPayouts + afford); }
            if (!((total2 >= st.totalPayouts))) revert arithmetic();
            uint256 outIdx2 = ((afford == 0) ? st.outIdx : (st.outIdx + 1));
            TransferFoldState memory next = TransferFoldState(surplus2, total2, outIdx2);
            st = next;
        }
        uint256 remainder = st.surplus;
        if (!((remainder == 0))) {
            if (!((st.outIdx < tx0.boundParams.publicOutputs.length))) revert noOutput();
            CommitmentPreimage memory remainderOut = tx0.boundParams.publicOutputs[st.outIdx];
            if (!((remainderOut.npk == expectedRemainderNpk))) revert remainderNotAdjudicatorOwned();
            if (!((remainderOut.token.tokenType == TokenType.erc20))) revert remainderNotErc20();
            if (!((remainderOut.token.tokenAddress == asset))) revert remainderWrongAsset();
            uint256 remVal = remainderOut.value;
            if (!((remVal == remainder))) revert remainderValueMismatch();
            uint256 expectedCount = (st.outIdx + 1);
            if (!((tx0.boundParams.publicOutputs.length == expectedCount))) revert payoutCountMismatch();
        } else {
            if (!((tx0.boundParams.publicOutputs.length == st.outIdx))) revert payoutCountMismatch();
        }
        (bool outOk, bytes memory out) = poolAddr.call(abi.encodeWithSelector(bytes4(0x4b5d810b), spendTx));
        if (!outOk) revert poolCallFailed();
        if (!((out.length == 0))) revert poolCallFailed();
        if ((remainder == 0)) {
            holdings[asset][fromChannelId] = 0;
        } else {
            if (!((st.outIdx < tx0.commitments.length))) revert noOutput();
            bytes32 newCommitment = tx0.commitments[st.outIdx];
            CommitmentPreimage memory preimage = preimageOf(newCommitment);
            if (!((preimage.npk == expectedRemainderNpk))) revert remainderNotAdjudicatorOwned();
            if (!((preimage.token.tokenType == TokenType.erc20))) revert remainderNotErc20();
            if (!((preimage.token.tokenAddress == asset))) revert remainderWrongAsset();
            uint256 remVal2 = preimage.value;
            if (!((remVal2 == remainder))) revert remainderValueMismatch();
            holdings[asset][fromChannelId] = newCommitment;
        }
        holdingsLock[fromChannelId] = 0;
        uint256 newHeld = heldValueOf(asset, fromChannelId);
        emit AllocationUpdated(fromChannelId, asset, held, newHeld);
    }

    function reclaimTargetChecks(bytes32 targetChannelId, address asset, bytes32 targetStateHash, bytes memory targetOutcomeBytes, uint256 targetAssetIndex, uint256 guaranteeAmount) internal view returns (bool) {
        uint256 t = block.timestamp;
        ChannelStatus memory targetStatus = statusOf[targetChannelId];
        if (!((0 < targetStatus.finalizesAt))) revert notFinalized();
        if (!((targetStatus.finalizesAt <= t))) revert notFinalized();
        bytes32 targetOutcomeHash = keccak256(targetOutcomeBytes);
        bytes32 targetFp = fingerprintOf(targetStateHash, targetOutcomeHash);
        if (!((targetStatus.fingerprint == targetFp))) revert fingerprintMismatch();
        SingleAssetExit[] memory targetOutcome = abi.decode(targetOutcomeBytes, (SingleAssetExit[]));
        if (!((targetAssetIndex < targetOutcome.length))) revert badAssetIndex();
        if (!((targetAssetIndex < targetOutcome.length))) revert badAssetIndex();
        SingleAssetExit memory targetExit = targetOutcome[targetAssetIndex];
        if (!((targetExit.asset == asset))) revert targetAssetMismatch();
        if (!((1 < targetExit.allocations.length))) revert badAssetIndex();
        if (!((0 < targetExit.allocations.length))) revert badAssetIndex();
        Allocation memory targetLeft = targetExit.allocations[0];
        if (!((1 < targetExit.allocations.length))) revert badAssetIndex();
        Allocation memory targetRight = targetExit.allocations[1];
        uint256 totalReclaimed = 0;
        unchecked { totalReclaimed = (targetLeft.amount + targetRight.amount); }
        if (!((totalReclaimed >= targetLeft.amount))) revert arithmetic();
        if (!((totalReclaimed == guaranteeAmount))) revert guaranteeAmountMismatch();
        return true;
    }

    function reclaimTargetAmounts(bytes32 targetChannelId, address asset, uint256 targetAssetIndex, bytes memory targetOutcomeBytes) internal pure returns (Allocation[] memory) {
        SingleAssetExit[] memory targetOutcome = abi.decode(targetOutcomeBytes, (SingleAssetExit[]));
        if (!((targetAssetIndex < targetOutcome.length))) revert badAssetIndex();
        SingleAssetExit memory targetExit = targetOutcome[targetAssetIndex];
        return targetExit.allocations;
    }

    function reclaimChecks(ReclaimArgs memory args, bytes memory newSourceOutcomeBytes) internal view returns (ReclaimChecks memory) {
        uint256 t = block.timestamp;
        ChannelStatus memory sourceStatus = statusOf[args.sourceChannelId];
        if (!((0 < sourceStatus.finalizesAt))) revert notFinalized();
        if (!((sourceStatus.finalizesAt <= t))) revert notFinalized();
        bytes32 sourceStateHash = stateHashOf(args.sourceChannelId, args.variablePart);
        bytes32 sourceOutcomeHash = keccak256(args.sourceOutcomeBytes);
        bytes32 sourceFp = fingerprintOf(sourceStateHash, sourceOutcomeHash);
        if (!((sourceStatus.fingerprint == sourceFp))) revert fingerprintMismatch();
        SingleAssetExit[] memory sourceOutcome = abi.decode(args.sourceOutcomeBytes, (SingleAssetExit[]));
        if (!((args.sourceAssetIndex < sourceOutcome.length))) revert badAssetIndex();
        if (!((args.sourceAssetIndex < sourceOutcome.length))) revert badAssetIndex();
        SingleAssetExit memory sourceExit = sourceOutcome[args.sourceAssetIndex];
        address asset = sourceExit.asset;
        if (!((args.indexOfTargetInSource < sourceExit.allocations.length))) revert badAssetIndex();
        if (!((args.indexOfTargetInSource < sourceExit.allocations.length))) revert badAssetIndex();
        Allocation memory guarantee = sourceExit.allocations[args.indexOfTargetInSource];
        if (!((guarantee.allocationType == GUARANTEE))) revert notGuarantee();
        GuaranteeMetadata memory gmeta = abi.decode(guarantee.metadata, (GuaranteeMetadata));
        bytes32 targetChannelId = guarantee.destination;
        bool targetChecks = reclaimTargetChecks(targetChannelId, asset, args.targetStateHash, args.targetOutcomeBytes, args.targetAssetIndex, guarantee.amount);
        targetChecks;
        SingleAssetExit[] memory newSourceOutcome = abi.decode(newSourceOutcomeBytes, (SingleAssetExit[]));
        if (!((args.sourceAssetIndex < newSourceOutcome.length))) revert badAssetIndex();
        if (!((args.sourceAssetIndex < newSourceOutcome.length))) revert badAssetIndex();
        SingleAssetExit memory newSourceExit = newSourceOutcome[args.sourceAssetIndex];
        if (!((newSourceExit.asset == asset))) revert targetAssetMismatch();
        if (!((sourceExit.allocations.length == (newSourceExit.allocations.length + 1)))) revert newOutcomeLengthMismatch();
        bytes32 gleft = gmeta.left;
        bytes32 gright = gmeta.right;
        Allocation[] memory targetAmounts = reclaimTargetAmounts(targetChannelId, asset, args.targetAssetIndex, args.targetOutcomeBytes);
        if (!((0 < targetAmounts.length))) revert badAssetIndex();
        Allocation memory targetLeft = targetAmounts[0];
        if (!((1 < targetAmounts.length))) revert badAssetIndex();
        Allocation memory targetRight = targetAmounts[1];
        ReclaimFoldState memory rst = ReclaimFoldState(0, false, false);
        if (!((sourceExit.allocations.length <= 16))) revert tooManyAllocations();
        for (uint256 oldIndex = 0; oldIndex < sourceExit.allocations.length; ++oldIndex) {
            Allocation memory old = sourceExit.allocations[oldIndex];
            bool isTarget = (oldIndex == args.indexOfTargetInSource);
            bool bumpLeft = (!(isTarget) && (!(rst.foundLeft) && (old.destination == gleft)));
            bool bumpRight = (!(isTarget) && (!(rst.foundRight) && (old.destination == gright)));
            uint256 bumpedLeftAmount = 0;
            unchecked { bumpedLeftAmount = (old.amount + targetLeft.amount); }
            if (!((bumpedLeftAmount >= old.amount))) revert arithmetic();
            uint256 bumpedRightAmount = 0;
            unchecked { bumpedRightAmount = (old.amount + targetRight.amount); }
            if (!((bumpedRightAmount >= old.amount))) revert arithmetic();
            uint256 expectedAmount = (bumpLeft ? bumpedLeftAmount : (bumpRight ? bumpedRightAmount : old.amount));
            if (!(isTarget)) {
                if (!((rst.newIdx < newSourceExit.allocations.length))) revert newOutcomeMismatch();
                Allocation memory newEntry = newSourceExit.allocations[rst.newIdx];
                if (!((newEntry.destination == old.destination))) revert newOutcomeMismatch();
                if (!((newEntry.amount == expectedAmount))) revert newOutcomeMismatch();
                if (!((newEntry.allocationType == old.allocationType))) revert newOutcomeMismatch();
            }
            uint256 newIdx2 = (isTarget ? rst.newIdx : (rst.newIdx + 1));
            bool foundLeft2 = (rst.foundLeft || bumpLeft);
            bool foundRight2 = (rst.foundRight || bumpRight);
            ReclaimFoldState memory next = ReclaimFoldState(newIdx2, foundLeft2, foundRight2);
            rst = next;
        }
        if (!(rst.foundLeft)) revert notFoundLeft();
        if (!(rst.foundRight)) revert notFoundRight();
        bytes32 newOutcomeHash = keccak256(newSourceOutcomeBytes);
        bytes32 newSourceFp = fingerprintOf(sourceStateHash, newOutcomeHash);
        ReclaimChecks memory r = ReclaimChecks(asset, targetChannelId, guarantee.amount, newSourceFp);
        return r;
    }

    function reclaimSettle(address asset, bytes32 sourceChannelId, bytes32 targetChannelId, uint256 guaranteeAmount, uint256 sourceRandom, uint256 targetRandom, Transaction[] memory spendTx) internal {
        uint256 sourceHeld = heldValueOf(asset, sourceChannelId);
        uint256 targetHeld = heldValueOf(asset, targetChannelId);
        if (!((guaranteeAmount <= sourceHeld))) revert arithmetic();
        uint256 newSourceHeld = 0;
        unchecked { newSourceHeld = (sourceHeld - guaranteeAmount); }
        uint256 newTargetHeld = 0;
        unchecked { newTargetHeld = (targetHeld + guaranteeAmount); }
        if (!((newTargetHeld >= targetHeld))) revert arithmetic();
        address me = address(this);
        if (!((spendTx.length == 1))) revert notSingleTransaction();
        if (!((0 < spendTx.length))) revert notSingleTransaction();
        Transaction memory tx0 = spendTx[0];
        if (!((tx0.boundParams.adaptContract == me))) revert wrongAdaptContract();
        if (!((tx0.boundParams.unshield == UnshieldType.none))) revert transferNotMint();
        bytes32 binding = reclaimBindingOf(sourceChannelId, targetChannelId, guaranteeAmount);
        if (!((tx0.boundParams.adaptParams == binding))) revert wrongAdaptParams();
        bytes32 sourceHolding = holdings[asset][sourceChannelId];
        bytes32 targetHolding = holdings[asset][targetChannelId];
        bytes32 expectedSourceNullifier = ownedNullifierOf(sourceHolding);
        if ((targetHeld == 0)) {
            if (!((tx0.nullifiers.length == 1))) revert wrongNullifier();
            if (!((0 < tx0.nullifiers.length))) revert wrongNullifier();
            bytes32 nullifier0 = tx0.nullifiers[0];
            if (!((nullifier0 == expectedSourceNullifier))) revert wrongNullifier();
        } else {
            bytes32 expectedTargetNullifier = ownedNullifierOf(targetHolding);
            if (!((tx0.nullifiers.length == 2))) revert wrongNullifier();
            if (!((0 < tx0.nullifiers.length))) revert wrongNullifier();
            bytes32 nullifier0 = tx0.nullifiers[0];
            if (!((1 < tx0.nullifiers.length))) revert wrongNullifier();
            bytes32 nullifier1 = tx0.nullifiers[1];
            if (!((nullifier0 == expectedSourceNullifier))) revert wrongNullifier();
            if (!((nullifier1 == expectedTargetNullifier))) revert wrongNullifier();
        }
        bytes32 expectedSourceNpk = ownedNpk(sourceRandom);
        bytes32 expectedTargetNpk = ownedNpk(targetRandom);
        if (!((newSourceHeld == 0))) {
            if (!((0 < tx0.boundParams.publicOutputs.length))) revert noOutput();
            CommitmentPreimage memory sourceOut = tx0.boundParams.publicOutputs[0];
            if (!((sourceOut.npk == expectedSourceNpk))) revert remainderNotAdjudicatorOwned();
            if (!((sourceOut.token.tokenType == TokenType.erc20))) revert remainderNotErc20();
            if (!((sourceOut.token.tokenAddress == asset))) revert remainderWrongAsset();
            uint256 sourceOutVal = sourceOut.value;
            if (!((sourceOutVal == newSourceHeld))) revert remainderValueMismatch();
        }
        uint256 targetOutIdx = ((newSourceHeld == 0) ? 0 : 1);
        if (!((targetOutIdx < tx0.boundParams.publicOutputs.length))) revert noOutput();
        CommitmentPreimage memory targetOut = tx0.boundParams.publicOutputs[targetOutIdx];
        if (!((targetOut.npk == expectedTargetNpk))) revert remainderNotAdjudicatorOwned();
        if (!((targetOut.token.tokenType == TokenType.erc20))) revert remainderNotErc20();
        if (!((targetOut.token.tokenAddress == asset))) revert remainderWrongAsset();
        uint256 targetOutVal = targetOut.value;
        if (!((targetOutVal == newTargetHeld))) revert remainderValueMismatch();
        uint256 expectedOutputCount = ((newSourceHeld == 0) ? 1 : 2);
        if (!((tx0.boundParams.publicOutputs.length == expectedOutputCount))) revert payoutCountMismatch();
        (bool outOk, bytes memory out) = poolAddr.call(abi.encodeWithSelector(bytes4(0x4b5d810b), spendTx));
        if (!outOk) revert poolCallFailed();
        if (!((out.length == 0))) revert poolCallFailed();
        if ((newSourceHeld == 0)) {
            holdings[asset][sourceChannelId] = 0;
        } else {
            if (!((0 < tx0.commitments.length))) revert noOutput();
            bytes32 newSourceCommitment = tx0.commitments[0];
            CommitmentPreimage memory sourcePreimage = preimageOf(newSourceCommitment);
            if (!((sourcePreimage.npk == expectedSourceNpk))) revert remainderNotAdjudicatorOwned();
            uint256 sourcePreimageVal = sourcePreimage.value;
            if (!((sourcePreimageVal == newSourceHeld))) revert remainderValueMismatch();
            holdings[asset][sourceChannelId] = newSourceCommitment;
        }
        if (!((targetOutIdx < tx0.commitments.length))) revert noOutput();
        bytes32 newTargetCommitment = tx0.commitments[targetOutIdx];
        CommitmentPreimage memory targetPreimage = preimageOf(newTargetCommitment);
        if (!((targetPreimage.npk == expectedTargetNpk))) revert remainderNotAdjudicatorOwned();
        uint256 targetPreimageVal = targetPreimage.value;
        if (!((targetPreimageVal == newTargetHeld))) revert remainderValueMismatch();
        holdings[asset][targetChannelId] = newTargetCommitment;
    }

    function reclaim(ReclaimArgs memory args, bytes memory newSourceOutcomeBytes, uint256 sourceRandom, uint256 targetRandom, Transaction[] memory spendTx) external {
        ReclaimChecks memory checks = reclaimChecks(args, newSourceOutcomeBytes);
        uint256 lock = holdingsLock[args.sourceChannelId];
        if (!((lock == 0))) revert reentered();
        holdingsLock[args.sourceChannelId] = 1;
        ChannelStatus memory sourceStatus = statusOf[args.sourceChannelId];
        statusOf[args.sourceChannelId] = ChannelStatus(sourceStatus.turnNumRecord, sourceStatus.finalizesAt, checks.newSourceFp);
        reclaimSettle(checks.asset, args.sourceChannelId, checks.targetChannelId, checks.guaranteeAmount, sourceRandom, targetRandom, spendTx);
        holdingsLock[args.sourceChannelId] = 0;
        emit Reclaimed(args.sourceChannelId);
    }
}
