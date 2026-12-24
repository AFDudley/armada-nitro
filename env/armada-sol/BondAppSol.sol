// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.31;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract BondAppSol {
    error invalidParticipants();
    error proofNotEmpty();
    error invalidSignerMask();
    error notSlashed();
    error notRetired();
    error alreadySlashed();
    error arbiterCallFailed();
    error rootChainCallFailed();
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
    bytes4 internal constant IS_RETIRED_SEL = bytes4(0x49343cee);
    bytes4 internal constant IS_SLASHED_SEL = bytes4(0x53d21c90);
    address internal immutable rootChain;
    address internal immutable slashingArbiter;

    constructor(address rootChain_, address slashingArbiter_) {
        rootChain = rootChain_;
        slashingArbiter = slashingArbiter_;
    }

    function stateIsSupported(FixedPart memory fixedPart, RecoveredVariablePart[] memory proof, RecoveredVariablePart memory candidate) external view returns (bool, string memory) {
        if (!((fixedPart.participants.length == 2))) revert invalidParticipants();
        if (!((proof.length == 0))) revert proofNotEmpty();
        if ((candidate.signedBy == 3)) {
            return (true, "");
        } else {
            if ((candidate.signedBy == 2)) {
                (bool slashedOutOk, bytes memory slashedOut) = slashingArbiter.staticcall(abi.encodeWithSelector(IS_SLASHED_SEL));
                if (!slashedOutOk) revert arbiterCallFailed();
                bool slashed = abi.decode(slashedOut, (bool));
                if (!(slashed)) revert notSlashed();
                return (true, "");
            } else {
                if (!((candidate.signedBy == 1))) revert invalidSignerMask();
                (bool retiredOutOk, bytes memory retiredOut) = rootChain.staticcall(abi.encodeWithSelector(IS_RETIRED_SEL));
                if (!retiredOutOk) revert rootChainCallFailed();
                bool retired = abi.decode(retiredOut, (bool));
                if (!(retired)) revert notRetired();
                (bool slashedOutOk, bytes memory slashedOut) = slashingArbiter.staticcall(abi.encodeWithSelector(IS_SLASHED_SEL));
                if (!slashedOutOk) revert arbiterCallFailed();
                bool slashed = abi.decode(slashedOut, (bool));
                if (!(!(slashed))) revert alreadySlashed();
                return (true, "");
            }
        }
    }
}
