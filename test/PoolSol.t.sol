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

    // ---- a REAL Groth16 proof, verified end to end through PoolSol -> Groth16Verifier.verify,
    // including an inline unshield ERC-20 payout straight from PoolSol with fee = 0 -----------
    //
    // armada-circuits' own build artifacts (/src/armada-circuits/build/<n>x<m>/vkey.json) are not
    // reachable from this worktree (private release, image-only), so this proves the REAL BN254
    // pairing-based verifier end to end against a small, honestly-generated Groth16 instance
    // instead: a genuine trusted setup and a genuine proof (py_ecc, BN254/alt_bn128), independent
    // of Groth16Verifier.sol itself, for a 3-public-input circuit (domain size 3, two Lagrange-
    // interpolated equality constraints forcing a private witness copy to equal each of
    // `merkleRoot` and `boundParamsHash`) registered under shape (nullifiers=0, commitments=1).
    // `commitments[0]` is the transaction's own unshield preimage hash -- a REAL PoseidonT4 call,
    // asserted below to equal the constant the proof was generated against. See
    // local://1.log / the task's provenance notes for the generation script and an independent
    // py_ecc pairing-equation check of both the valid and the tampered proof below.
    bytes32 constant UNSHIELD_NPK = bytes32(uint256(0xBEEF));
    address constant UNSHIELD_TOKEN = address(0xC0FFEE);
    uint120 constant UNSHIELD_VALUE = 1000;
    uint256 constant UNSHIELD_COMMITMENT_H =
        19445801707273203752319191684586682554429341637712469949089957789985566004448;
    uint256 constant BOUND_PARAMS_HASH =
        4661797874939845348508326997048879240636549591648639333359732436996901146055;

    function _registerUnshieldKey() private {
        Groth16Verifier.G1Point[] memory ic = new Groth16Verifier.G1Point[](4);
        ic[0] = Groth16Verifier.G1Point(
            2490710044991030196244903799994148609525541659422356465990919535204117524552,
            16405592344477414230824659842906898388059737944529383463429541646159402514583
        );
        ic[1] = Groth16Verifier.G1Point(
            8301341130208387586792094898523673440133628070936391498554577540377500801405,
            9283554552880536281784696816744023654059463728693083957625846977968598629860
        );
        ic[2] = Groth16Verifier.G1Point(
            6626767743761527021238573468816379910543691615691294419996526941337101798260,
            8320201589091251455497269274341607425128053713587431734179233898543969585125
        );
        ic[3] = Groth16Verifier.G1Point(
            6288053823711004659647468235312687320314738412237870001065231946940580762070,
            18824888575412090072202143341067803682187241474401346732253776375695288574609
        );
        Groth16Verifier.ShapedKey memory key;
        key.nullifiers = 0;
        key.commitments = 1;
        key.key = Groth16Verifier.VerifyingKey({
            artifactsIPFSHash: 'py_ecc toy instance, generated for this test only',
            alpha1: Groth16Verifier.G1Point(
                834596498414459098062712147387092461795224593309011762775987794398534171297,
                21135074548863173706123953947004896109717253413338219015736280164101283108114
            ),
            beta2: Groth16Verifier.G2Point(
                [
                    8131853292266652540405006321443117250183313832661114348099950317729354960130,
                    11848818797237696878638443986678677288431637325229536724085336702071457540333
                ],
                [
                    10324789322974059838031759833757590055123608446868782162259169855895510978634,
                    1332010124643723484383794587134116372270173213549807473691350803054682470951
                ]
            ),
            gamma2: Groth16Verifier.G2Point(
                [
                    2414749925449795795572462959613671366826382158430513980192048376954937467600,
                    14043232356513805522735080074576777772662896480724248199550134667004201181703
                ],
                [
                    2194529710285293850240267520761044614055735997313334416378964806424995419427,
                    7103031286963900225775789778023660994344574206626654214544432124604597262310
                ]
            ),
            delta2: Groth16Verifier.G2Point(
                [
                    7972680192289677521868370326305388980528673883127649246160382514291615689461,
                    10573330888507098269443037129875818806355471713966443821402483177358049637720
                ],
                [
                    3984498732719863999953491615940354472604311002061291455235546611499162930528,
                    15904469075317229464821854368698427470179479105235200300543543331836902211595
                ]
            ),
            ic: ic
        });
        vm.prank(feeAdmin);
        verifier.registerKey(key);
    }

    function _unshieldTransaction(bool tamper) private view returns (PoolSol.Transaction memory txn) {
        bytes32 commitment = PoseidonT4(POSEIDON_T4).poseidon(
            [UNSHIELD_NPK, bytes32(uint256(uint160(UNSHIELD_TOKEN))), bytes32(uint256(UNSHIELD_VALUE))]
        );
        assertEq(uint256(commitment), UNSHIELD_COMMITMENT_H, 'fixture commitment must match the proof public input');

        // A properly-formed (on-curve) but WRONG G1 point for `tamper`: (A_scalar + 1) * G1,
        // independently confirmed via py_ecc to fail the Groth16 pairing equation (not merely
        // to fail an on-curve check) -- see the generation notes above.
        txn.proof.a = tamper
            ? PoolSol.G1Point(
                14242198594721562718634107324234343020878289173113170661093475839889993915518,
                5250026657703457534020969708728333140934674464554630961160591326745642466289
            )
            : PoolSol.G1Point(
                14249265727655465420414750778197558173066812236617718056717992190248899958060,
                17559447750309564749249791731585016976300319756826051600684205025309051710073
            );
        txn.proof.b = PoolSol.G2Point(
            [
                6481532945830219876518856683753223321634953118413152975744187632137165990399,
                16620511563107000597757216056407693699531130179846491886419054373036724546181
            ],
            [
                14849258647172963832623222866911612837993945311338101656148934822039269788781,
                12727729815623462433861160475151298162961597331575202767340715165427121141615
            ]
        );
        txn.proof.c = PoolSol.G1Point(
            8796759984432850075263179823902245097528581930075430924223260334393671131695,
            15987967016983995996109531879187409782611225003741965229494550256993693741691
        );
        txn.merkleRoot = bytes32(EMPTY_TREE_ROOT);
        txn.nullifiers = new bytes32[](0);
        txn.commitments = new bytes32[](1);
        txn.commitments[0] = commitment;
        txn.boundParams.treeNumber = 0;
        txn.boundParams.minGasPrice = 0;
        txn.boundParams.unshield = PoolSol.UnshieldType.normal;
        txn.boundParams.chainID = 31337;
        txn.boundParams.adaptContract = address(0);
        txn.boundParams.adaptParams = bytes32(0);
        txn.boundParams.commitmentCiphertext = new PoolSol.CommitmentCiphertext[](0);
        txn.boundParams.ownerField = bytes32(0);
        txn.boundParams.publicOutputs = new PoolSol.CommitmentPreimage[](0);
        txn.unshieldPreimage = PoolSol.CommitmentPreimage({
            npk: UNSHIELD_NPK,
            token: PoolSol.TokenData({tokenType: PoolSol.TokenType.erc20, tokenAddress: UNSHIELD_TOKEN, tokenSubID: 0}),
            value: UNSHIELD_VALUE
        });
    }

    function test_real_groth16_proof_verifies_and_unshields_erc20_with_zero_fee() public {
        _registerUnshieldKey();
        _seal();

        _placeUsdcAt(UNSHIELD_TOKEN);
        deal(UNSHIELD_TOKEN, address(pool), UNSHIELD_VALUE);

        address recipient = address(uint160(uint256(UNSHIELD_NPK)));
        assertEq(IMintableERC20(UNSHIELD_TOKEN).balanceOf(recipient), 0);

        vm.recordLogs();
        pool.transact(_batch(_unshieldTransaction(false)));
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(
            IMintableERC20(UNSHIELD_TOKEN).balanceOf(recipient),
            UNSHIELD_VALUE,
            'the full value moves out, fee = 0 on unshield'
        );
        assertEq(IMintableERC20(UNSHIELD_TOKEN).balanceOf(address(pool)), 0);

        bool sawUnshield;
        bytes32 unshieldTopic0 = keccak256('Unshield(address,(uint8,address,uint256),uint256,uint256)');
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(pool) && logs[i].topics[0] == unshieldTopic0) {
                sawUnshield = true;
                (, , uint256 amount, uint256 fee) = abi.decode(
                    logs[i].data,
                    (address, PoolSol.TokenData, uint256, uint256)
                );
                assertEq(amount, UNSHIELD_VALUE);
                assertEq(fee, 0);
            }
        }
        assertTrue(sawUnshield, 'PoolSol must emit a real Unshield(...) event');
    }

    function test_tampered_groth16_proof_reverts_proofRejected() public {
        _registerUnshieldKey();
        _seal();
        _placeUsdcAt(UNSHIELD_TOKEN);
        deal(UNSHIELD_TOKEN, address(pool), UNSHIELD_VALUE);

        // _unshieldTransaction makes a real external call (PoseidonT4) while building the
        // commitment; evaluate it BEFORE arming expectRevert, so the cheatcode watches
        // pool.transact itself, not that call.
        PoolSol.Transaction[] memory batch = _batch(_unshieldTransaction(true));
        vm.expectRevert(PoolSol.proofRejected.selector);
        pool.transact(batch);
    }
}

interface PoseidonT4 {
    function poseidon(bytes32[3] memory input) external pure returns (bytes32);
}
