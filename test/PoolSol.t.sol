// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import {Test, Vm} from 'forge-std/Test.sol';
import {PoolSol} from '../env/armada-sol/PoolSol.sol';
import {Groth16Verifier} from '../env/armada-sol/Groth16Verifier.sol';
import {IShieldModule} from 'armada/privacy-pool/interfaces/IShieldModule.sol';

interface IMintableERC20 {
    function mint(address, uint256) external;
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
    function balanceOf(address) external view returns (uint256);
}

/// @dev End-to-end Foundry coverage of the REAL vendored Charter PoolSol.sol + Groth16Verifier.sol
/// (env/armada-sol/), linked against the real circomlib Poseidon libraries (the same
/// lib/armada-poc/lib/poseidon_bytecode.json fixture test/helpers/ArmadaNotes.sol etches for
/// Armada's own pool) -- zero PayoutHelper, zero fallback() tag dispatch.
contract PoolSolTest is Test {
    // Fixed link addresses for PoolSol.sol's OWN PoseidonT3/PoseidonT4 libraries
    // (foundry.toml's `libraries`); distinct from Armada's own privacy-pool fixture addresses so
    // a run that deploys both never collides.
    address constant POSEIDON_T3 = 0x0000000000000000000000000000000000e01503;
    address constant POSEIDON_T4 = 0x0000000000000000000000000000000000e01504;

    uint256 constant EMPTY_TREE_ROOT =
        9493149700940509817378043077993653487291699154667385859234945399563579865744;

    address feeAdmin = makeAddr('feeAdmin');
    address treasury = makeAddr('treasury');
    address integrator = address(0);

    Groth16Verifier verifier;
    PoolSol pool;
    address usdc;

    function setUp() public {
        vm.chainId(31337);
        _placePoseidon();
        verifier = new Groth16Verifier(feeAdmin);
        pool = new PoolSol(feeAdmin, treasury, address(verifier), 10, 1, 200);
        usdc = _deployUsdc();
    }

    // ---- fixtures -------------------------------------------------------------------------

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

    function _deployUsdc() private returns (address token) {
        bytes memory code = vm.getCode('MockUSDCV2.sol:MockUSDCV2');
        bytes memory initcode = abi.encodePacked(code, abi.encode('Mock USDC', 'USDC'));
        assembly {
            token := create(0, add(initcode, 0x20), mload(initcode))
        }
        require(token != address(0), 'usdc deploy failed');
    }

    /// @dev A real, properly-constructed MockUSDCV2 instance etched at a FIXED address -- never
    /// `vm.etch` the raw creation code itself (it is unlinked/unconstructed init code, not
    /// runtime code; balanceOf/transfer on it reverts).
    function _placeUsdcAt(address target) private {
        address deployed = _deployUsdc();
        vm.etch(target, deployed.code);
    }

    function _seal() internal {
        vm.prank(feeAdmin);
        verifier.seal();
    }

    function _shieldRequests(bytes32 npk, uint120 value) private view returns (PoolSol.ShieldRequest[] memory reqs) {
        reqs = new PoolSol.ShieldRequest[](1);
        reqs[0] = PoolSol.ShieldRequest({
            preimage: PoolSol.CommitmentPreimage({
                npk: npk,
                token: PoolSol.TokenData({tokenType: PoolSol.TokenType.erc20, tokenAddress: usdc, tokenSubID: 0}),
                value: value
            }),
            ciphertext: PoolSol.ShieldCiphertext({
                encryptedBundle: [bytes32(0), bytes32(0), bytes32(0)],
                shieldKey: bytes32(0)
            })
        });
    }

    /// @dev A Transaction shaped (0 nullifiers, 0 commitments, no unshield) whose checkCommon
    /// fields are all individually overridable -- the shared skeleton every checkCommon() revert
    /// test below starts from and breaks exactly one field of.
    function _emptyTransaction() private pure returns (PoolSol.Transaction memory txn) {
        txn.merkleRoot = bytes32(EMPTY_TREE_ROOT);
        txn.nullifiers = new bytes32[](0);
        txn.commitments = new bytes32[](0);
        txn.boundParams.treeNumber = 0;
        txn.boundParams.minGasPrice = 0;
        txn.boundParams.unshield = PoolSol.UnshieldType.none;
        txn.boundParams.chainID = 31337;
        txn.boundParams.adaptContract = address(0);
        txn.boundParams.adaptParams = bytes32(0);
        txn.boundParams.commitmentCiphertext = new PoolSol.CommitmentCiphertext[](0);
        txn.boundParams.ownerField = bytes32(0);
        txn.boundParams.publicOutputs = new PoolSol.CommitmentPreimage[](0);
    }

    function _batch(PoolSol.Transaction memory txn) private pure returns (PoolSol.Transaction[] memory batch) {
        batch = new PoolSol.Transaction[](1);
        batch[0] = txn;
    }

    // ---- notSealed: shield/transact/transactOwned all gate on the verifier's isSealed() -----

    function test_shield_reverts_notSealed_before_seal() public {
        vm.expectRevert(PoolSol.notSealed.selector);
        pool.shield(_shieldRequests(bytes32(uint256(1)), 1000), integrator);
    }

    function test_transact_reverts_notSealed_before_seal() public {
        vm.expectRevert(PoolSol.notSealed.selector);
        pool.transact(_batch(_emptyTransaction()));
    }

    function test_transactOwned_reverts_notSealed_before_seal() public {
        PoolSol.Transaction memory txn = _emptyTransaction();
        txn.boundParams.ownerField = bytes32(uint256(uint160(address(this))));
        vm.expectRevert(PoolSol.notSealed.selector);
        pool.transactOwned(_batch(txn));
    }

    // ---- Groth16Verifier: zero fallback, admin-gated registry, seal is one-way --------------

    function test_groth16verifier_has_zero_fallback() public {
        (bool ok, ) = address(verifier).call(hex'deadbeef');
        assertFalse(ok, 'an unrecognized selector must revert, never dispatch through a fallback');
    }

    function test_registerKey_and_seal_only_feeAdmin() public {
        Groth16Verifier.ShapedKey memory key = _toyKey(4, 3);
        vm.expectRevert(Groth16Verifier.notFeeAdmin.selector);
        verifier.registerKey(key);

        vm.expectRevert(Groth16Verifier.notFeeAdmin.selector);
        verifier.seal();
    }

    function test_isSealed_flips_false_to_true() public {
        assertFalse(verifier.isSealed());
        _seal();
        assertTrue(verifier.isSealed());
    }

    function test_registerKey_after_seal_reverts_alreadySealed() public {
        _seal();
        vm.prank(feeAdmin);
        vm.expectRevert(Groth16Verifier.alreadySealed.selector);
        verifier.registerKey(_toyKey(4, 3));
    }

    function test_registerOwnedKey_works_and_duplicate_reverts_keyAlreadySet() public {
        Groth16Verifier.ShapedKey memory key = _toyKey(1, 1);
        vm.prank(feeAdmin);
        verifier.registerOwnedKey(key);

        vm.prank(feeAdmin);
        vm.expectRevert(Groth16Verifier.keyAlreadySet.selector);
        verifier.registerOwnedKey(key);
    }

    function _toyKey(uint256 n, uint256 m) private pure returns (Groth16Verifier.ShapedKey memory key) {
        Groth16Verifier.G1Point[] memory ic = new Groth16Verifier.G1Point[](1);
        ic[0] = Groth16Verifier.G1Point(15, 16);
        key.nullifiers = n;
        key.commitments = m;
        key.key = Groth16Verifier.VerifyingKey({
            artifactsIPFSHash: 'toy',
            alpha1: Groth16Verifier.G1Point(1, 2),
            beta2: Groth16Verifier.G2Point([uint256(3), 4], [uint256(5), 6]),
            gamma2: Groth16Verifier.G2Point([uint256(7), 8], [uint256(9), 10]),
            delta2: Groth16Verifier.G2Point([uint256(11), 12], [uint256(13), 14]),
            ic: ic
        });
    }

    // ---- shield: real ERC-20 transfer, real Poseidon commitment, real Shield event ----------

    function test_shield_transfers_erc20_updates_root_and_preimage_emits_Shield_event() public {
        _seal();
        bytes32 npk = bytes32(uint256(0x1111));
        uint120 shieldValue = 100_000;
        IMintableERC20(usdc).mint(address(this), shieldValue);
        IMintableERC20(usdc).approve(address(pool), shieldValue);

        bytes32 rootBefore = pool.merkleRoot();

        vm.recordLogs();
        pool.shield(_shieldRequests(npk, shieldValue), integrator);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(IMintableERC20(usdc).balanceOf(address(pool)), shieldValue, 'full amount moves into the pool');
        assertTrue(pool.merkleRoot() != rootBefore, 'merkleRoot must advance off the empty-tree root');

        uint120 baseValue = shieldValue - (shieldValue * 1) / 200; // feeNum=1, feeDen=200
        bytes32 commitment = PoseidonT4(POSEIDON_T4).poseidon(
            [npk, bytes32(uint256(uint160(usdc))), bytes32(uint256(baseValue))]
        );
        PoolSol.CommitmentPreimage memory stored = pool.preimageOf(commitment);
        assertEq(stored.npk, npk);
        assertEq(stored.token.tokenAddress, usdc);
        assertEq(stored.value, baseValue);

        bool sawShield;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(pool) && logs[i].topics[0] == IShieldModule.Shield.selector) {
                sawShield = true;
            }
        }
        assertTrue(sawShield, 'PoolSol must emit a real Shield(...) event matching IShieldModule.Shield topic0');
    }

    function test_shield_rejects_zero_value() public {
        _seal();
        vm.expectRevert(PoolSol.zeroShieldAmount.selector);
        pool.shield(_shieldRequests(bytes32(uint256(0x1111)), 0), integrator);
    }

    // ---- transact/transactOwned: checkCommon and the owner precheck, no proof needed -------
    // (every one of these reverts strictly before verifyPlain()/verifyOwned() is ever reached)

    function test_transact_reverts_unknownRoot() public {
        _seal();
        PoolSol.Transaction memory txn = _emptyTransaction();
        txn.merkleRoot = bytes32(uint256(0xBAD));
        vm.expectRevert(PoolSol.unknownRoot.selector);
        pool.transact(_batch(txn));
    }

    function test_transact_reverts_wrongAdaptContract() public {
        _seal();
        PoolSol.Transaction memory txn = _emptyTransaction();
        txn.boundParams.adaptContract = makeAddr('notTheSender');
        vm.expectRevert(PoolSol.wrongAdaptContract.selector);
        pool.transact(_batch(txn));
    }

    function test_transact_reverts_wrongChainId() public {
        _seal();
        PoolSol.Transaction memory txn = _emptyTransaction();
        txn.boundParams.chainID = 1;
        vm.expectRevert(PoolSol.wrongChainId.selector);
        pool.transact(_batch(txn));
    }

    function test_transact_reverts_gasPriceTooLow() public {
        _seal();
        PoolSol.Transaction memory txn = _emptyTransaction();
        txn.boundParams.minGasPrice = 1; // tx.gasprice is 0 in a forge test unless set higher
        vm.expectRevert(PoolSol.gasPriceTooLow.selector);
        pool.transact(_batch(txn));
    }

    function test_transact_reverts_ownerMismatch_when_ownerField_nonzero() public {
        _seal();
        PoolSol.Transaction memory txn = _emptyTransaction();
        txn.boundParams.ownerField = bytes32(uint256(1));
        vm.expectRevert(PoolSol.ownerMismatch.selector);
        pool.transact(_batch(txn));
    }

    function test_transactOwned_reverts_ownerMismatch_when_sender_differs() public {
        _seal();
        PoolSol.Transaction memory txn = _emptyTransaction();
        txn.boundParams.ownerField = bytes32(uint256(uint160(makeAddr('notTheSender'))));
        vm.expectRevert(PoolSol.ownerMismatch.selector);
        pool.transactOwned(_batch(txn));
    }

    // ---- Groth16Verifier wired to a REAL armada-circuits verifying key (Ruling 6: zero
    // degenerate `gamma2 == delta2` keys, zero toy `py_ecc` circuit instances) ----------------
    //
    // `build/1x1/vkey.json` from armada-circuits' real `N+M+3` IC Transact circuit build
    // (armada-circuits @ w1-circuits-owned-shapes, shape (nullifiers=1, commitments=1), SHA-256
    // 4f4aa7d63b8339ad2aa11cf1b25617711b4244eb317244e49cee7e1e1904dc83), registered verbatim
    // (G2 coordinates swapped the same way `armada_sol.py`'s own `_vk_value`/`g2()` swaps them
    // for the on-chain `Groth16Verifier.G2Point` convention). `gamma2 != delta2` here -- a real,
    // independent trusted setup, not a universal forgery -- so the real BN254 `ecPairing`
    // precompile genuinely rejects a garbage proof rather than being made to pass by
    // construction; a positive (valid-witness) proof needs the real armada-circuits/armada-sdk
    // snarkjs proving pipeline (out of this Foundry suite's reach -- see armada-sdk's own
    // `TransactOwned`/`PreimageRecorded` real-proof scan -- and, per Ruling 6, Foundry tests are
    // never the acceptance bar for that anyway; the live PoS fixturenet is).
    function _registerRealArmadaCircuitsKey() private {
        Groth16Verifier.G1Point[] memory ic = new Groth16Verifier.G1Point[](5);
        ic[0] = Groth16Verifier.G1Point(
            37197171166106866948828726588797651013664300069506381153283875735106867298,
            4403962388815349925178363158117795428313294827614067523944370559341265903426
        );
        ic[1] = Groth16Verifier.G1Point(
            13295890625939183666793295904285235859223698362811022655353806461827694949439,
            6162736896488055087124528302559276964268495782140107517009274130136519387560
        );
        ic[2] = Groth16Verifier.G1Point(
            6406715280984835565814925451198861154356954646582690946194795592459285739456,
            20883181394913314742003866653256202494630458591214029748871192859161699481102
        );
        ic[3] = Groth16Verifier.G1Point(
            20748965595974650703927318630383767847797501868552738327761344922085967418863,
            5409307202826687451281293544470136625378272396133907118568290467741966942041
        );
        ic[4] = Groth16Verifier.G1Point(
            18190557292270990342290977004627802280210993374332006735425980664096636582308,
            20662460442591484012779001763244157960092054103113178015985529623637048997828
        );
        Groth16Verifier.ShapedKey memory key;
        key.nullifiers = 1;
        key.commitments = 1;
        key.key = Groth16Verifier.VerifyingKey({
            artifactsIPFSHash: 'armada-circuits build/1x1/vkey.json (sha256 4f4aa7d6..4dc83)',
            alpha1: Groth16Verifier.G1Point(
                11357309683278202803660970826327650721605134033989727299648968659861929878652,
                5753238577827399460871008842131524387616244741672285314196075452352148099985
            ),
            beta2: Groth16Verifier.G2Point(
                [
                    20816444400166484742003168590167905009463267508785559165241907691691220372339,
                    10809769389386699437815765446437286469899259531299457244445140478626913097152
                ],
                [
                    20076582372453123798790839284194497892233630679152685707717854749247100168802,
                    9314432597434038726040540525876752759127178815846460824637978091339747642483
                ]
            ),
            gamma2: Groth16Verifier.G2Point(
                [
                    11559732032986387107991004021392285783925812861821192530917403151452391805634,
                    10857046999023057135944570762232829481370756359578518086990519993285655852781
                ],
                [
                    4082367875863433681332203403145435568316851327593401208105741076214120093531,
                    8495653923123431417604973247489272438418190587263600148770280649306958101930
                ]
            ),
            delta2: Groth16Verifier.G2Point(
                [
                    15124692120518082011123905354863418894935627888553226425593830826530159129499,
                    6149823358370084848492323928049356551347776410979512244888658721340678321893
                ],
                [
                    3026591742623387202387702962108894038061599408431117427052559350559574527473,
                    17066499836179127179063341130301581131238628309782274791052414462234938301291
                ]
            ),
            ic: ic
        });
        vm.prank(feeAdmin);
        verifier.registerKey(key);
    }

    function _realKeyShapedTransaction(PoolSol.SnarkProof memory proof) private pure returns (PoolSol.Transaction memory txn) {
        txn.proof = proof;
        txn.merkleRoot = bytes32(EMPTY_TREE_ROOT);
        txn.nullifiers = new bytes32[](1);
        txn.nullifiers[0] = keccak256('pool-sol-real-key-nullifier');
        txn.commitments = new bytes32[](1);
        txn.commitments[0] = keccak256('pool-sol-real-key-commitment');
        txn.boundParams.treeNumber = 0;
        txn.boundParams.minGasPrice = 0;
        txn.boundParams.unshield = PoolSol.UnshieldType.none;
        txn.boundParams.chainID = 31337;
        txn.boundParams.adaptContract = address(0);
        txn.boundParams.adaptParams = bytes32(0);
        txn.boundParams.commitmentCiphertext = new PoolSol.CommitmentCiphertext[](1);
        txn.boundParams.ownerField = bytes32(0);
        txn.boundParams.publicOutputs = new PoolSol.CommitmentPreimage[](0);
    }

    function test_realArmadaCircuitsKey_registersAndSeals() public {
        _registerRealArmadaCircuitsKey();
        _seal();
        assertTrue(verifier.isSealed());
    }

    function test_realArmadaCircuitsKey_rejectsGarbageProof() public {
        _registerRealArmadaCircuitsKey();
        _seal();

        // A well-formed (on-curve) G1/G2 combination -- the real G1/G2 generators -- that does
        // NOT satisfy this real, non-degenerate verifying key's pairing equation for ANY input:
        // the real `ecPairing` precompile must genuinely reject it, not a stubbed `return true`.
        PoolSol.SnarkProof memory garbage = PoolSol.SnarkProof({
            a: PoolSol.G1Point(1, 2),
            b: PoolSol.G2Point(
                [
                    10857046999023057135944570762232829481370756359578518086990519993285655852781,
                    11559732032986387107991004021392285783925812861821192530917403151452391805634
                ],
                [
                    8495653923123431417604973247489272438418190587263600148770280649306958101930,
                    4082367875863433681332203403145435568316851327593401208105741076214120093531
                ]
            ),
            c: PoolSol.G1Point(1, 2)
        });
        vm.expectRevert(PoolSol.proofRejected.selector);
        pool.transact(_batch(_realKeyShapedTransaction(garbage)));
    }
}

interface PoseidonT4 {
    function poseidon(bytes32[3] memory input) external pure returns (bytes32);
}
