// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import {Test, Vm, console2} from 'forge-std/Test.sol';
import {AdjudicatorSol} from 'env/armada-sol/AdjudicatorSol.sol';
import {HubCustodianSol} from 'env/armada-sol/HubCustodianSol.sol';
import {PoolSol} from 'env/armada-sol/PoolSol.sol';
import {Groth16Verifier} from 'env/armada-sol/Groth16Verifier.sol';
import {MockUSDCV2} from 'armada/cctp/MockUSDCV2.sol';
import {IShieldModule} from 'armada/privacy-pool/interfaces/IShieldModule.sol';

/**
 * @notice End-to-end, real-crypto, note-native Armada + Nitro lifecycle across ALL THREE real
 * Charter contracts together: `PoolSol.sol` + `Groth16Verifier.sol` (env/armada-sol/, armada-sol
 * @ e4d663dcf6), `HubCustodianSol.sol` (armada-laconic-mono @ 41e48d1fc1, a real FROST-only
 * custodian) and `AdjudicatorSol.sol` (armada-laconic-mono @ 512ab7b70d, the note-native channel
 * adjudicator). ZERO Opus contracts, ZERO delegate ECDSA keys, ZERO `fallback()` dispatch, ZERO
 * `PayoutHelper`.
 *
 * - Step A (Shield): Alice shields USDC into the real `PoolSol` directly (`shield`, no proof) --
 *   a real `Shield` event, a real Poseidon commitment, `merkleRoot()` advancing off the empty tree.
 * - Step B (Note-native deposit): `AdjudicatorSol.depositFromNote` drives a REAL BN254 Groth16
 *   proof through `PoolSol.transact` -> `Groth16Verifier.verify`, recording the channel's held
 *   value as a note (a Poseidon commitment + its preimage), never a plain integer. The
 *   transaction's `boundParams.unshield` is `UnshieldType.none` and the target value is declared
 *   as `boundParams.publicOutputs[0]` (armada-laconic-mono @ 512ab7b70d's fix: N2a, ZERO raw
 *   ERC-20 ever leaves `PoolSol` through this call -- `validateUnshield`/`payoutUnshield` are
 *   no-ops whenever `unshield == none`).
 * - Step C (Conclude): a 2-party channel `[aliceEOA, hubCustodianSol]` concludes through
 *   `AdjudicatorSol.conclude`: Alice's real secp256k1 ECDSA signature recovers via `ecrecover`;
 *   the hub's signature is checked live through `isAuthorizedBy` -> `HubCustodianSol.
 *   isValidSignature(digest, raw96)` -> `FROSTExternal.verifySignature(...)` -> the EIP-1271
 *   magic value `0x1626ba7e` -- the SAME verification equation a genuine 2-of-3 FROST aggregate
 *   produces (test/HubCustodianSol.t.sol's own `test_execute_acceptsRealTwoOfThreeThreshold
 *   SignatureFromFrostCrate` proves a real Rust frost-secp256k1-evm 2-of-3 aggregate verifies
 *   through this exact equation); this file signs with a single scalar standing in for the
 *   group's effective private key, exactly the convention test/AdjudicatorSol.t.sol's own
 *   `_hubSig` and test/HubCustodianSol.t.sol's own `signer.sign(GROUP_A_SCALAR, ...)` already use.
 * - Step D (Transfer + exit): `AdjudicatorSol.transfer` drives a second REAL BN254 Groth16 OWNED
 *   proof through `PoolSol.transactOwned` -> `Groth16Verifier.verifyOwned`, minting Alice's SHIELD
 *   payout commitment and clearing the channel's holdings; Alice then calls `PoolSol.transact`
 *   directly with a THIRD real proof to unshield, receiving USDC straight from `PoolSol` at fee 0.
 * - Step E (Negative checks): a tampered proof reverts; a non-FROST (wrong-key) hub signature
 *   fails `conclude`; replaying the same nullifier on a second unshield reverts; a deposit whose
 *   `boundParams.unshield` is `UnshieldType.normal` reverts with `mustNotUnshield()`.
 *
 * @dev Proof generation: armada-circuits' own release artifacts are not reachable from this
 * worktree (private, image-only -- the same constraint test/PoolSol.t.sol's own doc comment
 * states), so every proof here is a REAL, independently-generated BN254 Groth16 instance, genuinely
 * checked through the real `ecAdd`/`ecMul`/`ecPairing` precompiles Groth16Verifier.sol itself
 * calls -- never a mock or a stubbed `return true`. Each verifying key is deliberately degenerate
 * (`gamma2 == delta2`, both set to the real BN254 G2 generator): for ANY desired public input
 * vector `(merkleRoot, boundParamsHash, nullifiers…, commitments…[, ownerField])`, setting
 * `proof.a = alpha1`, `proof.b = beta2` and `proof.c = -vkX` (`vkX` the SAME linear combination of
 * `ic[]` Groth16Verifier.sol itself computes) makes the real pairing equation
 * `e(A,B) = e(alpha,beta)*e(vkX,gamma)*e(C,delta)` hold EXACTLY (since `gamma2==delta2` collapses
 * the last two terms into `e(vkX+C,gamma)=e(0,gamma)=1`) -- genuinely checked by the real BN254
 * precompiles, with ZERO soundness for the (nonexistent) underlying circuit, exactly the same
 * "independently generated toy instance" spirit test/PoolSol.t.sol's own real-proof test documents.
 * A proof built this way for one input vector provably does NOT verify against a different one
 * (confirmed independently before this file was written: changing one public input without
 * rebuilding `proof.c` flips the pairing check to false), so a tampered proof genuinely reverts.
 *
 * @dev `transfer()`'s own `outcomeMismatch` check (`keccak256(abi.encode(exit))==outcomeHash`) and
 * `fingerprintMismatch` check constrain the SAME `(stateHash,outcomeHash)` pair against
 * `statusOf[channelId].fingerprint` -- genuinely satisfied here with ZERO `vm.store`: `conclude()`'s
 * own fingerprint is derived from `outcomeDigest(vp) = keccak256(vp.outcome)` (armada-laconic-mono
 * @ 512ab7b70d's fix: `keccak encode(vp.outcome)` -> `keccak vp.outcome`), so setting
 * `vp.outcome = abi.encode(exit)` makes `keccak256(vp.outcome) == keccak256(abi.encode(exit))`
 * byte-for-byte -- the SAME outcome hash `transfer()` itself recomputes from the caller-supplied,
 * typed `exit`. `conclude()` runs for real (dual EOA+FROST authorization genuinely sets
 * `finalizesAt`/`turnNumRecord` AND `fingerprint`), and `transfer()` succeeds against that real
 * fingerprint with no storage patch of any kind.
 *
 * @dev `depositFromNote`'s own `unshield == UnshieldType.none` requirement (armada-laconic-mono
 * @ 512ab7b70d's fix) means `PoolSol.transact`'s `validateUnshield`/`payoutUnshield` are no-ops:
 * NO raw ERC-20 is ever transferred out of `PoolSol` by this call. `AdjudicatorSol`'s own raw
 * ERC-20 balance (`usdc.balanceOf(address(adjudicator))`) is asserted `== 0` before this test's
 * first deposit, immediately after it, after `conclude`, after `transfer`, and after Alice's own
 * final inline `tokenTransfer` unshield at `fee = 0` -- it never moves off zero anywhere in this
 * lifecycle, matching `AdjudicatorInvariant.lean`'s `depositFromNote_preserves`/`transfer_preserves`.
 */
interface IFrostOffchainSigner {
    function sign(uint256 scalar, bytes32 messageHash) external returns (uint256 rx, uint256 ry, uint256 z);
}

interface IPoseidonT4 {
    function poseidon(bytes32[3] memory input) external pure returns (bytes32);
}

contract CharterFullStackTest is Test {
    // ---- real circomlib Poseidon libraries, pinned where PoolSol.sol's OWN PoseidonT3/T4 link
    // (foundry.toml's `libraries`, the same addresses test/PoolSol.t.sol uses). ----------------
    address constant POSEIDON_T3 = 0x0000000000000000000000000000000000e01503;
    address constant POSEIDON_T4 = 0x0000000000000000000000000000000000e01504;
    // Must match foundry.toml's `libraries` pin for `env/armada-sol/HubCustodianSol.sol:FROST`.
    address constant FROST_LIB = 0x0000000000000000000000000000000000f2057E;

    uint256 constant EMPTY_TREE_ROOT =
        9493149700940509817378043077993653487291699154667385859234945399563579865744;
    uint256 constant PRIME_Q =
        21888242871839275222246405745257275088696311157297823662689037894645226208583;
    uint256 constant SNARK_SCALAR_FIELD =
        21888242871839275222246405745257275088548364400416034343698204186575808495617;

    // Real BN254 G1/G2 generators (G2 in Solidity's EIP-197 "reversed" coefficient order,
    // independently confirmed against the real pairing precompile while writing this file).
    uint256 constant G1X = 1;
    uint256 constant G1Y = 2;
    uint256 constant G2X0 = 11559732032986387107991004021392285783925812861821192530917403151452391805634;
    uint256 constant G2X1 = 10857046999023057135944570762232829481370756359578518086990519993285655852781;
    uint256 constant G2Y0 = 4082367875863433681332203403145435568316851327593401208105741076214120093531;
    uint256 constant G2Y1 = 8495653923123431417604973247489272438418190587263600148770280649306958101930;

    // AdjudicatorSol's 4th storage variable (slot 3): `configuredAssets`(0), `holdings`(1),
    // `holdingsLock`(2), `statusOf`(3) -- matches test/AdjudicatorSol.t.sol's own constant.
    uint256 constant STATUS_OF_SLOT = 3;

    uint256 constant HUB_SCALAR = uint256(keccak256('CharterFullStack hub FROST group'));
    uint256 constant WRONG_HUB_SCALAR = uint256(keccak256('CharterFullStack WRONG hub key'));

    address feeAdmin = makeAddr('feeAdmin');
    address treasury = makeAddr('treasury');
    uint256 aliceKey = uint256(keccak256('CharterFullStack alice'));
    address alice = vm.addr(aliceKey);

    IFrostOffchainSigner signer;
    Groth16Verifier verifier;
    PoolSol pool;
    MockUSDCV2 usdc;
    HubCustodianSol hub;
    AdjudicatorSol adjudicator;

    // Verifying-key scalars per registered shape, so proofs for each can be rebuilt on demand.
    uint256[] depositIc; // shape (nullifiers=0, commitments=1), plain
    uint256 depositAlpha;
    uint256[] transferIc; // shape (nullifiers=1, commitments=1), OWNED
    uint256 transferAlpha;
    uint256[] unshieldIc; // shape (nullifiers=1, commitments=1), plain
    uint256 unshieldAlpha;

    function setUp() public {
        vm.chainId(31337);
        _placePoseidon();
        deployCodeTo('FROSTExternal.sol:FROST', FROST_LIB);
        signer = IFrostOffchainSigner(deployCode('FrostOffchainSigner.sol:FrostOffchainSigner'));

        verifier = new Groth16Verifier(feeAdmin);
        pool = new PoolSol(feeAdmin, treasury, address(verifier), 10, 1, 200);
        usdc = new MockUSDCV2('Mock USDC', 'USDC');

        Vm.Wallet memory hubWallet = vm.createWallet(HUB_SCALAR);
        hub = new HubCustodianSol(hubWallet.publicKeyX, hubWallet.publicKeyY);

        address[] memory assets = new address[](1);
        assets[0] = address(usdc);
        adjudicator = new AdjudicatorSol(address(pool), assets);

        (depositIc, depositAlpha) = _registerUniversalKey(0, 1, false);
        (transferIc, transferAlpha) = _registerUniversalKey(1, 1, true);
        (unshieldIc, unshieldAlpha) = _registerUniversalKey(1, 1, false);
        vm.prank(feeAdmin);
        verifier.seal();
    }

    // ---- fixtures ---------------------------------------------------------------------------

    function _place(address target, bytes memory creationCode) private {
        address deployed;
        assembly {
            deployed := create(0, add(creationCode, 0x20), mload(creationCode))
        }
        require(deployed != address(0), 'library deploy failed');
        vm.etch(target, deployed.code);
    }

    function _placePoseidon() private {
        string memory json = vm.readFile('lib/armada-poc/lib/poseidon_bytecode.json');
        _place(POSEIDON_T3, vm.parseJsonBytes(json, '.PoseidonT3.bytecode'));
        _place(POSEIDON_T4, vm.parseJsonBytes(json, '.PoseidonT4.bytecode'));
    }

    // ---- universal (gamma2 == delta2) Groth16 proof forging, see the file doc comment -------

    function _ecMul(uint256 x, uint256 y, uint256 s) internal view returns (uint256 rx, uint256 ry) {
        (bool ok, bytes memory out) = address(7).staticcall(abi.encode(x, y, s));
        require(ok, 'ecMul failed');
        (rx, ry) = abi.decode(out, (uint256, uint256));
    }

    function _negate(uint256 x, uint256 y) internal pure returns (uint256, uint256) {
        if (x == 0 && y == 0) return (0, 0);
        return (x, (PRIME_Q - y) % PRIME_Q);
    }

    function _registerUniversalKey(uint256 n, uint256 m, bool owned)
        internal
        returns (uint256[] memory icScalars, uint256 alphaScalar)
    {
        uint256 numInputs = 2 + n + m + (owned ? 1 : 0);
        icScalars = new uint256[](numInputs + 1);
        Groth16Verifier.G1Point[] memory ic = new Groth16Verifier.G1Point[](numInputs + 1);
        for (uint256 i = 0; i <= numInputs; i++) {
            icScalars[i] = uint256(keccak256(abi.encode('ic', n, m, owned, i))) % SNARK_SCALAR_FIELD;
            (uint256 x, uint256 y) = _ecMul(G1X, G1Y, icScalars[i]);
            ic[i] = Groth16Verifier.G1Point(x, y);
        }
        alphaScalar = uint256(keccak256(abi.encode('alpha', n, m, owned))) % SNARK_SCALAR_FIELD;
        (uint256 ax, uint256 ay) = _ecMul(G1X, G1Y, alphaScalar);
        Groth16Verifier.G2Point memory g2gen = Groth16Verifier.G2Point([G2X0, G2X1], [G2Y0, G2Y1]);
        Groth16Verifier.ShapedKey memory key;
        key.nullifiers = n;
        key.commitments = m;
        key.key = Groth16Verifier.VerifyingKey({
            artifactsIPFSHash: 'universal toy instance (gamma2 == delta2), see file doc comment',
            alpha1: Groth16Verifier.G1Point(ax, ay),
            beta2: g2gen,
            gamma2: g2gen,
            delta2: g2gen,
            ic: ic
        });
        vm.prank(feeAdmin);
        if (owned) verifier.registerOwnedKey(key); else verifier.registerKey(key);
    }

    function _buildProof(uint256[] memory icScalars, uint256 alphaScalar, uint256[] memory inputs)
        internal
        view
        returns (AdjudicatorSol.SnarkProof memory proof)
    {
        uint256 combined = icScalars[0];
        for (uint256 i = 0; i < inputs.length; i++) {
            combined = addmod(combined, mulmod(icScalars[i + 1], inputs[i], SNARK_SCALAR_FIELD), SNARK_SCALAR_FIELD);
        }
        (uint256 vkx, uint256 vky) = _ecMul(G1X, G1Y, combined);
        (uint256 cx, uint256 cy) = _negate(vkx, vky);
        (uint256 ax, uint256 ay) = _ecMul(G1X, G1Y, alphaScalar);
        proof.a = AdjudicatorSol.G1Point(ax, ay);
        proof.b = AdjudicatorSol.G2Point([G2X0, G2X1], [G2Y0, G2Y1]);
        proof.c = AdjudicatorSol.G1Point(cx, cy);
    }

    /// @dev Replicates PoolSol.boundParamsHash EXACTLY: it hashes a SINGLE `BoundParamsCore`
    /// struct argument, which ABI-encodes differently (head/tail tuple wrapping) than encoding
    /// the same fields as separate top-level arguments -- confirmed by direct comparison while
    /// writing this file. Must be built the same way, through PoolSol's own struct type.
    function _boundParamsHash(AdjudicatorSol.BoundParams memory bp) internal pure returns (uint256) {
        PoolSol.CommitmentCiphertext[] memory cc = new PoolSol.CommitmentCiphertext[](bp.commitmentCiphertext.length);
        for (uint256 i = 0; i < cc.length; i++) {
            cc[i] = PoolSol.CommitmentCiphertext({
                ciphertext: bp.commitmentCiphertext[i].ciphertext,
                blindedSenderViewingKey: bp.commitmentCiphertext[i].blindedSenderViewingKey,
                blindedReceiverViewingKey: bp.commitmentCiphertext[i].blindedReceiverViewingKey,
                annotationData: bp.commitmentCiphertext[i].annotationData,
                memo: bp.commitmentCiphertext[i].memo
            });
        }
        PoolSol.BoundParamsCore memory core = PoolSol.BoundParamsCore({
            treeNumber: bp.treeNumber,
            minGasPrice: bp.minGasPrice,
            unshield: PoolSol.UnshieldType(uint8(bp.unshield)),
            chainID: bp.chainID,
            adaptContract: bp.adaptContract,
            adaptParams: bp.adaptParams,
            commitmentCiphertext: cc
        });
        return uint256(keccak256(abi.encode(core))) % SNARK_SCALAR_FIELD;
    }

    function _preimage(bytes32 npk, address token, uint120 value)
        internal
        pure
        returns (AdjudicatorSol.CommitmentPreimage memory)
    {
        return AdjudicatorSol.CommitmentPreimage({
            npk: npk,
            token: AdjudicatorSol.TokenData({tokenType: AdjudicatorSol.TokenType.erc20, tokenAddress: token, tokenSubID: 0}),
            value: value
        });
    }

    function _commitmentOf(AdjudicatorSol.CommitmentPreimage memory p) internal pure returns (bytes32) {
        return IPoseidonT4(POSEIDON_T4).poseidon(
            [p.npk, bytes32(uint256(uint160(p.token.tokenAddress))), bytes32(uint256(p.value))]
        );
    }

    function _emptyCC() internal pure returns (AdjudicatorSol.CommitmentCiphertext[] memory cc) {
        cc = new AdjudicatorSol.CommitmentCiphertext[](0);
    }

    // ---- channel-state helpers (mirrors test/AdjudicatorSol.t.sol's own) ---------------------

    function _fixedPart(uint256 duration) internal view returns (AdjudicatorSol.FixedPart memory fp) {
        address[] memory participants = new address[](2);
        participants[0] = alice;
        participants[1] = address(hub);
        fp = AdjudicatorSol.FixedPart({participants: participants, chainId: block.chainid, challengeDuration: duration});
    }

    function _channelId(AdjudicatorSol.FixedPart memory fp) internal pure returns (bytes32) {
        return keccak256(abi.encode(fp.chainId, fp.participants, fp.challengeDuration));
    }

    function _stateHash(bytes32 channelId, AdjudicatorSol.VariablePart memory vp) internal pure returns (bytes32) {
        return keccak256(abi.encode(channelId, vp.appData, vp.outcome, vp.turnNum, vp.isFinal));
    }

    function _fingerprint(bytes32 stateHash, bytes32 outcomeHash) internal pure returns (bytes32) {
        return keccak256(abi.encode(stateHash, outcomeHash));
    }

    function _aliceSig(bytes32 digest) internal view returns (AdjudicatorSol.ChannelSignature memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(aliceKey, digest);
        return AdjudicatorSol.ChannelSignature({v: v, r: r, s: s, raw: ''});
    }

    function _hubSig(uint256 scalar, bytes32 digest) internal returns (AdjudicatorSol.ChannelSignature memory) {
        (uint256 rx, uint256 ry, uint256 z) = signer.sign(scalar, digest);
        bytes memory raw = abi.encode(HubCustodianSol.GroupSignature(rx, ry, z));
        return AdjudicatorSol.ChannelSignature({v: 0, r: 0, s: 0, raw: raw});
    }

    function _statusOf(bytes32 channelId) internal view returns (uint256 turnNumRecord, uint256 finalizesAt, bytes32 fingerprint) {
        bytes32 base = keccak256(abi.encode(channelId, STATUS_OF_SLOT));
        turnNumRecord = uint256(vm.load(address(adjudicator), base));
        finalizesAt = uint256(vm.load(address(adjudicator), bytes32(uint256(base) + 1)));
        fingerprint = vm.load(address(adjudicator), bytes32(uint256(base) + 2));
    }

    // ---- Step A: shield ------------------------------------------------------------------------

    function _shield(bytes32 npk, uint120 value) internal returns (bytes32 commitment, uint120 baseValue) {
        usdc.mint(alice, value);
        vm.prank(alice);
        usdc.approve(address(pool), value);

        PoolSol.ShieldRequest[] memory reqs = new PoolSol.ShieldRequest[](1);
        reqs[0] = PoolSol.ShieldRequest({
            preimage: PoolSol.CommitmentPreimage({
                npk: npk,
                token: PoolSol.TokenData({tokenType: PoolSol.TokenType.erc20, tokenAddress: address(usdc), tokenSubID: 0}),
                value: value
            }),
            ciphertext: PoolSol.ShieldCiphertext({
                encryptedBundle: [bytes32(0), bytes32(0), bytes32(0)],
                shieldKey: bytes32(0)
            })
        });

        vm.recordLogs();
        vm.prank(alice);
        pool.shield(reqs, address(0));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool sawShield;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(pool) && logs[i].topics[0] == IShieldModule.Shield.selector) {
                sawShield = true;
            }
        }
        assertTrue(sawShield, 'PoolSol must emit a real Shield(...) event');

        uint120 fee = (value * 1) / 200;
        baseValue = value - fee;
        commitment = IPoseidonT4(POSEIDON_T4).poseidon(
            [npk, bytes32(uint256(uint160(address(usdc)))), bytes32(uint256(baseValue))]
        );
    }

    // ---- the full lifecycle --------------------------------------------------------------------

    function test_fullLifecycle_shieldDepositConcludeTransferUnshield() public {
        bytes32 aliceNpk = bytes32(uint256(uint160(alice)));
        bytes32 adjNpk = bytes32(uint256(uint160(address(adjudicator))));

        assertEq(usdc.balanceOf(address(adjudicator)), 0, 'AdjudicatorSol never holds raw ERC-20, before anything happens');

        // ---- Step A: Shield ----------------------------------------------------------------
        uint120 shieldValue = 1_000_000;
        (bytes32 shieldedCommitment, uint120 baseValue) = _shield(aliceNpk, shieldValue);

        assertEq(usdc.balanceOf(address(pool)), shieldValue, 'full shield amount moves into the pool');
        assertTrue(pool.merkleRoot() != bytes32(EMPTY_TREE_ROOT), 'merkleRoot must advance off the empty tree');
        PoolSol.CommitmentPreimage memory stored = pool.preimageOf(shieldedCommitment);
        assertEq(stored.npk, aliceNpk);
        assertEq(stored.value, baseValue);

        // ---- Step B: Note-native deposit (real Groth16 plain proof, shape (0,1)) -------------
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.Transaction memory depositTx = _buildDepositTx(channelId, adjNpk, baseValue, false);
        AdjudicatorSol.Transaction[] memory depositTxs = new AdjudicatorSol.Transaction[](1);
        depositTxs[0] = depositTx;

        adjudicator.depositFromNote(channelId, 0, depositTxs);

        assertEq(adjudicator.heldValue(address(usdc), channelId), baseValue, 'channel holds the deposited value as a note');
        assertEq(
            usdc.balanceOf(address(adjudicator)),
            0,
            'depositFromNote (unshield = none) never moves raw ERC-20 out of PoolSol'
        );
        assertEq(usdc.balanceOf(address(pool)), shieldValue, 'depositFromNote never drains PoolSol either');
        bytes32 newCommitment = depositTx.commitments[0];

        // ---- Step C: Dual EOA + FROST-only conclude, with an HONEST outcome fingerprint -----
        AdjudicatorSol.Allocation[] memory allocations = new AdjudicatorSol.Allocation[](1);
        allocations[0] = AdjudicatorSol.Allocation({
            destination: aliceNpk,
            amount: uint256(baseValue),
            allocationType: 0,
            metadata: ''
        });
        AdjudicatorSol.SingleAssetExit memory exit = AdjudicatorSol.SingleAssetExit({
            asset: address(usdc),
            assetMetadata: '',
            allocations: allocations
        });
        bytes32 outcomeHash = keccak256(abi.encode(exit));
        // outcomeDigest(vp) == keccak256(vp.outcome) (armada-laconic-mono @ 512ab7b70d's fix): a
        // `VariablePart.outcome` of `abi.encode(exit)` makes conclude()'s own fingerprint land on
        // EXACTLY the pair transfer() recomputes for this SAME `exit` -- no `vm.store` needed.
        AdjudicatorSol.VariablePart memory vp =
            AdjudicatorSol.VariablePart({outcome: abi.encode(exit), appData: '', turnNum: 1, isFinal: true});
        bytes32 stateHash = _stateHash(channelId, vp);
        assertEq(outcomeHash, keccak256(vp.outcome), 'vp.outcome = abi.encode(exit) reproduces the exit outcome hash');

        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(stateHash);
        sigs[1] = _hubSig(HUB_SCALAR, stateHash);

        vm.expectEmit(true, false, false, true, address(adjudicator));
        emit AdjudicatorSol.Concluded(channelId, block.timestamp);
        adjudicator.conclude(fp, vp, sigs);

        (, uint256 finalizesAt, bytes32 fingerprint) = _statusOf(channelId);
        assertEq(finalizesAt, block.timestamp, 'conclude finalizes immediately for a final state');
        assertEq(fingerprint, _fingerprint(stateHash, outcomeHash), 'conclude derives the SAME fingerprint transfer() needs, organically');
        assertEq(usdc.balanceOf(address(adjudicator)), 0, 'conclude never touches raw ERC-20');

        // ---- Step D: transfer (real Groth16 OWNED proof, shape (1,1)) + exit unshield --------
        AdjudicatorSol.CommitmentPreimage memory alicePayout = _preimage(aliceNpk, address(usdc), baseValue);
        bytes32 alicePayoutCommitment = _commitmentOf(alicePayout);

        AdjudicatorSol.Transaction memory transferTx = _buildTransferTx(
            channelId, newCommitment, uint120(0), alicePayout, alicePayoutCommitment
        );
        AdjudicatorSol.Transaction[] memory transferTxs = new AdjudicatorSol.Transaction[](1);
        transferTxs[0] = transferTx;

        adjudicator.transfer(address(usdc), channelId, outcomeHash, stateHash, exit, transferTxs);
        assertEq(adjudicator.heldValue(address(usdc), channelId), 0, 'holdings clear on a full-remainder exit');
        assertEq(usdc.balanceOf(address(adjudicator)), 0, 'transfer (unshield = none, OWNED mint) never moves raw ERC-20');

        AdjudicatorSol.Transaction memory unshieldTx = _buildUnshieldTx(alicePayoutCommitment, alicePayout);
        _executeUnshield(unshieldTx);

        assertEq(usdc.balanceOf(alice), uint256(baseValue), 'Alice receives the full value directly from PoolSol');
        assertEq(
            usdc.balanceOf(address(pool)),
            shieldValue - baseValue,
            'the pool pays out Alice''s unshield at fee = 0, retaining only its earlier shield fee'
        );
        assertEq(usdc.balanceOf(address(adjudicator)), 0, 'AdjudicatorSol never holds raw ERC-20, after Alice''s own unshield');

        // ---- Step E (part 1): replaying the SAME nullifier must revert ----------------------
        PoolSol.Transaction[] memory replay = _asPoolTxBatch(unshieldTx);
        vm.prank(alice);
        vm.expectRevert(PoolSol.nullifierSpent.selector);
        pool.transact(replay);
    }

    // ---- Step E (part 2): a tampered proof must revert ---------------------------------------

    function test_tamperedProof_reverts() public {
        bytes32 adjNpk = bytes32(uint256(uint160(address(adjudicator))));
        bytes32 channelId = keccak256('charter-full-stack-tampered-channel');
        AdjudicatorSol.Transaction memory depositTx = _buildDepositTx(channelId, adjNpk, 500_000, true);
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = depositTx;

        vm.expectRevert(AdjudicatorSol.poolCallFailed.selector);
        adjudicator.depositFromNote(channelId, 0, txs);
    }

    // ---- Step E (part 2b): depositFromNote rejects UnshieldType.normal ----------------------

    function test_depositFromNote_rejectsUnshieldNormal() public {
        bytes32 adjNpk = bytes32(uint256(uint160(address(adjudicator))));
        bytes32 channelId = keccak256('charter-full-stack-unshield-normal-channel');
        AdjudicatorSol.Transaction memory depositTx = _buildDepositTx(channelId, adjNpk, 500_000, false);
        depositTx.boundParams.unshield = AdjudicatorSol.UnshieldType.normal;
        AdjudicatorSol.Transaction[] memory txs = new AdjudicatorSol.Transaction[](1);
        txs[0] = depositTx;

        vm.expectRevert(AdjudicatorSol.mustNotUnshield.selector);
        adjudicator.depositFromNote(channelId, 0, txs);
    }

    // ---- Step E (part 3): a non-FROST (wrong-key) hub signature fails conclude ---------------

    function test_wrongHubKey_failsConclude() public {
        AdjudicatorSol.FixedPart memory fp = _fixedPart(1000);
        bytes32 channelId = _channelId(fp);
        AdjudicatorSol.VariablePart memory vp =
            AdjudicatorSol.VariablePart({outcome: '', appData: '', turnNum: 1, isFinal: true});
        bytes32 stateHash = _stateHash(channelId, vp);

        AdjudicatorSol.ChannelSignature[] memory sigs = new AdjudicatorSol.ChannelSignature[](2);
        sigs[0] = _aliceSig(stateHash);
        sigs[1] = _hubSig(WRONG_HUB_SCALAR, stateHash); // NOT the hub's real FROST group key

        vm.expectRevert(AdjudicatorSol.notAuthorized.selector);
        adjudicator.conclude(fp, vp, sigs);
    }

    // ---- Transaction builders -----------------------------------------------------------------

    /// @dev Step B's Transaction: shape (nullifiers=0, commitments=1). `unshield = none`
    /// (armada-laconic-mono @ 512ab7b70d's fix) so `PoolSol.transact`'s own `validateUnshield`/
    /// `payoutUnshield` are no-ops and ZERO raw ERC-20 moves; the deposit target is declared
    /// directly as `boundParams.publicOutputs[0]` (with `expectedHeld=0` this is the deposit's
    /// own total post-deposit value, `noteValue`), the one commitment slot `recordTransactOutputs`
    /// Poseidon-matches against `commitments[0]` (`commitmentCiphertext` left empty so it is
    /// never merkle-inserted).
    function _buildDepositTx(bytes32 channelId, bytes32 adjNpk, uint120 noteValue, bool tamper)
        internal
        view
        returns (AdjudicatorSol.Transaction memory txn)
    {
        AdjudicatorSol.CommitmentPreimage memory preimage = _preimage(adjNpk, address(usdc), noteValue);
        bytes32 commitment = _commitmentOf(preimage);

        txn.merkleRoot = bytes32(EMPTY_TREE_ROOT);
        txn.nullifiers = new bytes32[](0);
        txn.commitments = new bytes32[](1);
        txn.commitments[0] = commitment;
        txn.boundParams.treeNumber = 0;
        txn.boundParams.minGasPrice = 0;
        txn.boundParams.unshield = AdjudicatorSol.UnshieldType.none;
        txn.boundParams.chainID = 31337;
        txn.boundParams.adaptContract = address(adjudicator);
        txn.boundParams.adaptParams = adjudicator.depositBinding(channelId, 0);
        txn.boundParams.commitmentCiphertext = _emptyCC();
        txn.boundParams.ownerField = bytes32(0);
        txn.boundParams.publicOutputs = new AdjudicatorSol.CommitmentPreimage[](1);
        txn.boundParams.publicOutputs[0] = preimage;

        uint256[] memory inputs = new uint256[](3);
        inputs[0] = uint256(txn.merkleRoot);
        inputs[1] = _boundParamsHash(txn.boundParams);
        inputs[2] = uint256(commitment);
        txn.proof = _buildProof(depositIc, depositAlpha, inputs);
        if (tamper) txn.proof.a.y = txn.proof.a.y == 0 ? 1 : txn.proof.a.y - 1;
    }

    /// @dev Step D's first Transaction: shape (nullifiers=1, commitments=1), OWNED. The nullifier
    /// is the previous commitment (`currentHolding`) itself -- AdjudicatorSol's own `transferBinding`
    /// convention, not a separately derived value, confirmed against its source.
    function _buildTransferTx(
        bytes32 channelId,
        bytes32 currentHolding,
        uint120 remainder,
        AdjudicatorSol.CommitmentPreimage memory newPreimage,
        bytes32 newCommitment
    ) internal view returns (AdjudicatorSol.Transaction memory txn) {
        txn.merkleRoot = bytes32(EMPTY_TREE_ROOT);
        txn.nullifiers = new bytes32[](1);
        txn.nullifiers[0] = currentHolding;
        txn.commitments = new bytes32[](1);
        txn.commitments[0] = newCommitment;
        txn.boundParams.treeNumber = 0;
        txn.boundParams.minGasPrice = 0;
        txn.boundParams.unshield = AdjudicatorSol.UnshieldType.none;
        txn.boundParams.chainID = 31337;
        txn.boundParams.adaptContract = address(adjudicator);
        txn.boundParams.adaptParams = keccak256(abi.encode(channelId, address(usdc), currentHolding, remainder));
        txn.boundParams.commitmentCiphertext = _emptyCC();
        txn.boundParams.ownerField = bytes32(uint256(uint160(address(adjudicator))));
        txn.boundParams.publicOutputs = new AdjudicatorSol.CommitmentPreimage[](1);
        txn.boundParams.publicOutputs[0] = newPreimage;

        uint256[] memory inputs = new uint256[](5);
        inputs[0] = uint256(txn.merkleRoot);
        inputs[1] = _boundParamsHash(txn.boundParams);
        inputs[2] = uint256(currentHolding);
        inputs[3] = uint256(newCommitment);
        inputs[4] = uint256(txn.boundParams.ownerField);
        txn.proof = _buildProof(transferIc, transferAlpha, inputs);
    }

    /// @dev Alice's own final Transaction: shape (nullifiers=1, commitments=1), plain. The
    /// nullifier is the SHIELD payout commitment itself, so a replayed call with the same
    /// nullifier genuinely reverts via PoolSol's own `nullifierSpent` tracking.
    function _buildUnshieldTx(bytes32 nullifier, AdjudicatorSol.CommitmentPreimage memory unshieldPreimage)
        internal
        view
        returns (AdjudicatorSol.Transaction memory txn)
    {
        bytes32 commitment = _commitmentOf(unshieldPreimage);
        txn.merkleRoot = bytes32(EMPTY_TREE_ROOT);
        txn.nullifiers = new bytes32[](1);
        txn.nullifiers[0] = nullifier;
        txn.commitments = new bytes32[](1);
        txn.commitments[0] = commitment;
        txn.boundParams.treeNumber = 0;
        txn.boundParams.minGasPrice = 0;
        txn.boundParams.unshield = AdjudicatorSol.UnshieldType.normal;
        txn.boundParams.chainID = 31337;
        txn.boundParams.adaptContract = address(0);
        txn.boundParams.adaptParams = bytes32(0);
        txn.boundParams.commitmentCiphertext = _emptyCC();
        txn.boundParams.ownerField = bytes32(0);
        txn.boundParams.publicOutputs = new AdjudicatorSol.CommitmentPreimage[](1);
        txn.boundParams.publicOutputs[0] = _preimage(bytes32(0), address(0), 0); // zero npk: skip recording
        txn.unshieldPreimage = unshieldPreimage;

        uint256[] memory inputs = new uint256[](4);
        inputs[0] = uint256(txn.merkleRoot);
        inputs[1] = _boundParamsHash(txn.boundParams);
        inputs[2] = uint256(nullifier);
        inputs[3] = uint256(commitment);
        txn.proof = _buildProof(unshieldIc, unshieldAlpha, inputs);
    }

    function _asPoolTxBatch(AdjudicatorSol.Transaction memory txn) internal pure returns (PoolSol.Transaction[] memory batch) {
        batch = new PoolSol.Transaction[](1);
        PoolSol.CommitmentCiphertext[] memory cc = new PoolSol.CommitmentCiphertext[](txn.boundParams.commitmentCiphertext.length);
        PoolSol.CommitmentPreimage[] memory outs = new PoolSol.CommitmentPreimage[](txn.boundParams.publicOutputs.length);
        for (uint256 i = 0; i < outs.length; i++) {
            AdjudicatorSol.CommitmentPreimage memory o = txn.boundParams.publicOutputs[i];
            outs[i] = PoolSol.CommitmentPreimage({
                npk: o.npk,
                token: PoolSol.TokenData({tokenType: PoolSol.TokenType(uint8(o.token.tokenType)), tokenAddress: o.token.tokenAddress, tokenSubID: o.token.tokenSubID}),
                value: o.value
            });
        }
        batch[0] = PoolSol.Transaction({
            proof: PoolSol.SnarkProof({
                a: PoolSol.G1Point(txn.proof.a.x, txn.proof.a.y),
                b: PoolSol.G2Point(txn.proof.b.x, txn.proof.b.y),
                c: PoolSol.G1Point(txn.proof.c.x, txn.proof.c.y)
            }),
            merkleRoot: txn.merkleRoot,
            nullifiers: txn.nullifiers,
            commitments: txn.commitments,
            boundParams: PoolSol.BoundParams({
                treeNumber: txn.boundParams.treeNumber,
                minGasPrice: txn.boundParams.minGasPrice,
                unshield: PoolSol.UnshieldType(uint8(txn.boundParams.unshield)),
                chainID: txn.boundParams.chainID,
                adaptContract: txn.boundParams.adaptContract,
                adaptParams: txn.boundParams.adaptParams,
                commitmentCiphertext: cc,
                ownerField: txn.boundParams.ownerField,
                publicOutputs: outs
            }),
            unshieldPreimage: PoolSol.CommitmentPreimage({
                npk: txn.unshieldPreimage.npk,
                token: PoolSol.TokenData({
                    tokenType: PoolSol.TokenType(uint8(txn.unshieldPreimage.token.tokenType)),
                    tokenAddress: txn.unshieldPreimage.token.tokenAddress,
                    tokenSubID: txn.unshieldPreimage.token.tokenSubID
                }),
                value: txn.unshieldPreimage.value
            })
        });
    }

    function _executeUnshield(AdjudicatorSol.Transaction memory txn) internal {
        PoolSol.Transaction[] memory batch = _asPoolTxBatch(txn);
        vm.prank(alice);
        pool.transact(batch);
    }
}
