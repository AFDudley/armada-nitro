// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.31;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract NameAppSol {
    error invalidParticipants();
    error invalidSignerMask();
    error invalidProofLength();
    error malformedAppData();
    error emptyAuthorityHash();
    error emptyLrnHash();
    error emptyTargetCid();
    error nonZeroDeleteCid();
    error registryCallFailed();
    error notAuthorityOwner();
    error invalidPrevSignerMask();
    error authorityMismatch();
    error turnNumOverflow();
    error nonSequentialTurnNum();
    enum NameOpKind { setName, deleteName }
    enum AssetType { defaultAsset, erc721, erc1155, qualified }
    struct NameState {
        bytes32 authorityHash;
        bytes32 lrnHash;
        NameOpKind op;
        bytes32 targetCid;
    }
    struct RecoveredVariablePart {
        VariablePart variablePart;
        uint256 signedBy;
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
    struct FixedPart {
        address[] participants;
        uint64 channelNonce;
        address appDefinition;
        uint48 challengeDuration;
    }
    bytes4 internal constant OWNER_OF_SEL = bytes4(0x7dd56411);
    address internal immutable authorityRegistry;

    constructor(address authorityRegistry_) {
        authorityRegistry = authorityRegistry_;
    }

    function validateNameState(NameState memory ns) internal pure returns (bool) {
        if (!((uint256(ns.authorityHash) != 0))) revert emptyAuthorityHash();
        if (!((uint256(ns.lrnHash) != 0))) revert emptyLrnHash();
        if ((ns.op == NameOpKind.setName)) {
            if (!((uint256(ns.targetCid) != 0))) revert emptyTargetCid();
        } else {
            if (!((uint256(ns.targetCid) == 0))) revert nonZeroDeleteCid();
        }
        return true;
    }

    function stateIsSupported(FixedPart memory fixedPart, RecoveredVariablePart[] memory proof, RecoveredVariablePart memory candidate) external view returns (bool, string memory) {
        if (!((fixedPart.participants.length == 1))) revert invalidParticipants();
        if (!((candidate.signedBy == 1))) revert invalidSignerMask();
        if (!((0 < fixedPart.participants.length))) revert invalidParticipants();
        address owner = fixedPart.participants[0];
        if (!((owner != address(0)))) revert notAuthorityOwner();
        NameState memory candState = abi.decode(candidate.variablePart.appData, (NameState));
        bool okCand = validateNameState(candState);
        okCand;
        (bool ownerOutOk, bytes memory ownerOut) = authorityRegistry.staticcall(abi.encodeWithSelector(OWNER_OF_SEL, candState.authorityHash));
        if (!ownerOutOk) revert registryCallFailed();
        address regOwner = abi.decode(ownerOut, (address));
        if (!((regOwner == owner))) revert notAuthorityOwner();
        if ((proof.length == 0)) {
            return (true, "");
        } else {
            if (!((proof.length == 1))) revert invalidProofLength();
            if (!((0 < proof.length))) revert invalidProofLength();
            RecoveredVariablePart memory prev = proof[0];
            if (!((prev.signedBy == 1))) revert invalidPrevSignerMask();
            NameState memory prevState = abi.decode(prev.variablePart.appData, (NameState));
            bool okPrev = validateNameState(prevState);
            okPrev;
            if (!((candState.authorityHash == prevState.authorityHash))) revert authorityMismatch();
            uint256 prevTurn = prev.variablePart.turnNum;
            uint256 candTurn = candidate.variablePart.turnNum;
            uint256 expectedTurn = 0;
            unchecked { expectedTurn = (prevTurn + 1); }
            if (!((expectedTurn >= prevTurn))) revert turnNumOverflow();
            if (!((candTurn == expectedTurn))) revert nonSequentialTurnNum();
            return (true, "");
        }
    }
}
