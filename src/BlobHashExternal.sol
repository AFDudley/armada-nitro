// SPDX-License-Identifier: MIT
pragma solidity 0.8.37;

/**
 * @title BlobHashExternal
 * @notice Externally linkable `BlobHash` library for Charter-emitted contracts (`DailyAggregatorSol`,
 * `RootChainSol`) that read EIP-4844 transaction blob versioned hashes.
 * @dev `public view` visibility causes solc to emit a `DELEGATECALL` to one deployed copy of this
 * library, executing `BLOBHASH` (opcode 0x49) in the caller's exact transaction context so it reads
 * the real `tx.blob_versioned_hashes[index]` (returning `bytes32(0)` if `index` is out of range).
 */
library BlobHash {
    function hashAt(uint256 index) public view returns (bytes32 h) {
        assembly {
            h := blobhash(index)
        }
    }
}
