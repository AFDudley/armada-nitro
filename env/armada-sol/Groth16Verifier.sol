// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.31;

/// Groth16Verifier: the pool's trusted, external BN254 Groth16 checker and key registry
/// (armada-laconic Wave 3 Decision D2; `ArmadaSol/PoolContract.lean`'s module comment).
///
/// `PoolSol` holds this contract's address as `immutable verifier` and reaches `isSealed`,
/// `verify` and `verifyOwned` through Charter's `staticcallSelector` construct: a normal Solidity
/// inter-contract call, `target.staticcall(abi.encodeWithSelector(sel, args))`, with the real
/// 4-byte selector of each function below -- zero `fallback()` tag dispatch.
///
/// `registerKey`, `registerOwnedKey` and `seal` are ordinary external functions with the normal
/// Solidity ABI: the fee admin calls them directly from an EOA, the same write-once discipline
/// `PoolSol`'s registration calls used before the Wave 3 split (a key, once set, is never
/// replaced; `seal` closes registration for good and cannot be undone).
///
/// This file is hand-written, not a Charter `contract` (`ArmadaSol/PoolContract.lean` is the only
/// generated Solidity in this package): it is outside this repo's Lean trust boundary, exactly as
/// the BN254 precompiles themselves always were. `PoolCanHappen.lean` states its behaviour only
/// as a `World.call` hypothesis at the chosen address, never by importing this file's logic.
contract Groth16Verifier {
    error notFeeAdmin();
    error alreadySealed();
    error keyAlreadySet();
    error keyNotSet();
    error ecAddFailed();
    error ecMulFailed();
    error pairingFailed();
    error pointOutsideField();
    error pointNotOnCurve();
    error icLengthMismatch();
    error inputOutsideField();
    error tooManyInputs();
    error invalidKey();

    struct G1Point {
        uint256 x;
        uint256 y;
    }

    struct G2Point {
        uint256[2] x;
        uint256[2] y;
    }

    struct VerifyingKey {
        string artifactsIPFSHash;
        G1Point alpha1;
        G2Point beta2;
        G2Point gamma2;
        G2Point delta2;
        G1Point[] ic;
    }

    struct SnarkProof {
        G1Point a;
        G2Point b;
        G1Point c;
    }

    struct ShapedKey {
        uint256 nullifiers;
        uint256 commitments;
        VerifyingKey key;
    }

    uint256 internal constant PRIME_Q =
        21888242871839275222246405745257275088696311157297823662689037894645226208583;
    uint256 internal constant SNARK_SCALAR_FIELD =
        21888242871839275222246405745257275088548364400416034343698204186575808495617;

    mapping(uint256 => mapping(uint256 => VerifyingKey)) internal verificationKeys;
    mapping(uint256 => mapping(uint256 => VerifyingKey)) internal ownedVerificationKeys;
    bool internal sealed_;
    address internal immutable feeAdmin;

    constructor(address feeAdmin_) {
        feeAdmin = feeAdmin_;
    }

    function registerKey(ShapedKey memory k) external {
        if (msg.sender != feeAdmin) revert notFeeAdmin();
        if (sealed_) revert alreadySealed();
        if (k.key.alpha1.x == 0) revert invalidKey();
        if (verificationKeys[k.nullifiers][k.commitments].alpha1.x != 0) revert keyAlreadySet();
        verificationKeys[k.nullifiers][k.commitments] = k.key;
    }

    function registerOwnedKey(ShapedKey memory k) external {
        if (msg.sender != feeAdmin) revert notFeeAdmin();
        if (sealed_) revert alreadySealed();
        if (k.key.alpha1.x == 0) revert invalidKey();
        if (ownedVerificationKeys[k.nullifiers][k.commitments].alpha1.x != 0) revert keyAlreadySet();
        ownedVerificationKeys[k.nullifiers][k.commitments] = k.key;
    }

    function seal() external {
        if (msg.sender != feeAdmin) revert notFeeAdmin();
        if (sealed_) revert alreadySealed();
        sealed_ = true;
    }

    function isSealed() external view returns (bool) {
        return sealed_;
    }

    function ecAdd(G1Point memory p1, G1Point memory p2) internal view returns (G1Point memory) {
        (bool ok, bytes memory out) = address(6).staticcall(abi.encode(p1.x, p1.y, p2.x, p2.y));
        if (!ok) revert ecAddFailed();
        return abi.decode(out, (G1Point));
    }

    function ecMul(G1Point memory p, uint256 s) internal view returns (G1Point memory) {
        (bool ok, bytes memory out) = address(7).staticcall(abi.encode(p.x, p.y, s));
        if (!ok) revert ecMulFailed();
        return abi.decode(out, (G1Point));
    }

    function negate(G1Point memory p) internal pure returns (G1Point memory) {
        bool isZero = (p.x == 0 && p.y == 0);
        if (!(isZero || (p.x < PRIME_Q && p.y < PRIME_Q))) revert pointOutsideField();
        uint256 ySquared = mulmod(p.y, p.y, PRIME_Q);
        uint256 xSquared = mulmod(p.x, p.x, PRIME_Q);
        uint256 xCubed = mulmod(xSquared, p.x, PRIME_Q);
        uint256 xCubedPlusB = addmod(xCubed, 3, PRIME_Q);
        if (!(isZero || ySquared == xCubedPlusB)) revert pointNotOnCurve();
        uint256 negY = (PRIME_Q - p.y) % PRIME_Q;
        return G1Point(p.x, negY);
    }

    function pairing4(
        G1Point memory a1, G2Point memory a2,
        G1Point memory b1, G2Point memory b2,
        G1Point memory c1, G2Point memory c2,
        G1Point memory d1, G2Point memory d2
    ) internal view returns (bool) {
        (bool ok, bytes memory out) = address(8).staticcall(abi.encode(
            a1.x, a1.y, a2.x[0], a2.x[1], a2.y[0], a2.y[1],
            b1.x, b1.y, b2.x[0], b2.x[1], b2.y[0], b2.y[1],
            c1.x, c1.y, c2.x[0], c2.x[1], c2.y[0], c2.y[1],
            d1.x, d1.y, d2.x[0], d2.x[1], d2.y[0], d2.y[1]
        ));
        if (!ok) revert pairingFailed();
        return abi.decode(out, (uint256)) != 0;
    }

    function snarkVerify(VerifyingKey storage vk, SnarkProof memory proof, uint256[] memory inputs)
        internal
        view
        returns (bool)
    {
        if (vk.ic.length != inputs.length + 1) revert icLengthMismatch();
        if (inputs.length > 64) revert tooManyInputs();
        G1Point memory vkX = vk.ic[0];
        for (uint256 i = 0; i < inputs.length; ++i) {
            if (inputs[i] >= SNARK_SCALAR_FIELD) revert inputOutsideField();
            vkX = ecAdd(vkX, ecMul(vk.ic[i + 1], inputs[i]));
        }
        return pairing4(negate(proof.a), proof.b, vk.alpha1, vk.beta2, vkX, vk.gamma2, proof.c, vk.delta2);
    }

    /// Checks a plain (non-owned) transaction's proof against the key registered for its shape
    /// (`PrivacyPool.verify`, `PrivacyPool.sol:506-552`): the public inputs are
    /// `[merkleRoot, boundParamsHash, nullifiers…, commitments…]`.
    function verify(
        SnarkProof memory proof,
        bytes32 merkleRoot,
        bytes32 boundParamsHash,
        bytes32[] memory nullifiers,
        bytes32[] memory commitments
    ) external view returns (bool) {
        VerifyingKey storage vk = verificationKeys[nullifiers.length][commitments.length];
        if (vk.alpha1.x == 0) revert keyNotSet();
        uint256[] memory inputs = new uint256[](2 + nullifiers.length + commitments.length);
        inputs[0] = uint256(merkleRoot);
        inputs[1] = uint256(boundParamsHash);
        for (uint256 i = 0; i < nullifiers.length; ++i) inputs[2 + i] = uint256(nullifiers[i]);
        for (uint256 i = 0; i < commitments.length; ++i) {
            inputs[2 + nullifiers.length + i] = uint256(commitments[i]);
        }
        return snarkVerify(vk, proof, inputs);
    }

    /// Checks a contract-owned transaction's proof against the owned key registered for its shape
    /// (`PrivacyPool.verifyOwned`, `PrivacyPool.sol:562-601`): the public inputs are
    /// `[merkleRoot, boundParamsHash, nullifiers…, commitments…, ownerField]`.
    function verifyOwned(
        SnarkProof memory proof,
        bytes32 merkleRoot,
        bytes32 boundParamsHash,
        bytes32[] memory nullifiers,
        bytes32[] memory commitments,
        bytes32 ownerField
    ) external view returns (bool) {
        VerifyingKey storage vk = ownedVerificationKeys[nullifiers.length][commitments.length];
        if (vk.alpha1.x == 0) revert keyNotSet();
        uint256[] memory inputs = new uint256[](3 + nullifiers.length + commitments.length);
        inputs[0] = uint256(merkleRoot);
        inputs[1] = uint256(boundParamsHash);
        for (uint256 i = 0; i < nullifiers.length; ++i) inputs[2 + i] = uint256(nullifiers[i]);
        for (uint256 i = 0; i < commitments.length; ++i) {
            inputs[2 + nullifiers.length + i] = uint256(commitments[i]);
        }
        inputs[2 + nullifiers.length + commitments.length] = uint256(ownerField);
        return snarkVerify(vk, proof, inputs);
    }
}
