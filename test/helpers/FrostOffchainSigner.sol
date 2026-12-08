// SPDX-License-Identifier: MIT
pragma solidity ^0.8.37;

import {FROSTOffchain, SigningKey} from 'frost-secp256k1-evm/FROSTOffchain.sol';
import {Vm} from 'forge-std/Vm.sol';

/**
 * @notice Cross-pragma bridge for test/HubCustodianSol.t.sol: env/armada-sol/HubCustodianSol.sol
 * pins solc EXACTLY 0.8.31 (Charter's emitted, Blanc-verified build), which cannot share a
 * compilation unit with frost-secp256k1-evm (floor ^0.8.37) -- importing FROSTOffchain directly
 * into a file that also imports HubCustodianSol.sol is a version-range conflict solc rejects
 * outright. This contract is a separate compilation unit the 0.8.31-pinned test reaches only
 * through `deployCode`/a plain interface (test/HubCustodianSol.t.sol's `IFrostOffchainSigner`),
 * never a Solidity import, so no single solc invocation needs to satisfy both floors at once.
 * @dev `sign` produces a genuine single-signer FROST-secp256k1-KECCAK256 Schnorr signature
 * (frost-secp256k1-evm's own off-chain reference signer, the same one
 * test/FROSTExternal.t.sol/test/HubCustodian.t.sol use) over an arbitrary scalar private key --
 * the same shape HubCustodianSol.sol's `FROST.verifySignature` (delegatecalling the real
 * src/FROSTExternal.sol) checks, whether or not that signer is actually the custodian's
 * authorized group.
 */
contract FrostOffchainSigner {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256('hevm cheat code')))));

    /// @dev The secp256k1 public key of `scalar`, split into its X/Y coordinates.
    function publicKeyXY(uint256 scalar) external returns (uint256 x, uint256 y) {
        Vm.Wallet memory wallet = vm.createWallet(scalar);
        return (wallet.publicKeyX, wallet.publicKeyY);
    }

    function sign(uint256 scalar, bytes32 messageHash)
        external
        returns (uint256 rx, uint256 ry, uint256 z)
    {
        SigningKey key = FROSTOffchain.signingKeyFromScalar(scalar);
        return FROSTOffchain.createSignature(key, messageHash);
    }
}
