// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.31;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract ConsensusAppSol {
    error proofNotEmpty();
    error notUnanimous();
    error tooManyParticipants();
    enum AssetType { defaultAsset, erc721, erc1155, qualified }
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

    constructor() {
    }

    function stateIsSupported(FixedPart memory fixedPart, RecoveredVariablePart[] memory proof, RecoveredVariablePart memory candidate) external pure returns (bool, string memory) {
        if (!((proof.length == 0))) revert proofNotEmpty();
        if (!((1 <= (uint256(1) << fixedPart.participants.length)))) revert tooManyParticipants();
        uint256 fullMask = 0;
        unchecked { fullMask = ((uint256(1) << fixedPart.participants.length) - 1); }
        if (!((candidate.signedBy == fullMask))) revert notUnanimous();
        return (true, "");
    }
}
