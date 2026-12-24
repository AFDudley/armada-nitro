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

contract SlashingArbiterSol {
    error invalidPartyKey();
    error invalidRootChain();
    error alreadySlashed();
    error differentPrevRoot();
    error identicalRoots();
    error invalidSignatureA();
    error invalidSignatureB();
    event EquivocationProven(bytes32 indexed prevRoot, bytes32 indexed rootA, bytes32 indexed rootB, address challenger);
    struct RootPayload {
        bytes32 prevRoot;
        bytes32 newRoot;
        uint256 height;
        bytes32 batchCommitment;
        bytes32 eventsRoot;
        bytes32 chainConfigHash;
        BlobRef[] blobRefs;
    }
    struct BlobRef {
        bytes32 versionedHash;
        uint256 offset;
        uint256 length;
    }
    struct GroupSignature {
        uint256 commitmentX;
        uint256 commitmentY;
        uint256 z;
    }
    bytes32 public constant ROOT_TYPEHASH = 0xd3a3d2cf10ac2db8a04a31d6cfd1dff30015dfa1511da2fb3b60b4d39651d591;
    bytes4 internal constant EIP1271_MAGIC_VALID = bytes4(0x1626ba7e);
    bytes4 internal constant EIP1271_MAGIC_INVALID = bytes4(0xffffffff);
    uint256 internal _partyKeyX;
    uint256 internal _partyKeyY;
    bool internal _slashed;
    bytes32 internal _slashedPrevRoot;
    bytes32 internal _slashedRootA;
    bytes32 internal _slashedRootB;
    address internal _challenger;
    address internal immutable rootChain;

    constructor(address rootChain_, uint256 partyKeyX_, uint256 partyKeyY_) {
        rootChain = rootChain_;
        if (!((rootChain != address(0)))) revert invalidRootChain();
        bool valid = FROST.isValidPublicKey(partyKeyX_, partyKeyY_);
        if (!(valid)) revert invalidPartyKey();
        _partyKeyX = partyKeyX_;
        _partyKeyY = partyKeyY_;
        _slashed = false;
        _slashedPrevRoot = 0;
        _slashedRootA = 0;
        _slashedRootB = 0;
        _challenger = address(0);
    }

    function computeRootDigest(RootPayload memory payload) internal view returns (bytes32) {
        uint256 cid = block.chainid;
        bytes32 blobRefsHash = keccak256(abi.encode(payload.blobRefs));
        bytes32 h = keccak256(abi.encode(ROOT_TYPEHASH, cid, rootChain, payload.prevRoot, payload.newRoot, payload.height, payload.batchCommitment, payload.eventsRoot, payload.chainConfigHash, blobRefsHash));
        return h;
    }

    function verifyEquivocation(RootPayload memory payloadA, GroupSignature memory sigA, RootPayload memory payloadB, GroupSignature memory sigB) external {
        bool already = _slashed;
        if (!(!(already))) revert alreadySlashed();
        if (!((payloadA.prevRoot == payloadB.prevRoot))) revert differentPrevRoot();
        if (!((payloadA.newRoot != payloadB.newRoot))) revert identicalRoots();
        bytes32 digestA = computeRootDigest(payloadA);
        bytes32 digestB = computeRootDigest(payloadB);
        uint256 px = _partyKeyX;
        uint256 py = _partyKeyY;
        bool okA = FROST.verifySignature(px, py, sigA.commitmentX, sigA.commitmentY, sigA.z, digestA);
        if (!(okA)) revert invalidSignatureA();
        bool okB = FROST.verifySignature(px, py, sigB.commitmentX, sigB.commitmentY, sigB.z, digestB);
        if (!(okB)) revert invalidSignatureB();
        address sender = msg.sender;
        _slashed = true;
        _slashedPrevRoot = payloadA.prevRoot;
        _slashedRootA = payloadA.newRoot;
        _slashedRootB = payloadB.newRoot;
        _challenger = sender;
        emit EquivocationProven(payloadA.prevRoot, payloadA.newRoot, payloadB.newRoot, sender);
    }

    function isValidSignature(bytes32 _hash, bytes memory _signature) external view returns (bytes4) {
        bool slashed = _slashed;
        bytes4 m = (slashed ? EIP1271_MAGIC_VALID : EIP1271_MAGIC_INVALID);
        return m;
    }

    function isSlashed() external view returns (bool) {
        bool s = _slashed;
        return s;
    }

    function slashedPrevRoot() external view returns (bytes32) {
        bytes32 r = _slashedPrevRoot;
        return r;
    }

    function challenger() external view returns (address) {
        address c = _challenger;
        return c;
    }

    function rootDigest(RootPayload memory payload) external view returns (bytes32) {
        bytes32 h = computeRootDigest(payload);
        return h;
    }
}
