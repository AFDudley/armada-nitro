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

library BlobHash {
    function hashAt(uint256 index) public view returns (bytes32) {
        (index);
        block.timestamp;
        revert("BlobHash: library not linked");
    }
}

contract RootChainSol {
    error invalidPartyKey();
    error invalidGenesisRoot();
    error alreadyRetired();
    error invalidPrevRoot();
    error invalidHeight();
    error invalidChainConfig();
    error invalidRoot();
    error tooManyBlobs();
    error zeroBlobHash();
    error blobOracleFailed();
    error blobNotInTx();
    error aggregatorCallFailed();
    error blobNotPublished();
    error dayNotPublished();
    error proofTooDeep();
    error invalidMerkleProof();
    error invalidPartySignature();
    error invalidSuccessor();
    error arithmetic();
    event RootAccepted(uint256 indexed height, bytes32 indexed prevRoot, bytes32 indexed newRoot, bytes32 batchCommitment, bytes32 eventsRoot);
    event DepartureFinalized(bytes32 indexed finalRoot, uint256 indexed finalHeight, address indexed successor);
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
    struct MerkleAcc {
        bytes32 cur;
        uint256 idx;
    }
    bytes32 public constant ROOT_TYPEHASH = 0xd3a3d2cf10ac2db8a04a31d6cfd1dff30015dfa1511da2fb3b60b4d39651d591;
    bytes32 public constant DEPARTURE_TYPEHASH = 0x3b0a5d31a90b58e2ba05a734fdf0a71b832c37027ff24911b8d2fd3e750a154f;
    bytes4 internal constant IS_BLOB_PUBLISHED_SEL = bytes4(0xdaefee65);
    bytes4 internal constant DAY_ROOT_SEL = bytes4(0x3823621c);
    uint256 internal _partyKeyX;
    uint256 internal _partyKeyY;
    bytes32 internal _latestRoot;
    uint256 internal _latestHeight;
    bool internal _retired;
    address internal _successor;
    mapping(uint256 => bytes32) internal rootAtHeight;
    address internal immutable aggregator;
    bytes32 internal immutable chainConfigHash;

    constructor(address aggregator_, bytes32 chainConfigHash_, uint256 partyKeyX_, uint256 partyKeyY_, bytes32 genesisRoot_) {
        aggregator = aggregator_;
        chainConfigHash = chainConfigHash_;
        if (!((genesisRoot_ != 0))) revert invalidGenesisRoot();
        bool valid = FROST.isValidPublicKey(partyKeyX_, partyKeyY_);
        if (!(valid)) revert invalidPartyKey();
        _partyKeyX = partyKeyX_;
        _partyKeyY = partyKeyY_;
        _latestRoot = genesisRoot_;
        _latestHeight = 0;
        _retired = false;
        _successor = address(0);
        rootAtHeight[0] = genesisRoot_;
    }

    function computeRootDigest(RootPayload memory payload) internal view returns (bytes32) {
        uint256 cid = block.chainid;
        address me = address(this);
        bytes32 blobRefsHash = keccak256(abi.encode(payload.blobRefs));
        bytes32 h = keccak256(abi.encode(ROOT_TYPEHASH, cid, me, payload.prevRoot, payload.newRoot, payload.height, payload.batchCommitment, payload.eventsRoot, payload.chainConfigHash, blobRefsHash));
        return h;
    }

    function computeDepartureDigest(bytes32 finalRoot_, uint256 finalHeight_, address successor_) internal view returns (bytes32) {
        uint256 cid = block.chainid;
        address me = address(this);
        bytes32 h = keccak256(abi.encode(DEPARTURE_TYPEHASH, cid, me, finalRoot_, finalHeight_, successor_));
        return h;
    }

    function acceptRootCore(RootPayload memory payload, GroupSignature memory sig, bytes32 digest) internal {
        bool retired = _retired;
        if (!(!(retired))) revert alreadyRetired();
        bytes32 prev = _latestRoot;
        if (!((payload.prevRoot == prev))) revert invalidPrevRoot();
        uint256 h = _latestHeight;
        uint256 nextH = 0;
        unchecked { nextH = (h + 1); }
        if (!((nextH >= h))) revert arithmetic();
        if (!((payload.height == nextH))) revert invalidHeight();
        if (!((payload.chainConfigHash == chainConfigHash))) revert invalidChainConfig();
        if (!((payload.newRoot != 0))) revert invalidRoot();
        uint256 px = _partyKeyX;
        uint256 py = _partyKeyY;
        bool valid = FROST.verifySignature(px, py, sig.commitmentX, sig.commitmentY, sig.z, digest);
        if (!(valid)) revert invalidPartySignature();
        _latestRoot = payload.newRoot;
        _latestHeight = nextH;
        rootAtHeight[nextH] = payload.newRoot;
        emit RootAccepted(nextH, prev, payload.newRoot, payload.batchCommitment, payload.eventsRoot);
    }

    function checkBlobAtIndex(bool found, uint256 i, uint256 txBlobCount, bytes32 target) internal view returns (bool) {
        if ((i < txBlobCount)) {
            bytes32 bh = BlobHash.hashAt(i);
            bool matched = (found || ((bh != 0) && (bh == target)));
            return matched;
        } else {
            return found;
        }
    }

    function submitRootDirect(RootPayload memory payload, GroupSignature memory sig, uint256 txBlobCount) external {
        if (!((txBlobCount <= 16))) revert tooManyBlobs();
        BlobRef[] memory refs = payload.blobRefs;
        if (!((refs.length <= 16))) revert tooManyBlobs();
        for (uint256 refIndex = 0; refIndex < refs.length; ++refIndex) {
            BlobRef memory ref = refs[refIndex];
            if (!((ref.versionedHash != 0))) revert zeroBlobHash();
            bool found = false;
            for (uint256 iIndex = 0; iIndex < 16; ++iIndex) {
                uint256 i = iIndex;
                bool nextFound = checkBlobAtIndex(found, i, txBlobCount, ref.versionedHash);
                found = nextFound;
            }
            if (!(found)) revert blobNotInTx();
        }
        bytes32 digest = computeRootDigest(payload);
        acceptRootCore(payload, sig, digest);
    }

    function submitRootFromAggregator(uint256 dayId, RootPayload memory payload, GroupSignature memory sig, bytes32[] memory merkleProof, uint256 leafIndex) external {
        (bool dayRootOutOk, bytes memory dayRootOut) = aggregator.staticcall(abi.encodeWithSelector(DAY_ROOT_SEL, dayId));
        if (!dayRootOutOk) revert aggregatorCallFailed();
        bytes32 expectedDayRoot = abi.decode(dayRootOut, (bytes32));
        if (!((expectedDayRoot != 0))) revert dayNotPublished();
        bytes32 digest = computeRootDigest(payload);
        address me = address(this);
        bytes32 leaf = keccak256(abi.encode(me, digest));
        MerkleAcc memory initAcc = MerkleAcc(leaf, leafIndex);
        MerkleAcc memory acc = initAcc;
        if (!((merkleProof.length <= 32))) revert proofTooDeep();
        for (uint256 siblingIndex = 0; siblingIndex < merkleProof.length; ++siblingIndex) {
            bytes32 sibling = merkleProof[siblingIndex];
            uint256 rem = (acc.idx % 2);
            bool isRight = (rem == 1);
            bytes32 left = (isRight ? sibling : acc.cur);
            bytes32 right = (isRight ? acc.cur : sibling);
            bytes32 nextCur = keccak256(abi.encode(left, right));
            if (!((2 != 0))) revert arithmetic();
            uint256 nextIdx = (acc.idx / 2);
            MerkleAcc memory nextAcc = MerkleAcc(nextCur, nextIdx);
            acc = nextAcc;
        }
        if (!((acc.cur == expectedDayRoot))) revert invalidMerkleProof();
        if (!((acc.idx == 0))) revert invalidMerkleProof();
        BlobRef[] memory refs = payload.blobRefs;
        if (!((refs.length <= 16))) revert tooManyBlobs();
        for (uint256 refIndex = 0; refIndex < refs.length; ++refIndex) {
            BlobRef memory ref = refs[refIndex];
            if (!((ref.versionedHash != 0))) revert zeroBlobHash();
            (bool pubOutOk, bytes memory pubOut) = aggregator.staticcall(abi.encodeWithSelector(IS_BLOB_PUBLISHED_SEL, ref.versionedHash));
            if (!pubOutOk) revert aggregatorCallFailed();
            bool isPub = abi.decode(pubOut, (bool));
            if (!(isPub)) revert blobNotPublished();
        }
        acceptRootCore(payload, sig, digest);
    }

    function finalizeDeparture(address successor_, GroupSignature memory sig) external {
        bool retired = _retired;
        if (!(!(retired))) revert alreadyRetired();
        if (!((successor_ != address(0)))) revert invalidSuccessor();
        bytes32 finalR = _latestRoot;
        uint256 finalH = _latestHeight;
        bytes32 digest = computeDepartureDigest(finalR, finalH, successor_);
        uint256 px = _partyKeyX;
        uint256 py = _partyKeyY;
        bool valid = FROST.verifySignature(px, py, sig.commitmentX, sig.commitmentY, sig.z, digest);
        if (!(valid)) revert invalidPartySignature();
        _retired = true;
        _successor = successor_;
        emit DepartureFinalized(finalR, finalH, successor_);
    }

    function latestRoot() external view returns (bytes32) {
        bytes32 r = _latestRoot;
        return r;
    }

    function latestHeight() external view returns (uint256) {
        uint256 h = _latestHeight;
        return h;
    }

    function isRetired() external view returns (bool) {
        bool r = _retired;
        return r;
    }

    function successor() external view returns (address) {
        address a = _successor;
        return a;
    }

    function partyKeyX() external view returns (uint256) {
        uint256 x = _partyKeyX;
        return x;
    }

    function partyKeyY() external view returns (uint256) {
        uint256 y = _partyKeyY;
        return y;
    }

    function getRootAtHeight(uint256 h) external view returns (bytes32) {
        bytes32 r = rootAtHeight[h];
        return r;
    }

    function rootDigest(RootPayload memory payload) external view returns (bytes32) {
        bytes32 h = computeRootDigest(payload);
        return h;
    }

    function departureDigest(bytes32 finalRoot_, uint256 finalHeight_, address successor_) external view returns (bytes32) {
        bytes32 h = computeDepartureDigest(finalRoot_, finalHeight_, successor_);
        return h;
    }
}
