// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import {Test, Vm} from 'forge-std/Test.sol';
import {HubCustodianSol} from 'env/armada-sol/HubCustodianSol.sol';

/**
 * @notice Integration test for the REAL Charter-emitted, Blanc-verified HubCustodianSol
 * (env/armada-sol/HubCustodianSol.sol, armada-laconic-mono @ 41e48d1fc1 --
 * env/armada-sol/hub-custodian-sol-provenance.json), linked against the real
 * src/FROSTExternal.sol -- never the stub `FROST` library this file defines for its own
 * standalone compilation (see foundry.toml's `libraries` pin and `setUp`'s `deployCodeTo`).
 * @dev This file is pinned to solc EXACTLY 0.8.31 by its own `import` of HubCustodianSol.sol
 * (whose own `pragma solidity 0.8.31;` is exact, not a floor): it cannot share a compilation
 * unit with frost-secp256k1-evm (floor ^0.8.37), so FROST signatures are produced by a separate
 * contract (test/helpers/FrostOffchainSigner.sol) reached only through `deployCode` and a plain
 * interface -- never a Solidity import of that library.
 */
interface IFrostOffchainSigner {
    function sign(uint256 scalar, bytes32 messageHash) external returns (uint256 rx, uint256 ry, uint256 z);
}

contract Target {
    uint256 public calls;
    uint256 public received;

    function hit() external payable {
        calls++;
        received += msg.value;
    }

    function fail() external pure {
        revert('target failed');
    }
}

contract HubCustodianSolTest is Test {
    /// @dev Must match foundry.toml's `libraries` pin for `env/armada-sol/HubCustodianSol.sol:FROST`.
    address internal constant FROST_LIB = 0x0000000000000000000000000000000000f2057E;
    bytes4 internal constant EIP1271_MAGIC_VALID = 0x1626ba7e;
    bytes4 internal constant EIP1271_MAGIC_INVALID = 0xffffffff;

    uint256 internal constant GROUP_A_SCALAR = uint256(keccak256('HubCustodianSol group A'));
    uint256 internal constant GROUP_B_SCALAR = uint256(keccak256('HubCustodianSol group B (wrong signer)'));
    uint256 internal constant GROUP_C_SCALAR = uint256(keccak256('HubCustodianSol group C (rotated)'));

    IFrostOffchainSigner internal signer;
    HubCustodianSol internal custodian;
    Target internal target;
    uint256 internal groupAX;
    uint256 internal groupAY;

    function setUp() public {
        // The real FROSTExternal (src/FROSTExternal.sol), etched at HubCustodianSol.sol's own
        // pinned link address -- never the revert-stub `library FROST` HubCustodianSol.sol
        // defines for standalone compilation (see that file's own comment on why the address is
        // baked in at compile time, not patched after).
        deployCodeTo('FROSTExternal.sol:FROST', FROST_LIB);
        signer = IFrostOffchainSigner(deployCode('FrostOffchainSigner.sol:FrostOffchainSigner'));

        Vm.Wallet memory wallet = vm.createWallet(GROUP_A_SCALAR);
        groupAX = wallet.publicKeyX;
        groupAY = wallet.publicKeyY;
        custodian = new HubCustodianSol(groupAX, groupAY);
        target = new Target();
    }

    function test_constructor_rejectsInvalidGroupKeyAndAcceptsValid() public {
        vm.expectRevert(HubCustodianSol.invalidGroupKey.selector);
        new HubCustodianSol(0, 0);

        vm.expectEmit(false, false, false, true);
        emit HubCustodianSol.GroupKeyRotated(groupAX, groupAY);
        HubCustodianSol fresh = new HubCustodianSol(groupAX, groupAY);
        assertEq(fresh.groupKeyX(), groupAX);
        assertEq(fresh.groupKeyY(), groupAY);
    }

    function test_viewGetters_matchExpectedValues() public view {
        assertEq(custodian.groupKeyX(), groupAX);
        assertEq(custodian.groupKeyY(), groupAY);
        assertEq(custodian.nonce(), 0);
        assertEq(
            custodian.OPERATION_TYPEHASH(),
            bytes32(0x67d6fea9aa6e08ef21a16c07fc62d9091a7edfc87040bbe188db4c4828683e3f)
        );
    }

    function test_operationHash_matchesExpectedEncoding() public view {
        bytes memory data = abi.encodeCall(Target.hit, ());
        bytes32 expected = keccak256(
            abi.encode(
                custodian.OPERATION_TYPEHASH(),
                block.chainid,
                address(custodian),
                uint256(0),
                address(target),
                uint256(1 ether),
                keccak256(data)
            )
        );
        assertEq(custodian.operationHash(0, address(target), 1 ether, data), expected);
    }

    function test_execute_forwardsEthCallsTargetAndIncrementsNonce() public {
        vm.deal(address(custodian), 1 ether);
        bytes memory data = abi.encodeCall(Target.hit, ());
        HubCustodianSol.GroupSignature memory sig = _sign(GROUP_A_SCALAR, 0, address(target), 1 ether, data);

        vm.expectEmit(true, true, false, true, address(custodian));
        emit HubCustodianSol.Executed(0, address(target), 1 ether, data);
        custodian.execute(address(target), 1 ether, data, sig);

        assertEq(target.calls(), 1);
        assertEq(target.received(), 1 ether);
        assertEq(address(target).balance, 1 ether);
        assertEq(custodian.nonce(), 1);
    }

    function test_execute_rejectsReplayedSignature() public {
        bytes memory data = abi.encodeCall(Target.hit, ());
        HubCustodianSol.GroupSignature memory sig = _sign(GROUP_A_SCALAR, 0, address(target), 0, data);
        custodian.execute(address(target), 0, data, sig);

        vm.expectRevert(HubCustodianSol.invalidGroupSignature.selector);
        custodian.execute(address(target), 0, data, sig);
    }

    function test_execute_rejectsWrongHash() public {
        bytes memory hitData = abi.encodeCall(Target.hit, ());
        bytes memory failData = abi.encodeCall(Target.fail, ());
        // Signed over fail()'s operation hash, submitted for hit() instead: the digests differ.
        HubCustodianSol.GroupSignature memory sig = _sign(GROUP_A_SCALAR, 0, address(target), 0, failData);

        vm.expectRevert(HubCustodianSol.invalidGroupSignature.selector);
        custodian.execute(address(target), 0, hitData, sig);
    }

    function test_execute_rejectsTamperedZ() public {
        bytes memory data = abi.encodeCall(Target.hit, ());
        HubCustodianSol.GroupSignature memory sig = _sign(GROUP_A_SCALAR, 0, address(target), 0, data);
        sig.z += 1;

        vm.expectRevert(HubCustodianSol.invalidGroupSignature.selector);
        custodian.execute(address(target), 0, data, sig);
    }

    function test_execute_rejectsSingleSignerWrongKeySignature() public {
        bytes memory data = abi.encodeCall(Target.hit, ());
        HubCustodianSol.GroupSignature memory sig = _sign(GROUP_B_SCALAR, 0, address(target), 0, data);

        vm.expectRevert(HubCustodianSol.invalidGroupSignature.selector);
        custodian.execute(address(target), 0, data, sig);
    }

    function test_rotateGroupKey_directCallRevertsOnlySelf() public {
        vm.expectRevert(HubCustodianSol.onlySelf.selector);
        custodian.rotateGroupKey(1, 2);
    }

    function test_rotateGroupKey_viaExecute_retiresOldKey() public {
        Vm.Wallet memory walletC = vm.createWallet(GROUP_C_SCALAR);
        bytes memory rotateData =
            abi.encodeCall(HubCustodianSol.rotateGroupKey, (walletC.publicKeyX, walletC.publicKeyY));
        HubCustodianSol.GroupSignature memory sig = _sign(GROUP_A_SCALAR, 0, address(custodian), 0, rotateData);

        vm.expectEmit(false, false, false, true, address(custodian));
        emit HubCustodianSol.GroupKeyRotated(walletC.publicKeyX, walletC.publicKeyY);
        custodian.execute(address(custodian), 0, rotateData, sig);

        assertEq(custodian.groupKeyX(), walletC.publicKeyX);
        assertEq(custodian.groupKeyY(), walletC.publicKeyY);
        assertEq(custodian.nonce(), 1);

        bytes memory data = abi.encodeCall(Target.hit, ());
        HubCustodianSol.GroupSignature memory staleSig = _sign(GROUP_A_SCALAR, 1, address(target), 0, data);
        vm.expectRevert(HubCustodianSol.invalidGroupSignature.selector);
        custodian.execute(address(target), 0, data, staleSig);

        _execute(GROUP_C_SCALAR, address(target), 0, data);
        assertEq(target.calls(), 1);
        assertEq(custodian.nonce(), 2);
    }

    function test_isValidSignature_validFrostSignatureReturnsMagicValue() public {
        bytes32 digest = keccak256('HubCustodianSol EIP-1271 state');
        (uint256 rx, uint256 ry, uint256 z) = signer.sign(GROUP_A_SCALAR, digest);
        bytes memory encoded = abi.encode(HubCustodianSol.GroupSignature(rx, ry, z));
        assertEq(encoded.length, 96);
        assertEq(custodian.isValidSignature(digest, encoded), EIP1271_MAGIC_VALID);
    }

    function test_isValidSignature_invalid96ByteSignatureReturnsFailureMagicValue() public {
        bytes32 digest = keccak256('HubCustodianSol EIP-1271 state');
        (uint256 rx, uint256 ry, uint256 z) = signer.sign(GROUP_B_SCALAR, digest);
        bytes memory encoded = abi.encode(HubCustodianSol.GroupSignature(rx, ry, z));
        assertEq(custodian.isValidSignature(digest, encoded), EIP1271_MAGIC_INVALID);
    }

    function test_isValidSignature_malformed65ByteSignatureReturnsFailureMagicValueWithoutReverting()
        public
        view
    {
        bytes32 digest = keccak256('HubCustodianSol EIP-1271 state');
        bytes memory malformed = new bytes(65);
        assertEq(custodian.isValidSignature(digest, malformed), EIP1271_MAGIC_INVALID);
    }

    /// @dev The fixture is a real 2-of-3 FROST threshold signature from the frost-secp256k1-evm
    /// Rust crate (tools/frost-fixture; the same fixture test/HubCustodian.t.sol's
    /// test_execute_acceptsThresholdSignatureFromFrostCrate verifies against HubCustodian.sol
    /// itself -- HubCustodianSol.sol's OPERATION_TYPEHASH is the identical constant, so the same
    /// operation hash and signature verify here too).
    function test_execute_acceptsRealTwoOfThreeThresholdSignatureFromFrostCrate() public {
        string memory json = vm.readFile('test/fixtures/frost-2of3.json');
        address at = vm.parseJsonAddress(json, '.custodian');
        address targetAt = vm.parseJsonAddress(json, '.target');
        deployCodeTo(
            'env/armada-sol/HubCustodianSol.sol:HubCustodianSol',
            abi.encode(vm.parseJsonUint(json, '.groupKeyX'), vm.parseJsonUint(json, '.groupKeyY')),
            at
        );
        deployCodeTo('test/HubCustodianSol.t.sol:Target', targetAt);
        HubCustodianSol thresholdCustodian = HubCustodianSol(payable(at));
        bytes memory data = abi.encodeCall(Target.hit, ());
        assertEq(
            thresholdCustodian.operationHash(0, targetAt, 0, data),
            vm.parseJsonBytes32(json, '.operationHash'),
            'operation hash matches the Rust encoding'
        );

        thresholdCustodian.execute(
            targetAt,
            0,
            data,
            HubCustodianSol.GroupSignature(
                vm.parseJsonUint(json, '.commitmentX'),
                vm.parseJsonUint(json, '.commitmentY'),
                vm.parseJsonUint(json, '.z')
            )
        );
        assertEq(Target(targetAt).calls(), 1);
    }

    function _execute(uint256 scalar, address to, uint256 value, bytes memory data) internal {
        custodian.execute(to, value, data, _sign(scalar, custodian.nonce(), to, value, data));
    }

    function _sign(uint256 scalar, uint256 nonce_, address to, uint256 value, bytes memory data)
        internal
        returns (HubCustodianSol.GroupSignature memory)
    {
        bytes32 h = custodian.operationHash(nonce_, to, value, data);
        (uint256 rx, uint256 ry, uint256 z) = signer.sign(scalar, h);
        return HubCustodianSol.GroupSignature(rx, ry, z);
    }
}
