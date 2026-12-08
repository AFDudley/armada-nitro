// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.31;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

library FROST {
    function verifySignature(uint256 pkX, uint256 pkY, uint256 rx, uint256 ry, uint256 z, bytes32 digest) public view returns (bool) {
        (pkX);
        (pkY);
        (rx);
        (ry);
        (z);
        (digest);
        block.timestamp;
        revert("FROST: library not linked");
    }
    function isValidPublicKey(uint256 x, uint256 y) public pure returns (bool) {
        (x);
        (y);
        revert("FROST: library not linked");
    }
}

contract HubCustodianSol {
    error invalidGroupKey();
    error invalidGroupSignature();
    error onlySelf();
    error callFailed();
    error arithmetic();
    event Executed(uint256 indexed nonce, address indexed target, uint256 value, bytes data);
    event GroupKeyRotated(uint256 groupKeyX, uint256 groupKeyY);
    struct GroupSignature {
        uint256 commitmentX;
        uint256 commitmentY;
        uint256 z;
    }
    bytes32 public constant OPERATION_TYPEHASH = 0x67d6fea9aa6e08ef21a16c07fc62d9091a7edfc87040bbe188db4c4828683e3f;
    bytes4 internal constant EIP1271_MAGIC_VALID = bytes4(0x1626ba7e);
    bytes4 internal constant EIP1271_MAGIC_INVALID = bytes4(0xffffffff);
    uint256 internal _groupKeyX;
    uint256 internal _groupKeyY;
    uint256 internal _nonce;

    constructor(uint256 groupKeyX_, uint256 groupKeyY_) {
        setGroupKey(groupKeyX_, groupKeyY_);
    }
    receive() external payable {}

    function setGroupKey(uint256 x, uint256 y) internal {
        bool valid = FROST.isValidPublicKey(x, y);
        if (!(valid)) revert invalidGroupKey();
        _groupKeyX = x;
        _groupKeyY = y;
        emit GroupKeyRotated(x, y);
    }

    function computeOperationHash(uint256 nonce_, address target, uint256 value, bytes memory data) internal view returns (bytes32) {
        uint256 cid = block.chainid;
        address me = address(this);
        bytes32 dataHash = keccak256(data);
        bytes32 h = keccak256(abi.encode(OPERATION_TYPEHASH, cid, me, nonce_, target, value, dataHash));
        return h;
    }

    function groupKeyX() external view returns (uint256) {
        uint256 x = _groupKeyX;
        return x;
    }

    function groupKeyY() external view returns (uint256) {
        uint256 y = _groupKeyY;
        return y;
    }

    function nonce() external view returns (uint256) {
        uint256 n = _nonce;
        return n;
    }

    function operationHash(uint256 nonce_, address target, uint256 value, bytes memory data) external view returns (bytes32) {
        bytes32 h = computeOperationHash(nonce_, target, value, data);
        return h;
    }

    function execute(address target, uint256 value, bytes memory data, GroupSignature memory signature) external payable returns (bytes memory) {
        uint256 current = _nonce;
        bytes32 h = computeOperationHash(current, target, value, data);
        uint256 gx = _groupKeyX;
        uint256 gy = _groupKeyY;
        bool valid = FROST.verifySignature(gx, gy, signature.commitmentX, signature.commitmentY, signature.z, h);
        if (!(valid)) revert invalidGroupSignature();
        uint256 next = 0;
        unchecked { next = (current + 1); }
        if (!((next >= current))) revert arithmetic();
        _nonce = next;
        (bool resultOk, bytes memory result) = target.call{value: value}(data);
        if (!resultOk) revert callFailed();
        emit Executed(current, target, value, data);
        return result;
    }

    function rotateGroupKey(uint256 groupKeyX_, uint256 groupKeyY_) external {
        address sender = msg.sender;
        address me = address(this);
        if (!((sender == me))) revert onlySelf();
        setGroupKey(groupKeyX_, groupKeyY_);
    }

    function isValidSignature(bytes32 hash, bytes memory signature) external view returns (bytes4) {
        if ((signature.length != 96)) {
            return EIP1271_MAGIC_INVALID;
        } else {
            GroupSignature memory sig = abi.decode(signature, (GroupSignature));
            uint256 gx = _groupKeyX;
            uint256 gy = _groupKeyY;
            bool valid = FROST.verifySignature(gx, gy, sig.commitmentX, sig.commitmentY, sig.z, hash);
            bytes4 m = (valid ? EIP1271_MAGIC_VALID : EIP1271_MAGIC_INVALID);
            return m;
        }
    }
}
