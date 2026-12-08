// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.31;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract AdjudicatorSol {
    error wrongChainId();
    error channelFinalized();
    error notSingleState();
    error turnNumMismatch();
    error notIncreasing();
    error wrongSigCount();
    error notAuthorized();
    error tooManyParticipants();
    error challengerNotParticipant();
    error notFinalState();
    error mustNotUnshield();
    error wrongAdaptContract();
    error wrongAdaptParams();
    error depositNoteNotAdjudicatorOwned();
    error notErc20();
    error assetNotConfigured();
    error heldMismatch();
    error depositNotPositive();
    error reentered();
    error notSingleTransaction();
    error poolCallFailed();
    error noOutput();
    error collateralNotAdjudicatorOwned();
    error collateralNotErc20();
    error collateralWrongAsset();
    error collateralValueMismatch();
    error arithmetic();
    error notFinalized();
    error outcomeMismatch();
    error fingerprintMismatch();
    error wrongAsset();
    error noHoldings();
    error tooManyAllocations();
    error overAllocation();
    error transferNotMint();
    error notOwnedByAdjudicator();
    error wrongNullifiers();
    error remainderNotAdjudicatorOwned();
    error remainderNotErc20();
    error remainderWrongAsset();
    error remainderValueMismatch();
    error badSig();
    error tooManyAssets();
    event Deposited(bytes32 indexed channelId, address asset, uint256 amountHeld);
    event AllocationUpdated(bytes32 indexed channelId, uint256 initialHoldings);
    event ChallengeRegistered(bytes32 indexed channelId, uint256 turnNumRecord, uint256 finalizesAt, address challenger);
    event ChallengeCleared(bytes32 indexed channelId, uint256 newTurnNumRecord);
    event Concluded(bytes32 indexed channelId, uint256 finalizesAt);
    enum TokenType { erc20, erc721, erc1155 }
    enum UnshieldType { none, normal, redirect }
    struct ChannelSignature {
        uint8 v;
        bytes32 r;
        bytes32 s;
        bytes raw;
    }
    struct FixedPart {
        address[] participants;
        uint256 chainId;
        uint256 challengeDuration;
    }
    struct VariablePart {
        bytes outcome;
        bytes appData;
        uint256 turnNum;
        bool isFinal;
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
        uint256 turnNumRecord;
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
    struct Allocation {
        bytes32 destination;
        uint256 amount;
        uint8 allocationType;
        bytes metadata;
    }
    struct SingleAssetExit {
        address asset;
        bytes assetMetadata;
        Allocation[] allocations;
    }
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

    function isAuthorizedBy(bytes32 digest, ChannelSignature memory sig, address participant) internal view returns (bool) {
        address signer = ecrecover(digest, sig.v, sig.r, sig.s);
        if ((signer == participant)) {
            return true;
        } else {
            bool hasC = (participant.code.length > 0);
            if (!(hasC)) {
                return false;
            } else {
                (bool ok, bytes memory out) = participant.staticcall(abi.encodeWithSelector(bytes4(0x1626ba7e), digest, sig.raw));
                if ((ok && (out.length >= 32))) {
                    bytes4 magic = abi.decode(out, (bytes4));
                    return (magic == EIP1271_MAGIC);
                } else {
                    return false;
                }
            }
        }
    }

    function channelIdOf(FixedPart memory fixedPart) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(fixedPart.chainId, fixedPart.participants, fixedPart.challengeDuration));
        return h;
    }

    function stateDigest(bytes32 channelId, VariablePart memory vp) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(channelId, vp.appData, vp.outcome, vp.turnNum, vp.isFinal));
        return h;
    }

    function outcomeDigest(VariablePart memory vp) internal pure returns (bytes32) {
        bytes32 h = keccak256(vp.outcome);
        return h;
    }

    function fingerprintOf(bytes32 stateHash, bytes32 outcomeHash) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(stateHash, outcomeHash));
        return h;
    }

    function preimageOf(bytes32 commitment) internal view returns (CommitmentPreimage memory) {
        (bool outOk, bytes memory out) = poolAddr.staticcall(abi.encodeWithSelector(bytes4(0xaea84375), commitment));
        if (!outOk) revert poolCallFailed();
        CommitmentPreimage memory preimage = abi.decode(out, (CommitmentPreimage));
        return preimage;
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

    function depositBindingOf(bytes32 channelId, uint256 expectedHeld) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(channelId, expectedHeld));
        return h;
    }

    function depositBinding(bytes32 channelId, uint256 expectedHeld) external pure returns (bytes32) {
        bytes32 r = depositBindingOf(channelId, expectedHeld);
        return r;
    }

    function transferBinding(bytes32 channelId, address asset, bytes32 currentHolding, uint256 remainder) internal pure returns (bytes32) {
        bytes32 h = keccak256(abi.encode(channelId, asset, currentHolding, remainder));
        return h;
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

    function challenge(FixedPart memory fixedPart, uint256 largestTurnNum, VariablePart[] memory variableParts, ChannelSignature[] memory sigs, ChannelSignature memory challengerSig) external {
        uint256 cid = block.chainid;
        if (!((fixedPart.chainId == cid))) revert wrongChainId();
        bytes32 channelId = channelIdOf(fixedPart);
        ChannelStatus memory status = statusOf[channelId];
        uint256 t = block.timestamp;
        if (!(!(((0 < status.finalizesAt) && (status.finalizesAt <= t))))) revert channelFinalized();
        if (!((variableParts.length == 1))) revert notSingleState();
        if (!((0 < variableParts.length))) revert notSingleState();
        VariablePart memory candidate = variableParts[0];
        if (!((candidate.turnNum == largestTurnNum))) revert turnNumMismatch();
        if (!((status.turnNumRecord < largestTurnNum))) revert notIncreasing();
        if (!((sigs.length == fixedPart.participants.length))) revert wrongSigCount();
        bytes32 stateHash = stateDigest(channelId, candidate);
        if (!((fixedPart.participants.length <= 16))) revert tooManyParticipants();
        for (uint256 participantIndex = 0; participantIndex < fixedPart.participants.length; ++participantIndex) {
            address participant = fixedPart.participants[participantIndex];
            if (!((participantIndex < sigs.length))) revert wrongSigCount();
            ChannelSignature memory sig = sigs[participantIndex];
            bool authorized = isAuthorizedBy(stateHash, sig, participant);
            if (!(authorized)) revert notAuthorized();
        }
        bool foundChallenger = false;
        if (!((fixedPart.participants.length <= 16))) revert tooManyParticipants();
        for (uint256 participantIndex = 0; participantIndex < fixedPart.participants.length; ++participantIndex) {
            address participant = fixedPart.participants[participantIndex];
            bool authorized = isAuthorizedBy(stateHash, challengerSig, participant);
            bool next = (foundChallenger || authorized);
            foundChallenger = next;
        }
        if (!(foundChallenger)) revert challengerNotParticipant();
        bytes32 outcomeHash = outcomeDigest(candidate);
        bytes32 fp = fingerprintOf(stateHash, outcomeHash);
        uint256 finalizesAt = 0;
        unchecked { finalizesAt = (t + fixedPart.challengeDuration); }
        if (!((finalizesAt >= t))) revert arithmetic();
        ChannelStatus memory newStatus = ChannelStatus(largestTurnNum, finalizesAt, fp);
        statusOf[channelId] = newStatus;
        address challenger = msg.sender;
        emit ChallengeRegistered(channelId, largestTurnNum, finalizesAt, challenger);
    }

    function checkpoint(FixedPart memory fixedPart, uint256 largestTurnNum, VariablePart[] memory variableParts, ChannelSignature[] memory sigs) external {
        uint256 cid = block.chainid;
        if (!((fixedPart.chainId == cid))) revert wrongChainId();
        bytes32 channelId = channelIdOf(fixedPart);
        ChannelStatus memory status = statusOf[channelId];
        uint256 t = block.timestamp;
        if (!(!(((0 < status.finalizesAt) && (status.finalizesAt <= t))))) revert channelFinalized();
        if (!((variableParts.length == 1))) revert notSingleState();
        if (!((0 < variableParts.length))) revert notSingleState();
        VariablePart memory candidate = variableParts[0];
        if (!((candidate.turnNum == largestTurnNum))) revert turnNumMismatch();
        if (!((status.turnNumRecord < largestTurnNum))) revert notIncreasing();
        if (!((sigs.length == fixedPart.participants.length))) revert wrongSigCount();
        bytes32 stateHash = stateDigest(channelId, candidate);
        if (!((fixedPart.participants.length <= 16))) revert tooManyParticipants();
        for (uint256 participantIndex = 0; participantIndex < fixedPart.participants.length; ++participantIndex) {
            address participant = fixedPart.participants[participantIndex];
            if (!((participantIndex < sigs.length))) revert wrongSigCount();
            ChannelSignature memory sig = sigs[participantIndex];
            bool authorized = isAuthorizedBy(stateHash, sig, participant);
            if (!(authorized)) revert notAuthorized();
        }
        ChannelStatus memory newStatus = ChannelStatus(largestTurnNum, 0, 0);
        statusOf[channelId] = newStatus;
        emit ChallengeCleared(channelId, largestTurnNum);
    }

    function conclude(FixedPart memory fixedPart, VariablePart memory variablePart, ChannelSignature[] memory sigs) external {
        uint256 cid = block.chainid;
        if (!((fixedPart.chainId == cid))) revert wrongChainId();
        if (!(variablePart.isFinal)) revert notFinalState();
        bytes32 channelId = channelIdOf(fixedPart);
        ChannelStatus memory status = statusOf[channelId];
        if (!((status.finalizesAt == 0))) revert channelFinalized();
        if (!((sigs.length == fixedPart.participants.length))) revert wrongSigCount();
        bytes32 stateHash = stateDigest(channelId, variablePart);
        if (!((fixedPart.participants.length <= 16))) revert tooManyParticipants();
        for (uint256 participantIndex = 0; participantIndex < fixedPart.participants.length; ++participantIndex) {
            address participant = fixedPart.participants[participantIndex];
            if (!((participantIndex < sigs.length))) revert wrongSigCount();
            ChannelSignature memory sig = sigs[participantIndex];
            bool authorized = isAuthorizedBy(stateHash, sig, participant);
            if (!(authorized)) revert notAuthorized();
        }
        bytes32 outcomeHash = outcomeDigest(variablePart);
        bytes32 fp = fingerprintOf(stateHash, outcomeHash);
        uint256 t = block.timestamp;
        ChannelStatus memory newStatus = ChannelStatus(0, t, fp);
        statusOf[channelId] = newStatus;
        emit Concluded(channelId, t);
    }

    function depositFromNote(bytes32 channelId, uint256 expectedHeld, Transaction[] memory transactions) external {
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
        if (!((depositNote.npk == bytes32(uint256(uint160(me)))))) revert depositNoteNotAdjudicatorOwned();
        if (!((depositNote.token.tokenType == TokenType.erc20))) revert notErc20();
        address asset = depositNote.token.tokenAddress;
        bool configured = isAssetOf(asset);
        if (!(configured)) revert assetNotConfigured();
        uint256 held = heldValueOf(asset, channelId);
        if (!((held == expectedHeld))) revert heldMismatch();
        uint256 depositAmount = depositNote.value;
        if (!((held < depositAmount))) revert depositNotPositive();
        uint256 lock = holdingsLock[channelId];
        if (!((lock == 0))) revert reentered();
        holdingsLock[channelId] = 1;
        (bool outOk, bytes memory out) = poolAddr.call(abi.encodeWithSelector(bytes4(0x407ae1b2), transactions));
        if (!outOk) revert poolCallFailed();
        if (!((out.length == 0))) revert poolCallFailed();
        if (!((0 < transaction.commitments.length))) revert noOutput();
        bytes32 newCommitment = transaction.commitments[0];
        CommitmentPreimage memory preimage = preimageOf(newCommitment);
        if (!((preimage.npk == bytes32(uint256(uint160(me)))))) revert collateralNotAdjudicatorOwned();
        if (!((preimage.token.tokenType == TokenType.erc20))) revert collateralNotErc20();
        if (!((preimage.token.tokenAddress == asset))) revert collateralWrongAsset();
        uint256 preimageValue = preimage.value;
        if (!((preimageValue == depositAmount))) revert collateralValueMismatch();
        holdings[asset][channelId] = newCommitment;
        holdingsLock[channelId] = 0;
        emit Deposited(channelId, asset, depositAmount);
    }

    function transfer(address asset, bytes32 channelId, bytes32 outcomeHash, bytes32 stateHash, SingleAssetExit memory exit, Transaction[] memory spendTx) external {
        ChannelStatus memory status = statusOf[channelId];
        if (!((0 < status.finalizesAt))) revert notFinalized();
        uint256 t = block.timestamp;
        if (!((status.finalizesAt <= t))) revert notFinalized();
        bytes32 computedOutcomeHash = keccak256(abi.encode(exit));
        if (!((outcomeHash == computedOutcomeHash))) revert outcomeMismatch();
        bytes32 fp = fingerprintOf(stateHash, outcomeHash);
        if (!((status.fingerprint == fp))) revert fingerprintMismatch();
        if (!((exit.asset == asset))) revert wrongAsset();
        bytes32 currentHolding = holdings[asset][channelId];
        if (!(!((uint256(currentHolding) == 0)))) revert noHoldings();
        uint256 lock = holdingsLock[channelId];
        if (!((lock == 0))) revert reentered();
        holdingsLock[channelId] = 1;
        uint256 held = heldValueOf(asset, channelId);
        uint256 total = 0;
        if (!((exit.allocations.length <= 16))) revert tooManyAllocations();
        for (uint256 aIndex = 0; aIndex < exit.allocations.length; ++aIndex) {
            Allocation memory a = exit.allocations[aIndex];
            uint256 total2 = 0;
            unchecked { total2 = (total + a.amount); }
            if (!((total2 >= total))) revert arithmetic();
            total = total2;
        }
        if (!((total <= held))) revert overAllocation();
        if (!((total <= held))) revert arithmetic();
        uint256 remainder = 0;
        unchecked { remainder = (held - total); }
        if (!((spendTx.length == 1))) revert notSingleTransaction();
        if (!((0 < spendTx.length))) revert notSingleTransaction();
        Transaction memory tx0 = spendTx[0];
        address me = address(this);
        if (!((tx0.boundParams.ownerField == bytes32(uint256(uint160(me)))))) revert notOwnedByAdjudicator();
        if (!((tx0.boundParams.unshield == UnshieldType.none))) revert transferNotMint();
        if (!((tx0.boundParams.adaptContract == me))) revert wrongAdaptContract();
        bytes32 binding = transferBinding(channelId, asset, currentHolding, remainder);
        if (!((tx0.boundParams.adaptParams == binding))) revert wrongAdaptParams();
        if (!((tx0.nullifiers.length == 1))) revert wrongNullifiers();
        if (!((0 < tx0.nullifiers.length))) revert wrongNullifiers();
        bytes32 n0 = tx0.nullifiers[0];
        if (!((n0 == currentHolding))) revert wrongNullifiers();
        (bool outOk, bytes memory out) = poolAddr.call(abi.encodeWithSelector(bytes4(0x4b5d810b), spendTx));
        if (!outOk) revert poolCallFailed();
        if (!((out.length == 0))) revert poolCallFailed();
        if ((remainder == 0)) {
            holdings[asset][channelId] = 0;
        } else {
            if (!((0 < tx0.commitments.length))) revert noOutput();
            bytes32 newCommitment = tx0.commitments[0];
            CommitmentPreimage memory preimage = preimageOf(newCommitment);
            if (!((preimage.npk == bytes32(uint256(uint160(me)))))) revert remainderNotAdjudicatorOwned();
            if (!((preimage.token.tokenType == TokenType.erc20))) revert remainderNotErc20();
            if (!((preimage.token.tokenAddress == asset))) revert remainderWrongAsset();
            uint256 remVal = preimage.value;
            if (!((remVal == remainder))) revert remainderValueMismatch();
            holdings[asset][channelId] = newCommitment;
        }
        holdingsLock[channelId] = 0;
        emit AllocationUpdated(channelId, held);
    }
}
