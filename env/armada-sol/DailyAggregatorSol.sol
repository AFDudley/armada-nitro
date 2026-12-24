// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.31;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

library BlobHash {
    function hashAt(uint256 index) public view returns (bytes32) {
        (index);
        block.timestamp;
        revert("BlobHash: library not linked");
    }
}

contract DailyAggregatorSol {
    error zeroMerkleRoot();
    error dayAlreadyPublished();
    error tooManyBlobs();
    error blobOracleFailed();
    error blobMissing();
    event BlobRecorded(bytes32 indexed versionedHash);
    event DayPublished(uint256 indexed dayId, bytes32 indexed merkleRoot, uint256 blobCount);
    mapping(uint256 => bytes32) internal dayRoots;
    mapping(bytes32 => bool) internal blobPublished;

    constructor() {
    }

    function recordBlobsInternal(uint256 blobCount) internal {
        if (!((blobCount <= 16))) revert tooManyBlobs();
        for (uint256 iIndex = 0; iIndex < 16; ++iIndex) {
            uint256 i = iIndex;
            if ((i < blobCount)) {
                bytes32 h = BlobHash.hashAt(i);
                if (!((h != 0))) revert blobMissing();
                blobPublished[h] = true;
                emit BlobRecorded(h);
            }
        }
    }

    function recordBlobs(uint256 blobCount) external {
        recordBlobsInternal(blobCount);
    }

    function publishDay(uint256 dayId, bytes32 merkleRoot, uint256 blobCount) external {
        if (!((merkleRoot != 0))) revert zeroMerkleRoot();
        bytes32 existing = dayRoots[dayId];
        if (!((existing == 0))) revert dayAlreadyPublished();
        recordBlobsInternal(blobCount);
        dayRoots[dayId] = merkleRoot;
        emit DayPublished(dayId, merkleRoot, blobCount);
    }

    function isBlobPublished(bytes32 versionedHash) external view returns (bool) {
        bool ok = blobPublished[versionedHash];
        return ok;
    }

    function dayRoot(uint256 dayId) external view returns (bytes32) {
        bytes32 r = dayRoots[dayId];
        return r;
    }
}
