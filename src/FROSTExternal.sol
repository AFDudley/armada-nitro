// SPDX-License-Identifier: MIT
pragma solidity 0.8.37;

import {FROST as InternalFROST} from 'frost-secp256k1-evm/FROST.sol';

/**
 * @title FROSTExternal
 * @notice An externally linkable `FROST` library for contracts that cannot inline
 * frost-secp256k1-evm's `FROST` (whose functions are `internal`, so solc copies their code into
 * every caller). `verifySignature` and `isValidPublicKey` here keep frost-secp256k1-evm's exact
 * 6-arg / 2-arg signatures and delegate straight to its real implementation -- no re-encoding, no
 * `uint256[6]` array packing, no second code path to audit for divergence from upstream.
 * @dev `public` (not `internal`) visibility is what makes these calls external: solc emits a
 * `DELEGATECALL` to a deployed copy of this library instead of inlining the logic, so a
 * contract that imports this file links against one FROSTExternal deployment (e.g. Charter's
 * HubCustodianSol) rather than carrying its own inlined copy of frost-secp256k1-evm's bytecode.
 */
library FROST {
    /// @dev See frost-secp256k1-evm/FROST.sol's `verifySignature` for the full specification.
    function verifySignature(
        uint256 publicKeyX,
        uint256 publicKeyY,
        uint256 signatureCommitmentX,
        uint256 signatureCommitmentY,
        uint256 signatureZ,
        bytes32 messageHash
    ) public view returns (bool) {
        return InternalFROST.verifySignature(
            publicKeyX, publicKeyY, signatureCommitmentX, signatureCommitmentY, signatureZ, messageHash
        );
    }

    /// @dev See frost-secp256k1-evm/FROST.sol's `isValidPublicKey` for the full specification.
    function isValidPublicKey(uint256 publicKeyX, uint256 publicKeyY) public pure returns (bool) {
        return InternalFROST.isValidPublicKey(publicKeyX, publicKeyY);
    }
}
