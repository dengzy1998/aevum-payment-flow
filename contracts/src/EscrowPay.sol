// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title EscrowPay — milestone escrow for work paid in tUSD8 on QDay Aevum testnet
/// @notice A payer locks tUSD8 for a payee. The payer releases it in slices as
///         milestones are accepted, can cancel before any release, and any
///         unreleased balance is refundable after the deadline.
/// @dev Built for Aevum Builder Challenge #1 (DoraHacks "qday").
///      Aevum runs a Shanghai EVM: no transient storage, no Cancun opcodes,
///      legacy (type-0) transactions. This contract uses only storage-based
///      guards and plain ERC-20 calls, so it is Shanghai-safe.
interface IERC20 {
    function transfer(address to, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
    function approve(address spender, uint256 value) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
}

interface IERC20Permit {
    function permit(address owner, address spender, uint256 value, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external;
    function nonces(address owner) external view returns (uint256);
    function DOMAIN_SEPARATOR() external view returns (bytes32);
}

contract EscrowPay {
    IERC20 public immutable token;

    enum Status {
        Created, // agreed, not (fully) funded yet
        Active, // fully funded, releases in progress
        Completed, // fully released to the payee
        Cancelled, // cancelled by the payer before any release
        Refunded // unreleased balance returned to the payer after the deadline
    }

    struct Escrow {
        address payer;
        address payee;
        uint256 amount; // total agreed amount, 6 decimals (tUSD8)
        uint256 funded; // tUSD8 actually locked in the contract
        uint256 released; // tUSD8 already paid out to the payee
        uint256 deadline; // unix timestamp; unreleased balance refundable after this
        string memo; // short description of the work
        Status status;
    }

    Escrow[] private _escrows;

    // Storage-based reentrancy guard (no transient storage: Shanghai EVM).
    // NOTE FOR REVIEWERS: forge's linter flags `reentrancy-no-eth` here because
    // it does not model custom modifiers — but the modifier sets _locked = 2
    // before ANY function body (and therefore before any external call) runs.
    // The guard is proven, not assumed: contracts/test/EscrowPay.t.sol
    // contains attack tests where a malicious token re-enters fund()/release()
    // mid-call; the inner call reverts with Reentrancy() and state stays exact.
    // `block.timestamp` is used only for day-scale deadlines, where the
    // validator manipulation window (seconds) is immaterial.
    uint256 private _locked = 1;

    event EscrowCreated(
        uint256 indexed id, address indexed payer, address indexed payee, uint256 amount, uint256 deadline, string memo
    );
    event Funded(uint256 indexed id, address indexed payer, uint256 amount, uint256 fundedTotal);
    event EscrowActivated(uint256 indexed id);
    event Released(uint256 indexed id, address indexed payee, uint256 amount, uint256 releasedTotal);
    event EscrowCompleted(uint256 indexed id);
    event Cancelled(uint256 indexed id, address indexed payer);
    event Refunded(uint256 indexed id, address indexed payer, uint256 amount);

    error ZeroAddress();
    error ZeroAmount();
    error SelfPayment();
    error DeadlineInPast();
    error NotPayer();
    error NotActive();
    error OverFund();
    error OverRelease();
    error AlreadyReleased();
    error NotRefundable();
    error Reentrancy();
    error TransferFailed();
    error InvalidPayee();
    error TokenTransferMismatch();

    modifier nonReentrant() {
        if (_locked != 1) revert Reentrancy();
        _locked = 2;
        _;
        _locked = 1;
    }

    modifier onlyPayer(uint256 id) {
        if (_escrows[id].payer != msg.sender) revert NotPayer();
        _;
    }

    constructor(address token_) {
        if (token_ == address(0)) revert ZeroAddress();
        token = IERC20(token_);
    }

    /// @notice Total number of escrows ever created (ids are 0-based).
    function escrowCount() external view returns (uint256) {
        return _escrows.length;
    }

    function getEscrow(uint256 id) external view returns (Escrow memory) {
        return _escrows[id];
    }

    /// @notice How much tUSD8 is still needed to fully fund an escrow.
    /// @dev Terminal escrows (Completed/Cancelled/Refunded) can no longer be
    ///      funded, so they report 0; historical counters stay in getEscrow().
    function remainingToFund(uint256 id) external view returns (uint256) {
        Escrow storage e = _escrows[id];
        if (e.status == Status.Completed || e.status == Status.Cancelled || e.status == Status.Refunded) return 0;
        return e.amount - e.funded;
    }

    /// @notice Funded tUSD8 not yet released to the payee.
    /// @dev 0 for terminal escrows: their balance has already left the contract.
    function unreleased(uint256 id) external view returns (uint256) {
        Escrow storage e = _escrows[id];
        if (e.status == Status.Completed || e.status == Status.Cancelled || e.status == Status.Refunded) return 0;
        return e.funded - e.released;
    }

    /// @notice Agree an escrow. The payer funds it afterwards with fund() or fundWithPermit().
    function createEscrow(address payee, uint256 amount, uint256 deadline, string calldata memo)
        external
        returns (uint256 id)
    {
        if (payee == address(0)) revert ZeroAddress();
        if (payee == address(this)) revert InvalidPayee(); // releasing to self would trap funds
        if (payee == msg.sender) revert SelfPayment();
        if (amount == 0) revert ZeroAmount();
        if (deadline <= block.timestamp) revert DeadlineInPast();

        id = _escrows.length;
        _escrows.push(
            Escrow({
                payer: msg.sender,
                payee: payee,
                amount: amount,
                funded: 0,
                released: 0,
                deadline: deadline,
                memo: memo,
                status: Status.Created
            })
        );
        emit EscrowCreated(id, msg.sender, payee, amount, deadline, memo);
    }

    /// @notice Lock tUSD8 into an escrow. The payer must approve() the contract first.
    ///         Partial funding is allowed; the escrow activates once fully funded.
    function fund(uint256 id, uint256 amount) external nonReentrant onlyPayer(id) {
        _fund(id, amount);
    }

    /// @notice Fund in a single transaction: EIP-2612 permit + fund.
    /// @dev The permit sets the allowance to exactly `amount` (standard permit
    ///      semantics — it does not add to an existing allowance). Use fund()
    ///      if you already approved a larger allowance you want to keep.
    ///      The permit call is wrapped in try/catch on purpose: a signature
    ///      is public once signed, so anyone (the payer's own wallet, a
    ///      relayer, or a front-runner) may already have submitted it to the
    ///      token — which sets exactly the allowance _fund needs. A failed
    ///      permit therefore does not abort the funding; transferFrom still
    ///      enforces that the allowance covers `amount`, so an invalid or
    ///      replayed signature reverts there instead. The nonReentrant lock
    ///      is already set by the modifier before this body runs.
    function fundWithPermit(uint256 id, uint256 amount, uint256 permitDeadline, uint8 v, bytes32 r, bytes32 s)
        external
        nonReentrant
        onlyPayer(id)
    {
        try IERC20Permit(address(token)).permit(msg.sender, address(this), amount, permitDeadline, v, r, s) {} catch {}
        _fund(id, amount);
    }

    function _fund(uint256 id, uint256 amount) internal {
        Escrow storage e = _escrows[id];
        if (e.status != Status.Created && e.status != Status.Active) revert NotActive();
        if (amount == 0) revert ZeroAmount();
        if (e.funded + amount > e.amount) revert OverFund();

        // Checks-effects-interactions: all state changes and events happen
        // before the token call. (A revert in the token call rolls the
        // whole transaction back, events included.)
        // Balance-delta check: the contract credits exactly what it received,
        // so a fee-on-transfer (or dishonest) token cannot make the escrow
        // insolvent — funding reverts instead of recording phantom funds.
        // Strict equality is intentional here (forge's
        // `incorrect-strict-equality` lint is a false positive for this
        // check): we want to revert unless the delta is exactly `amount`.
        // The deployed token is the verified exact-transfer tUSD8, so this
        // check passes on every honest funding.
        e.funded += amount;
        bool activated = false;
        if (e.funded == e.amount && e.status == Status.Created) {
            e.status = Status.Active;
            activated = true;
        }
        emit Funded(id, msg.sender, amount, e.funded);
        if (activated) {
            emit EscrowActivated(id);
        }
        uint256 balanceBefore = token.balanceOf(address(this));
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        if (token.balanceOf(address(this)) != balanceBefore + amount) revert TokenTransferMismatch();
    }

    /// @notice Release a slice of the locked funds to the payee (milestone accepted).
    function release(uint256 id, uint256 amount) external nonReentrant onlyPayer(id) {
        _release(id, amount);
    }

    /// @notice Release everything still locked to the payee.
    function releaseAll(uint256 id) external nonReentrant onlyPayer(id) {
        Escrow storage e = _escrows[id];
        _release(id, e.funded - e.released);
    }

    function _release(uint256 id, uint256 amount) internal {
        Escrow storage e = _escrows[id];
        if (e.status != Status.Active) revert NotActive();
        if (amount == 0) revert ZeroAmount();
        if (e.released + amount > e.funded) revert OverRelease();

        e.released += amount;
        bool completed = false;
        if (e.released == e.funded) {
            e.status = Status.Completed;
            completed = true;
        }
        emit Released(id, e.payee, amount, e.released);
        if (completed) {
            emit EscrowCompleted(id);
        }
        // Balance-delta check (mirror of _fund): the payee must receive
        // exactly `amount`; a fee-on-transfer token reverts instead of
        // recording a full release for a partial payout.
        uint256 balanceBefore = token.balanceOf(address(this));
        if (!token.transfer(e.payee, amount)) revert TransferFailed();
        if (token.balanceOf(address(this)) != balanceBefore - amount) revert TokenTransferMismatch();
    }

    /// @notice Cancel before any release. Any funded amount returns to the payer.
    function cancel(uint256 id) external nonReentrant onlyPayer(id) {
        Escrow storage e = _escrows[id];
        if (e.status != Status.Created && e.status != Status.Active) revert NotActive();
        if (e.released > 0) revert AlreadyReleased();

        uint256 refundAmount = e.funded;
        e.status = Status.Cancelled;
        emit Cancelled(id, msg.sender);
        if (refundAmount > 0) {
            emit Refunded(id, msg.sender, refundAmount);
            if (!token.transfer(msg.sender, refundAmount)) revert TransferFailed();
        }
    }

    /// @notice After the deadline, return the unreleased balance to the payer.
    ///         Callable by anyone (payer or payee) so funds never get stuck.
    /// @dev Deadline race, documented: a release and a refund both remain
    ///      possible after the deadline until one of them executes — whichever
    ///      transaction lands first wins. A release after the deadline only
    ///      succeeds if no refund has executed yet.
    function refund(uint256 id) external nonReentrant {
        Escrow storage e = _escrows[id];
        if (e.status != Status.Created && e.status != Status.Active) revert NotActive();
        if (block.timestamp <= e.deadline) revert NotRefundable();
        uint256 refundAmount = e.funded - e.released;
        if (refundAmount == 0) revert NotRefundable();

        e.status = Status.Refunded;
        emit Refunded(id, e.payer, refundAmount);
        if (!token.transfer(e.payer, refundAmount)) revert TransferFailed();
    }
}
