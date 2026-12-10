// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.31;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

library PoseidonT3 {
    function poseidon(bytes32[2] memory input) public pure returns (bytes32) {
        (input);
        revert("PoseidonT3: library not linked");
    }
}

library PoseidonT4 {
    function poseidon(bytes32[3] memory input) public pure returns (bytes32) {
        (input);
        revert("PoseidonT4: library not linked");
    }
}

contract PoolSol {
    error notFeeAdmin();
    error invalidFeeRatio();
    error arithmetic();
    error valueTooLarge();
    error tokenRejected();
    error poseidonFailed();
    error shapeTooLarge();
    error unknownRoot();
    error nullifierSpent();
    error proofRejected();
    error ownerMismatch();
    error batchTooLarge();
    error notSealed();
    error invalidUnshield();
    error wrongAdaptContract();
    error wrongChainId();
    error gasPriceTooLow();
    error zeroShieldAmount();
    error transferFailed();
    error ciphertextCountMismatch();
    error redirectUnsupported();
    error duplicateCommitment();
    error unknownCommitment();
    event FeeRatioSet(uint128 num, uint128 den);
    event Shield(uint256 treeNumber, uint256 startPosition, CommitmentPreimage[] commitments, ShieldCiphertext[] shieldCiphertext, uint256[] fees);
    event Transact(uint256 treeNumber, uint256 startPosition, bytes32[] hash, CommitmentCiphertext[] ciphertext);
    event Nullified(uint16 treeNumber, bytes32[] nullifier);
    event Unshield(address to, TokenData token, uint256 amount, uint256 fee);
    event TransactOwned(uint256 treeNumber, uint256 startPosition, bytes32[] hash);
    event PreimageRecorded(bytes32 commitment);
    enum TokenType { erc20, erc721, erc1155 }
    enum UnshieldType { none, normal, redirect }
    struct CommitmentPreimage {
        bytes32 npk;
        TokenData token;
        uint120 value;
    }
    struct TokenData {
        TokenType tokenType;
        address tokenAddress;
        uint256 tokenSubID;
    }
    struct ShieldCiphertext {
        bytes32[3] encryptedBundle;
        bytes32 shieldKey;
    }
    struct CommitmentCiphertext {
        bytes32[4] ciphertext;
        bytes32 blindedSenderViewingKey;
        bytes32 blindedReceiverViewingKey;
        bytes annotationData;
        bytes memo;
    }
    struct InsertAcc {
        uint256 idx;
        bytes32 cur;
    }
    struct LeafPosition {
        uint256 treeNumber;
        uint256 startPosition;
    }
    struct BoundParamsCore {
        uint16 treeNumber;
        uint72 minGasPrice;
        UnshieldType unshield;
        uint64 chainID;
        address adaptContract;
        bytes32 adaptParams;
        CommitmentCiphertext[] commitmentCiphertext;
    }
    struct BoundParams {
        uint16 treeNumber;
        uint72 minGasPrice;
        UnshieldType unshield;
        uint64 chainID;
        address adaptContract;
        bytes32 adaptParams;
        CommitmentCiphertext[] commitmentCiphertext;
        bytes32 ownerField;
        CommitmentPreimage[] publicOutputs;
    }
    struct Transaction {
        SnarkProof proof;
        bytes32 merkleRoot;
        bytes32[] nullifiers;
        bytes32[] commitments;
        BoundParams boundParams;
        CommitmentPreimage unshieldPreimage;
    }
    struct SnarkProof {
        G1Point a;
        G2Point b;
        G1Point c;
    }
    struct G1Point {
        uint256 x;
        uint256 y;
    }
    struct G2Point {
        uint256[2] x;
        uint256[2] y;
    }
    struct FeeRatio {
        uint128 num;
        uint128 den;
    }
    struct ShieldRequest {
        CommitmentPreimage preimage;
        ShieldCiphertext ciphertext;
    }
    uint256 internal constant SNARK_SCALAR_FIELD = 21888242871839275222246405745257275088548364400416034343698204186575808495617;
    uint256 internal constant EMPTY_TREE_ROOT = 9493149700940509817378043077993653487291699154667385859234945399563579865744;
    uint256 internal constant ZERO_0 = 2051258411002736885948763699317990061539314419500486054347250703186609807356;
    uint256 internal constant ZERO_1 = 798649550954976630491249457249448595186529806442197797936973525980664838735;
    uint256 internal constant ZERO_2 = 3860253447950477476238282376227806265529430782364398060886622632609206263506;
    uint256 internal constant ZERO_3 = 10967393403090576943058612851160624964768856418916757431315467969379265276661;
    uint256 internal constant ZERO_4 = 4177329909171803290170279196019319447087145475250139657920728261184066492383;
    uint256 internal constant ZERO_5 = 9144726083425293457189930182175584375755866170755203037168330473435257599943;
    uint256 internal constant ZERO_6 = 8236371367060628245320813572019740297071112030680295018688014025332724941914;
    uint256 internal constant ZERO_7 = 20704513355749821470300998799414731362245300238021178553122435057113528378476;
    uint256 internal constant ZERO_8 = 16736886623818773524263138779809916105169520362832964900272252437275369959388;
    uint256 internal constant ZERO_9 = 16415580715665869864634788741927065679186058985255106992778939765291984104497;
    uint256 internal constant ZERO_10 = 5715205213015845364387052206849889843188282449933545435544812025608946666822;
    uint256 internal constant ZERO_11 = 11013175031749877081979736330659999751637067247483574805902945041305483682579;
    uint256 internal constant ZERO_12 = 10708260192616993577686743465610377735773279483333447100671640147037242870779;
    uint256 internal constant ZERO_13 = 17708681376628530799996447981717676562184543188562031708516142906406141650368;
    uint256 internal constant ZERO_14 = 3967876508977884960877910167550068853181553556854105674925421366723704424223;
    uint256 internal constant ZERO_15 = 18077967785446169488603147322170139942753858441115263187838141084900323103797;
    uint256 internal treeNo;
    uint256 internal nextLeafIdx;
    bytes32[16] internal filledSubTrees;
    bytes32 internal rootWord;
    mapping(uint256 => mapping(bytes32 => bool)) internal rootHist;
    mapping(uint256 => mapping(bytes32 => bool)) internal nullifierMap;
    mapping(bytes32 => CommitmentPreimage) internal preimages;
    mapping(address => uint256) internal treasuryFees;
    FeeRatio internal feeRatio;
    mapping(bytes32 => LeafPosition) internal leafPos;
    mapping(bytes32 => bool) internal leafRecorded;
    address internal immutable feeAdmin;
    address internal immutable treasury;
    address internal immutable verifier;
    uint256 internal immutable maxBatch;

    constructor(address feeAdmin_, address treasury_, address verifier_, uint256 maxBatch_, uint128 num, uint128 den) {
        feeAdmin = feeAdmin_;
        treasury = treasury_;
        verifier = verifier_;
        maxBatch = maxBatch_;
        checkAndSetFeeRatio(num, den);
        rootWord = bytes32(uint256(EMPTY_TREE_ROOT));
        rootHist[0][bytes32(uint256(EMPTY_TREE_ROOT))] = true;
    }

    function rollIfNeeded(uint256 count) internal {
        uint256 i0 = nextLeafIdx;
        uint256 needed = 0;
        unchecked { needed = (i0 + count); }
        if (!((needed >= i0))) revert arithmetic();
        if ((needed > 65536)) {
            uint256 tn0 = treeNo;
            uint256 tn1 = 0;
            unchecked { tn1 = (tn0 + 1); }
            if (!((tn1 >= tn0))) revert arithmetic();
            treeNo = tn1;
            nextLeafIdx = 0;
        }
    }

    function insertLeaf(bytes32 leaf) internal returns (LeafPosition memory) {
        bool already = leafRecorded[leaf];
        if (!(!(already))) revert duplicateCommitment();
        uint256 i = nextLeafIdx;
        InsertAcc memory acc0 = InsertAcc(i, leaf);
        InsertAcc memory acc = acc0;
        for (uint256 lvlIndex = 0; lvlIndex < 16; ++lvlIndex) {
            uint256 lvl = lvlIndex;
            uint256 z = ((lvl == 0) ? ZERO_0 : ((lvl == 1) ? ZERO_1 : ((lvl == 2) ? ZERO_2 : ((lvl == 3) ? ZERO_3 : ((lvl == 4) ? ZERO_4 : ((lvl == 5) ? ZERO_5 : ((lvl == 6) ? ZERO_6 : ((lvl == 7) ? ZERO_7 : ((lvl == 8) ? ZERO_8 : ((lvl == 9) ? ZERO_9 : ((lvl == 10) ? ZERO_10 : ((lvl == 11) ? ZERO_11 : ((lvl == 12) ? ZERO_12 : ((lvl == 13) ? ZERO_13 : ((lvl == 14) ? ZERO_14 : ZERO_15)))))))))))))));
            if (!((lvl < filledSubTrees.length))) revert arithmetic();
            bytes32 oldFilled = filledSubTrees[lvl];
            bytes32 leftHash = PoseidonT3.poseidon([acc.cur, bytes32(uint256(z))]);
            bytes32 rightHash = PoseidonT3.poseidon([oldFilled, acc.cur]);
            if (!((lvl < filledSubTrees.length))) revert arithmetic();
            filledSubTrees[lvl] = (((acc.idx % 2) == 0) ? acc.cur : oldFilled);
            bytes32 nextCur = (((acc.idx % 2) == 0) ? leftHash : rightHash);
            if (!((2 != 0))) revert arithmetic();
            uint256 nextIdx = (acc.idx / 2);
            InsertAcc memory nextAcc = InsertAcc(nextIdx, nextCur);
            acc = nextAcc;
        }
        rootWord = acc.cur;
        uint256 i1 = 0;
        unchecked { i1 = (i + 1); }
        if (!((i1 >= i))) revert arithmetic();
        nextLeafIdx = i1;
        uint256 t = treeNo;
        LeafPosition memory pos = LeafPosition(t, i);
        leafRecorded[leaf] = true;
        leafPos[leaf] = pos;
        return pos;
    }

    function recordCurrentRoot() internal {
        bytes32 r = rootWord;
        uint256 t = treeNo;
        rootHist[t][r] = true;
    }

    function boundParamsHash(BoundParams memory bp) internal pure returns (uint256) {
        BoundParamsCore memory core = BoundParamsCore(bp.treeNumber, bp.minGasPrice, bp.unshield, bp.chainID, bp.adaptContract, bp.adaptParams, bp.commitmentCiphertext);
        bytes32 h = keccak256(abi.encode(core));
        uint256 w = (uint256(h) % SNARK_SCALAR_FIELD);
        return w;
    }

    function checkCommon(Transaction memory txn) internal {
        uint256 tn = txn.boundParams.treeNumber;
        bool known = rootHist[tn][txn.merkleRoot];
        if (!(known)) revert unknownRoot();
        address sender = msg.sender;
        address adapt = txn.boundParams.adaptContract;
        if (!(((adapt == address(0)) || (adapt == sender)))) revert wrongAdaptContract();
        uint256 chain = block.chainid;
        uint256 txChain = txn.boundParams.chainID;
        if (!((txChain == chain))) revert wrongChainId();
        uint256 gp = tx.gasprice;
        uint256 minGp = txn.boundParams.minGasPrice;
        if (!((minGp <= gp))) revert gasPriceTooLow();
        if (!((txn.nullifiers.length <= 16))) revert shapeTooLarge();
        for (uint256 nIndex = 0; nIndex < txn.nullifiers.length; ++nIndex) {
            bytes32 n = txn.nullifiers[nIndex];
            bool spent = nullifierMap[tn][n];
            if (!(!(spent))) revert nullifierSpent();
            nullifierMap[tn][n] = true;
        }
        emit Nullified(txn.boundParams.treeNumber, txn.nullifiers);
    }

    function sealedQuery() internal view returns (bool) {
        (bool outOk, bytes memory out) = verifier.staticcall(abi.encodeWithSelector(bytes4(0x631f9852)));
        if (!outOk) revert notSealed();
        bool r = abi.decode(out, (bool));
        return r;
    }

    function verifyPlain(Transaction memory txn) internal view {
        uint256 bph = boundParamsHash(txn.boundParams);
        (bool outOk, bytes memory out) = verifier.staticcall(abi.encodeWithSelector(bytes4(0x960fd2f7), txn.proof.a.x, txn.proof.a.y, txn.proof.b.x[0], txn.proof.b.x[1], txn.proof.b.y[0], txn.proof.b.y[1], txn.proof.c.x, txn.proof.c.y, txn.merkleRoot, bph, txn.nullifiers, txn.commitments));
        if (!outOk) revert proofRejected();
        bool ok = abi.decode(out, (bool));
        if (!(ok)) revert proofRejected();
    }

    function verifyOwned(Transaction memory txn) internal view {
        uint256 bph = boundParamsHash(txn.boundParams);
        (bool outOk, bytes memory out) = verifier.staticcall(abi.encodeWithSelector(bytes4(0x249d1628), txn.proof.a.x, txn.proof.a.y, txn.proof.b.x[0], txn.proof.b.x[1], txn.proof.b.y[0], txn.proof.b.y[1], txn.proof.c.x, txn.proof.c.y, txn.merkleRoot, bph, txn.nullifiers, txn.commitments, txn.boundParams.ownerField));
        if (!outOk) revert proofRejected();
        bool ok = abi.decode(out, (bool));
        if (!(ok)) revert proofRejected();
    }

    function hashPreimage(CommitmentPreimage memory p) internal pure returns (bytes32) {
        if (!((p.token.tokenType == TokenType.erc20))) revert invalidUnshield();
        bytes32 h = PoseidonT4.poseidon([p.npk, bytes32(uint256(uint160(p.token.tokenAddress))), bytes32(uint256(p.value))]);
        return h;
    }

    function recordTransactOutputs(Transaction memory txn) internal {
        if ((0 < txn.boundParams.publicOutputs.length)) {
            if (!((txn.boundParams.publicOutputs.length == txn.commitments.length))) revert invalidUnshield();
            if (!((txn.boundParams.publicOutputs.length <= 16))) revert shapeTooLarge();
            for (uint256 outIndex = 0; outIndex < txn.boundParams.publicOutputs.length; ++outIndex) {
                CommitmentPreimage memory out = txn.boundParams.publicOutputs[outIndex];
                if (!((uint256(out.npk) == 0))) {
                    if (!((outIndex < txn.commitments.length))) revert shapeTooLarge();
                    bytes32 c = txn.commitments[outIndex];
                    bytes32 h = hashPreimage(out);
                    if (!((h == c))) revert invalidUnshield();
                    preimages[c] = out;
                    emit PreimageRecorded(c);
                }
            }
        }
    }

    function recordOwnedOutputs(Transaction memory txn) internal {
        if (!((0 < txn.boundParams.publicOutputs.length))) revert invalidUnshield();
        if (!((txn.boundParams.publicOutputs.length == txn.commitments.length))) revert invalidUnshield();
        if (!((txn.boundParams.publicOutputs.length <= 16))) revert shapeTooLarge();
        for (uint256 outIndex = 0; outIndex < txn.boundParams.publicOutputs.length; ++outIndex) {
            CommitmentPreimage memory out = txn.boundParams.publicOutputs[outIndex];
            if (!(!((uint256(out.npk) == 0)))) revert invalidUnshield();
            if (!((outIndex < txn.commitments.length))) revert shapeTooLarge();
            bytes32 c = txn.commitments[outIndex];
            bytes32 h = hashPreimage(out);
            if (!((h == c))) revert invalidUnshield();
            preimages[c] = out;
            emit PreimageRecorded(c);
        }
    }

    function validateCiphertextCount(Transaction memory txn) internal pure {
        if (!(((txn.boundParams.unshield == UnshieldType.none) ? (txn.boundParams.commitmentCiphertext.length == txn.commitments.length) : ((txn.boundParams.commitmentCiphertext.length + 1) == txn.commitments.length)))) revert ciphertextCountMismatch();
    }

    function validateUnshield(Transaction memory txn) internal pure {
        if (!(!((txn.boundParams.unshield == UnshieldType.redirect)))) revert redirectUnsupported();
        if (!((txn.boundParams.unshield == UnshieldType.none))) {
            if (!((txn.unshieldPreimage.token.tokenType == TokenType.erc20))) revert invalidUnshield();
            if (!((0 < txn.unshieldPreimage.value))) revert invalidUnshield();
            bytes32 h = hashPreimage(txn.unshieldPreimage);
            if (!((txn.boundParams.commitmentCiphertext.length < txn.commitments.length))) revert shapeTooLarge();
            bytes32 c = txn.commitments[txn.boundParams.commitmentCiphertext.length];
            if (!((h == c))) revert invalidUnshield();
        }
    }

    function payoutUnshield(Transaction memory txn) internal {
        if (!((txn.boundParams.unshield == UnshieldType.none))) {
            address token = txn.unshieldPreimage.token.tokenAddress;
            address recipient = address(uint160(uint256(txn.unshieldPreimage.npk)));
            uint256 payoutAmount = txn.unshieldPreimage.value;
            uint256 noFee = 0;
            if (!IERC20(token).transfer(recipient, payoutAmount)) revert transferFailed();
            emit Unshield(recipient, txn.unshieldPreimage.token, payoutAmount, noFee);
        }
    }

    function insertCommitments(Transaction memory txn) internal returns (LeafPosition memory) {
        uint256 count = txn.boundParams.commitmentCiphertext.length;
        rollIfNeeded(count);
        LeafPosition memory zeroPos = LeafPosition(0, 0);
        LeafPosition memory pos = zeroPos;
        if (!((txn.boundParams.commitmentCiphertext.length <= 16))) revert shapeTooLarge();
        for (uint256 ccIndex = 0; ccIndex < txn.boundParams.commitmentCiphertext.length; ++ccIndex) {
            CommitmentCiphertext memory cc = txn.boundParams.commitmentCiphertext[ccIndex];
            cc;
            if (!((ccIndex < txn.commitments.length))) revert shapeTooLarge();
            bytes32 c = txn.commitments[ccIndex];
            LeafPosition memory r = insertLeaf(c);
            LeafPosition memory next = ((ccIndex == 0) ? r : pos);
            pos = next;
        }
        recordCurrentRoot();
        return pos;
    }

    function insertOwnedCommitments(Transaction memory txn) internal returns (LeafPosition memory) {
        uint256 count = txn.commitments.length;
        rollIfNeeded(count);
        LeafPosition memory zeroPos = LeafPosition(0, 0);
        LeafPosition memory pos = zeroPos;
        if (!((txn.commitments.length <= 16))) revert shapeTooLarge();
        for (uint256 cIndex = 0; cIndex < txn.commitments.length; ++cIndex) {
            bytes32 c = txn.commitments[cIndex];
            LeafPosition memory r = insertLeaf(c);
            LeafPosition memory next = ((cIndex == 0) ? r : pos);
            pos = next;
        }
        recordCurrentRoot();
        return pos;
    }

    function applyTransaction(Transaction memory txn) internal {
        LeafPosition memory pos = insertCommitments(txn);
        payoutUnshield(txn);
        emit Transact(pos.treeNumber, pos.startPosition, txn.commitments, txn.boundParams.commitmentCiphertext);
    }

    function applyOwnedTransaction(Transaction memory txn) internal {
        LeafPosition memory pos = insertOwnedCommitments(txn);
        emit TransactOwned(pos.treeNumber, pos.startPosition, txn.commitments);
    }

    function shield(ShieldRequest[] memory requests, address integrator) external {
        integrator;
        bool isSealed = sealedQuery();
        if (!(isSealed)) revert notSealed();
        address sender = msg.sender;
        address me = address(this);
        FeeRatio memory ratio = feeRatio;
        uint256 num = ratio.num;
        uint256 den = ratio.den;
        if (!((requests.length <= maxBatch))) revert batchTooLarge();
        for (uint256 reqIndex = 0; reqIndex < requests.length; ++reqIndex) {
            ShieldRequest memory req = requests[reqIndex];
            if (!((0 < req.preimage.value))) revert zeroShieldAmount();
            address token = req.preimage.token.tokenAddress;
            uint256 amount = req.preimage.value;
            if (!(((amount == 0) || (num <= (type(uint256).max / amount))))) revert arithmetic();
            uint256 gross = 0;
            unchecked { gross = (amount * num); }
            if (!((den != 0))) revert invalidFeeRatio();
            uint256 fee = (gross / den);
            if (!((fee <= amount))) revert arithmetic();
            uint256 base = 0;
            unchecked { base = (amount - fee); }
            if (!((base <= 1329227995784915872903807060280344575))) revert valueTooLarge();
            uint120 value = uint120(base);
            uint256 feesBefore = treasuryFees[token];
            uint256 fees1 = 0;
            unchecked { fees1 = (feesBefore + fee); }
            if (!((fees1 >= feesBefore))) revert arithmetic();
            uint256 count = ((0 < fee) ? 2 : 1);
            rollIfNeeded(count);
            if (!IERC20(token).transferFrom(sender, me, amount)) revert tokenRejected();
            CommitmentPreimage memory preimage = CommitmentPreimage(req.preimage.npk, req.preimage.token, value);
            bytes32 commitment = hashPreimage(preimage);
            LeafPosition memory pos = insertLeaf(commitment);
            treasuryFees[token] = fees1;
            preimages[commitment] = preimage;
            CommitmentPreimage[] memory cs = new CommitmentPreimage[](1);
            cs[0] = preimage;
            ShieldCiphertext[] memory scs = new ShieldCiphertext[](1);
            scs[0] = req.ciphertext;
            uint256[] memory fs = new uint256[](1);
            fs[0] = fee;
            emit Shield(pos.treeNumber, pos.startPosition, cs, scs, fs);
            emit PreimageRecorded(commitment);
            if ((0 < fee)) {
                bytes32 feeNpk = PoseidonT3.poseidon([bytes32(uint256(uint160(treasury))), bytes32(uint256(feesBefore))]);
                if (!((fee <= 1329227995784915872903807060280344575))) revert valueTooLarge();
                uint120 feeValue = uint120(fee);
                CommitmentPreimage memory feePreimage = CommitmentPreimage(feeNpk, req.preimage.token, feeValue);
                bytes32 feeCommitment = hashPreimage(feePreimage);
                LeafPosition memory feePos = insertLeaf(feeCommitment);
                preimages[feeCommitment] = feePreimage;
                CommitmentPreimage[] memory feeCs = new CommitmentPreimage[](1);
                feeCs[0] = feePreimage;
                ShieldCiphertext[] memory feeScs = new ShieldCiphertext[](1);
                feeScs[0] = req.ciphertext;
                uint256 zeroFee = 0;
                uint256[] memory feeFs = new uint256[](1);
                feeFs[0] = zeroFee;
                emit Shield(feePos.treeNumber, feePos.startPosition, feeCs, feeScs, feeFs);
                emit PreimageRecorded(feeCommitment);
            }
            recordCurrentRoot();
        }
    }

    function transact(Transaction[] memory batch) external {
        bool isSealed = sealedQuery();
        if (!(isSealed)) revert notSealed();
        if (!((batch.length <= maxBatch))) revert batchTooLarge();
        for (uint256 txnIndex = 0; txnIndex < batch.length; ++txnIndex) {
            Transaction memory txn = batch[txnIndex];
            if (!((uint256(txn.boundParams.ownerField) == 0))) revert ownerMismatch();
            checkCommon(txn);
            validateUnshield(txn);
            validateCiphertextCount(txn);
            recordTransactOutputs(txn);
            verifyPlain(txn);
        }
        if (!((batch.length <= maxBatch))) revert batchTooLarge();
        for (uint256 txnIndex = 0; txnIndex < batch.length; ++txnIndex) {
            Transaction memory txn = batch[txnIndex];
            applyTransaction(txn);
        }
    }

    function transactOwned(Transaction[] memory batch) external {
        bool isSealed = sealedQuery();
        if (!(isSealed)) revert notSealed();
        address sender = msg.sender;
        if (!((batch.length <= maxBatch))) revert batchTooLarge();
        for (uint256 txnIndex = 0; txnIndex < batch.length; ++txnIndex) {
            Transaction memory txn = batch[txnIndex];
            if (!((txn.boundParams.ownerField == bytes32(uint256(uint160(sender)))))) revert ownerMismatch();
            if (!((txn.boundParams.unshield == UnshieldType.none))) revert invalidUnshield();
            checkCommon(txn);
            recordOwnedOutputs(txn);
            verifyOwned(txn);
        }
        if (!((batch.length <= maxBatch))) revert batchTooLarge();
        for (uint256 txnIndex = 0; txnIndex < batch.length; ++txnIndex) {
            Transaction memory txn = batch[txnIndex];
            applyOwnedTransaction(txn);
        }
    }

    function checkAndSetFeeRatio(uint128 num, uint128 den) internal {
        if (!((0 < den))) revert invalidFeeRatio();
        if (!((num <= den))) revert invalidFeeRatio();
        uint256 num256 = num;
        uint256 den256 = den;
        if (!(((num256 == 0) || (100 <= (type(uint256).max / num256))))) revert arithmetic();
        uint256 numPct = 0;
        unchecked { numPct = (num256 * 100); }
        if (!(((den256 == 0) || (10 <= (type(uint256).max / den256))))) revert arithmetic();
        uint256 denCap = 0;
        unchecked { denCap = (den256 * 10); }
        if (!((numPct <= denCap))) revert invalidFeeRatio();
        feeRatio = FeeRatio(num, den);
    }

    function setFeeRatio(uint128 num, uint128 den) external {
        address sender = msg.sender;
        if (!((sender == feeAdmin))) revert notFeeAdmin();
        checkAndSetFeeRatio(num, den);
        emit FeeRatioSet(num, den);
    }

    function merkleRoot() external view returns (bytes32) {
        bytes32 r = rootWord;
        return r;
    }

    function treeNumber() external view returns (uint256) {
        uint256 r = treeNo;
        return r;
    }

    function preimageOf(bytes32 commitment) external view returns (CommitmentPreimage memory) {
        CommitmentPreimage memory p = preimages[commitment];
        return p;
    }

    function nextLeafIndex() external view returns (uint256) {
        uint256 r = nextLeafIdx;
        return r;
    }

    function rootHistory(uint256 tree, bytes32 root) external view returns (bool) {
        bool r = rootHist[tree][root];
        return r;
    }

    function nullifiers(uint256 tree, bytes32 nullifier) external view returns (bool) {
        bool r = nullifierMap[tree][nullifier];
        return r;
    }

    function leafPositionOf(bytes32 commitment) external view returns (LeafPosition memory) {
        bool known = leafRecorded[commitment];
        if (!(known)) revert unknownCommitment();
        LeafPosition memory pos = leafPos[commitment];
        return pos;
    }

    function ownedNullifierOf(address owner, bytes32 commitment) external view returns (bytes32) {
        bool known = leafRecorded[commitment];
        if (!(known)) revert unknownCommitment();
        LeafPosition memory pos = leafPos[commitment];
        bytes32 n = PoseidonT3.poseidon([bytes32(uint256(uint160(owner))), bytes32(uint256(pos.startPosition))]);
        return n;
    }
}
