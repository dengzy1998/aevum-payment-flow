// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {EscrowPay, IERC20, IERC20Permit} from "../src/EscrowPay.sol";
import {MockUSD8} from "../src/MockUSD8.sol";

/// @notice Malicious token used to prove the reentrancy guard holds.
///         Its transfer/transferFrom tries to re-enter the escrow mid-call;
///         the inner call must revert with EscrowPay.Reentrancy().
contract AttackToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    EscrowPay public escrow;
    uint256 public targetId;
    uint256 public targetId2; // second escrow, for cross-function attacks
    uint8 public mode; // 1 = attack fund(), 2 = attack release(),
    // 5 = cross-escrow release() during fund(), 6 = cross-escrow fund() during release()
    bool public attacked;
    bytes public lastError;

    function setTarget(address escrow_, uint256 id_, uint8 mode_) external {
        escrow = EscrowPay(escrow_);
        targetId = id_;
        mode = mode_;
        attacked = false;
    }

    function setSecondTarget(uint256 id_) external {
        targetId2 = id_;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (mode == 2 && !attacked) {
            attacked = true;
            try escrow.release(targetId, 1) {} catch (bytes memory err) {
                lastError = err;
            }
        }
        if (mode == 6 && !attacked) {
            attacked = true;
            try escrow.fund(targetId2, 1) {} catch (bytes memory err) {
                lastError = err;
            }
        }
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (mode == 1 && !attacked) {
            attacked = true;
            try escrow.fund(targetId, 1) {} catch (bytes memory err) {
                lastError = err;
            }
        }
        if (mode == 5 && !attacked) {
            attacked = true;
            try escrow.release(targetId2, 1) {} catch (bytes memory err) {
                lastError = err;
            }
        }
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/// @notice Token that takes a 10% fee on every transfer (review probe for
///         finding 2). Funding with it must revert with TokenTransferMismatch.
contract FeeToken is MockUSD8 {
    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0) && to != address(0)) {
            super._update(from, address(0), value / 10);
            super._update(from, to, value - value / 10);
        } else {
            super._update(from, to, value);
        }
    }
}

contract EscrowPayTest is Test {
    MockUSD8 token;
    EscrowPay escrow;

    uint256 payerKey = 0xA11CE;
    uint256 payeeKey = 0xBEEF;
    address payer;
    address payee;

    uint256 constant AMOUNT = 100_000_000; // 100 tUSD8 (6 decimals)
    uint256 deadline;

    event EscrowCreated(
        uint256 indexed id, address indexed payer, address indexed payee, uint256 amount, uint256 deadline, string memo
    );
    event Funded(uint256 indexed id, address indexed payer, uint256 amount, uint256 fundedTotal);
    event EscrowActivated(uint256 indexed id);
    event Released(uint256 indexed id, address indexed payee, uint256 amount, uint256 releasedTotal);
    event EscrowCompleted(uint256 indexed id);
    event Cancelled(uint256 indexed id, address indexed payer);
    event Refunded(uint256 indexed id, address indexed payer, uint256 amount);

    function setUp() public {
        payer = vm.addr(payerKey);
        payee = vm.addr(payeeKey);
        token = new MockUSD8();
        escrow = new EscrowPay(address(token));
        token.mint(payer, 10_000_000_000); // 10,000 tUSD8
        deadline = block.timestamp + 7 days;
        vm.prank(payer);
        token.approve(address(escrow), type(uint256).max);
    }

    function _create() internal returns (uint256 id) {
        vm.prank(payer);
        id = escrow.createEscrow(payee, AMOUNT, deadline, "Landing page build");
    }

    function _fundFull(uint256 id) internal {
        vm.prank(payer);
        escrow.fund(id, AMOUNT);
    }

    // ---- create ----

    function testCreateEscrow() public {
        vm.expectEmit(true, true, true, true);
        emit EscrowCreated(0, payer, payee, AMOUNT, deadline, "Landing page build");
        vm.prank(payer);
        uint256 id = escrow.createEscrow(payee, AMOUNT, deadline, "Landing page build");
        assertEq(id, 0);

        EscrowPay.Escrow memory e = escrow.getEscrow(0);
        assertEq(e.payer, payer);
        assertEq(e.payee, payee);
        assertEq(e.amount, AMOUNT);
        assertEq(e.funded, 0);
        assertEq(e.released, 0);
        assertEq(e.deadline, deadline);
        assertEq(uint256(e.status), uint256(EscrowPay.Status.Created));
        assertEq(escrow.escrowCount(), 1);
    }

    function testCreateReverts() public {
        vm.prank(payer);
        vm.expectRevert(EscrowPay.ZeroAddress.selector);
        escrow.createEscrow(address(0), AMOUNT, deadline, "x");

        vm.prank(payer);
        vm.expectRevert(EscrowPay.SelfPayment.selector);
        escrow.createEscrow(payer, AMOUNT, deadline, "x");

        vm.prank(payer);
        vm.expectRevert(EscrowPay.ZeroAmount.selector);
        escrow.createEscrow(payee, 0, deadline, "x");

        vm.prank(payer);
        vm.expectRevert(EscrowPay.DeadlineInPast.selector);
        escrow.createEscrow(payee, AMOUNT, block.timestamp, "x");
    }

    function testCreateRejectsEscrowAsPayee() public {
        // Paying the escrow contract itself would trap released funds
        // (review finding 3): release would transfer to self and mark
        // the escrow Completed while the balance never leaves.
        vm.prank(payer);
        vm.expectRevert(EscrowPay.InvalidPayee.selector);
        escrow.createEscrow(address(escrow), AMOUNT, deadline, "x");
    }

    // ---- fund ----

    function testFundPartialThenFull() public {
        uint256 id = _create();
        vm.prank(payer);
        escrow.fund(id, 40_000_000);
        assertEq(escrow.getEscrow(id).funded, 40_000_000);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Created));
        assertEq(escrow.remainingToFund(id), 60_000_000);

        vm.expectEmit(true, true, false, true);
        emit Funded(id, payer, 60_000_000, AMOUNT);
        vm.prank(payer);
        escrow.fund(id, 60_000_000);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Active));
        assertEq(token.balanceOf(address(escrow)), AMOUNT);
    }

    function testFundReverts() public {
        uint256 id = _create();

        vm.prank(payee);
        vm.expectRevert(EscrowPay.NotPayer.selector);
        escrow.fund(id, 1);

        vm.prank(payer);
        vm.expectRevert(EscrowPay.ZeroAmount.selector);
        escrow.fund(id, 0);

        vm.prank(payer);
        vm.expectRevert(EscrowPay.OverFund.selector);
        escrow.fund(id, AMOUNT + 1);

        _fundFull(id);
        vm.prank(payer);
        vm.expectRevert(EscrowPay.OverFund.selector);
        escrow.fund(id, 1);
    }

    function testFundWithPermit() public {
        uint256 id = _create();
        // Start from ZERO allowance: the permit itself must authorize the
        // funding — otherwise a pre-approved allowance would mask a broken
        // or no-op permit (review finding 5).
        vm.prank(payer);
        token.approve(address(escrow), 0);
        uint256 nonceBefore = token.nonces(payer);
        uint256 permitDeadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(payerKey, address(token), payer, address(escrow), AMOUNT, permitDeadline);

        vm.prank(payer);
        escrow.fundWithPermit(id, AMOUNT, permitDeadline, v, r, s);

        assertEq(token.nonces(payer), nonceBefore + 1, "permit nonce must advance exactly once");
        assertEq(token.allowance(payer, address(escrow)), 0, "permit allowance must be fully consumed");
        assertEq(escrow.getEscrow(id).funded, AMOUNT);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Active));
        assertEq(token.balanceOf(address(escrow)), AMOUNT);
    }

    function testFundWithPermitExpiredSignatureReverts() public {
        uint256 id = _create();
        // Revoke the fixture's max approval first: with try/catch, a failed
        // permit falls through to _fund, which must then fail on allowance —
        // otherwise the expired signature would be silently bypassed.
        vm.prank(payer);
        token.approve(address(escrow), 0);
        uint256 permitDeadline = block.timestamp - 1; // already expired
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(payerKey, address(token), payer, address(escrow), AMOUNT, permitDeadline);
        vm.prank(payer);
        vm.expectRevert();
        escrow.fundWithPermit(id, AMOUNT, permitDeadline, v, r, s);
        assertEq(escrow.getEscrow(id).funded, 0);
    }

    // ---- permit regressions (review findings 1, 2, 5) ----

    function testFundWithPermitFrontRunByThirdParty() public {
        uint256 id = _create();
        vm.prank(payer);
        token.approve(address(escrow), 0);
        uint256 permitDeadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(payerKey, address(token), payer, address(escrow), AMOUNT, permitDeadline);

        // Anyone can submit the signature to the token first: it sets exactly
        // the allowance fundWithPermit needs. The payer's call must still work.
        vm.prank(address(0xBAD));
        token.permit(payer, address(escrow), AMOUNT, permitDeadline, v, r, s);
        assertEq(token.nonces(payer), 1);
        assertEq(token.allowance(payer, address(escrow)), AMOUNT);

        vm.prank(payer);
        escrow.fundWithPermit(id, AMOUNT, permitDeadline, v, r, s);
        assertEq(escrow.getEscrow(id).funded, AMOUNT);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Active));
    }

    function testFundWithPermitReplayReverts() public {
        uint256 id = _create();
        vm.prank(payer);
        token.approve(address(escrow), 0);
        uint256 permitDeadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) =
            _signPermit(payerKey, address(token), payer, address(escrow), 40_000_000, permitDeadline);

        vm.prank(payer);
        escrow.fundWithPermit(id, 40_000_000, permitDeadline, v, r, s);
        assertEq(escrow.getEscrow(id).funded, 40_000_000);

        // Same signature again: the permit fails (nonce used) and the
        // allowance is already spent, so transferFrom must revert.
        vm.prank(payer);
        vm.expectRevert();
        escrow.fundWithPermit(id, 40_000_000, permitDeadline, v, r, s);
        assertEq(escrow.getEscrow(id).funded, 40_000_000);
    }

    function testFundWithPermitWrongSignerReverts() public {
        uint256 id = _create();
        vm.prank(payer);
        token.approve(address(escrow), 0);
        uint256 permitDeadline = block.timestamp + 1 hours;
        // Signed with the PAYEE's key, not the payer's.
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(payeeKey, address(token), payer, address(escrow), AMOUNT, permitDeadline);
        vm.prank(payer);
        vm.expectRevert();
        escrow.fundWithPermit(id, AMOUNT, permitDeadline, v, r, s);
        assertEq(escrow.getEscrow(id).funded, 0);
    }

    function testFundWithFeeTokenReverts() public {
        FeeToken fee = new FeeToken();
        EscrowPay escrowFee = new EscrowPay(address(fee));
        fee.mint(payer, AMOUNT);
        vm.prank(payer);
        fee.approve(address(escrowFee), AMOUNT);
        vm.prank(payer);
        uint256 id = escrowFee.createEscrow(payee, AMOUNT, deadline, "fee token");
        // The token keeps 10%: the contract receives 90, not 100.
        vm.prank(payer);
        vm.expectRevert(EscrowPay.TokenTransferMismatch.selector);
        escrowFee.fund(id, AMOUNT);
        assertEq(escrowFee.getEscrow(id).funded, 0);
        assertEq(fee.balanceOf(address(escrowFee)), 0);
    }

    function _signPermit(uint256 key, address tokenAddr, address owner, address spender, uint256 value, uint256 pDeadline)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        bytes32 domainSeparator = IERC20Permit(tokenAddr).DOMAIN_SEPARATOR();
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                owner,
                spender,
                value,
                IERC20Permit(tokenAddr).nonces(owner),
                pDeadline
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
        (v, r, s) = vm.sign(key, digest);
    }

    // ---- release ----

    function testReleasePartialThenAll() public {
        uint256 id = _create();
        _fundFull(id);

        vm.prank(payer);
        escrow.release(id, 30_000_000);
        assertEq(token.balanceOf(payee), 30_000_000);
        assertEq(escrow.getEscrow(id).released, 30_000_000);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Active));
        assertEq(escrow.unreleased(id), 70_000_000);

        vm.expectEmit(true, true, false, true);
        emit Released(id, payee, 70_000_000, AMOUNT);
        vm.prank(payer);
        escrow.releaseAll(id);
        assertEq(token.balanceOf(payee), AMOUNT);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Completed));
    }

    function testReleaseReverts() public {
        uint256 id = _create();

        vm.prank(payer);
        vm.expectRevert(EscrowPay.NotActive.selector);
        escrow.release(id, 1); // not funded yet

        _fundFull(id);

        vm.prank(payee);
        vm.expectRevert(EscrowPay.NotPayer.selector);
        escrow.release(id, 1);

        vm.prank(payer);
        vm.expectRevert(EscrowPay.ZeroAmount.selector);
        escrow.release(id, 0);

        vm.prank(payer);
        vm.expectRevert(EscrowPay.OverRelease.selector);
        escrow.release(id, AMOUNT + 1);

        vm.prank(payer);
        escrow.release(id, AMOUNT);
        vm.prank(payer);
        vm.expectRevert(EscrowPay.NotActive.selector);
        escrow.release(id, 1); // completed
    }

    function testFuzzReleaseNeverExceedsFunded(uint96 rawAmount) public {
        uint256 id = _create();
        _fundFull(id);
        uint256 amount = uint256(rawAmount) % (AMOUNT + 1);
        if (amount == 0) {
            vm.prank(payer);
            vm.expectRevert(EscrowPay.ZeroAmount.selector);
            escrow.release(id, 0);
            return;
        }
        vm.prank(payer);
        escrow.release(id, amount);
        assertLe(escrow.getEscrow(id).released, AMOUNT);
        assertEq(token.balanceOf(payee), amount);
    }

    // ---- cancel / refund ----

    function testCancelUnfunded() public {
        uint256 id = _create();
        vm.prank(payer);
        escrow.cancel(id);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Cancelled));
        assertEq(token.balanceOf(payer), 10_000_000_000);
    }

    function testCancelPartiallyFundedRefunds() public {
        uint256 id = _create();
        vm.prank(payer);
        escrow.fund(id, 40_000_000);
        uint256 before = token.balanceOf(payer);
        vm.prank(payer);
        escrow.cancel(id);
        assertEq(token.balanceOf(payer), before + 40_000_000);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Cancelled));
    }

    function testCancelAfterReleaseReverts() public {
        uint256 id = _create();
        _fundFull(id);
        vm.prank(payer);
        escrow.release(id, 10_000_000);
        vm.prank(payer);
        vm.expectRevert(EscrowPay.AlreadyReleased.selector);
        escrow.cancel(id);
    }

    function testRefundBeforeDeadlineReverts() public {
        uint256 id = _create();
        _fundFull(id);
        vm.prank(payee);
        vm.expectRevert(EscrowPay.NotRefundable.selector);
        escrow.refund(id);
    }

    function testRefundAfterDeadline() public {
        uint256 id = _create();
        _fundFull(id);
        vm.warp(deadline + 1);
        uint256 before = token.balanceOf(payer);
        vm.prank(payee); // anyone may trigger the refund
        escrow.refund(id);
        assertEq(token.balanceOf(payer), before + AMOUNT);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Refunded));
    }

    function testRefundAfterPartialRelease() public {
        uint256 id = _create();
        _fundFull(id);
        vm.prank(payer);
        escrow.release(id, 30_000_000);
        vm.warp(deadline + 1);
        vm.prank(payer);
        escrow.refund(id);
        assertEq(token.balanceOf(payer), 10_000_000_000 - AMOUNT + 70_000_000);
        assertEq(token.balanceOf(payee), 30_000_000);
    }

    // ---- reentrancy guard ----

    function testReentrancyOnFundBlocked() public {
        AttackToken attack = new AttackToken();
        EscrowPay escrow2 = new EscrowPay(address(attack));
        attack.mint(payer, 10_000_000_000);
        vm.prank(payer);
        attack.approve(address(escrow2), type(uint256).max);

        vm.prank(payer);
        uint256 id = escrow2.createEscrow(payee, AMOUNT, deadline, "attack fund");
        attack.setTarget(address(escrow2), id, 1);

        vm.prank(payer);
        escrow2.fund(id, AMOUNT);

        assertTrue(attack.attacked(), "attack never attempted");
        assertEq(attack.lastError(), abi.encodeWithSelector(EscrowPay.Reentrancy.selector));
        assertEq(escrow2.getEscrow(id).funded, AMOUNT, "guard failed: double-funded");
    }

    function testReentrancyOnReleaseBlocked() public {
        AttackToken attack = new AttackToken();
        EscrowPay escrow2 = new EscrowPay(address(attack));
        attack.mint(payer, 10_000_000_000);
        vm.prank(payer);
        attack.approve(address(escrow2), type(uint256).max);

        vm.prank(payer);
        uint256 id = escrow2.createEscrow(payee, AMOUNT, deadline, "attack release");
        attack.setTarget(address(escrow2), id, 2);

        vm.prank(payer);
        escrow2.fund(id, AMOUNT);
        vm.prank(payer);
        escrow2.release(id, 10_000_000);

        assertTrue(attack.attacked(), "attack never attempted");
        assertEq(attack.lastError(), abi.encodeWithSelector(EscrowPay.Reentrancy.selector));
        assertEq(escrow2.getEscrow(id).released, 10_000_000, "guard failed: double-released");
    }

    // ---- terminal-state getters, deadline edges, invariants (review findings 4, 6) ----

    function testTerminalGettersReturnZero() public {
        // Cancel case: history is preserved, availability getters go to 0.
        uint256 id = _create();
        vm.prank(payer);
        escrow.fund(id, 40_000_000);
        vm.prank(payer);
        escrow.cancel(id);
        assertEq(escrow.getEscrow(id).funded, 40_000_000, "history must be preserved");
        assertEq(escrow.unreleased(id), 0, "cancelled escrow holds nothing");
        assertEq(escrow.remainingToFund(id), 0, "cancelled escrow cannot be funded");
        assertEq(token.balanceOf(address(escrow)), 0);

        // Completed case.
        uint256 id2 = _create();
        _fundFull(id2);
        vm.prank(payer);
        escrow.releaseAll(id2);
        assertEq(escrow.unreleased(id2), 0);
        assertEq(escrow.remainingToFund(id2), 0);

        // Refunded case.
        uint256 id3 = _create();
        _fundFull(id3);
        vm.warp(deadline + 1);
        escrow.refund(id3);
        assertEq(escrow.unreleased(id3), 0);
        assertEq(escrow.remainingToFund(id3), 0);
    }

    function testRefundAtExactDeadlineReverts() public {
        uint256 id = _create();
        _fundFull(id);
        vm.warp(deadline); // exactly at the deadline: not yet refundable
        vm.expectRevert(EscrowPay.NotRefundable.selector);
        escrow.refund(id);
        vm.warp(deadline + 1);
        escrow.refund(id);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Refunded));
    }

    function testReleaseAfterDeadlineBeforeRefund() public {
        // Documented deadline race: after the deadline, a release still
        // succeeds if no refund has executed yet; the refund then fails.
        uint256 id = _create();
        _fundFull(id);
        vm.warp(deadline + 1);
        vm.prank(payer);
        escrow.releaseAll(id);
        assertEq(token.balanceOf(payee), AMOUNT);
        vm.expectRevert(EscrowPay.NotActive.selector);
        escrow.refund(id);
    }

    function testTerminalStateRepeatsRevert() public {
        uint256 id = _create();
        vm.prank(payer);
        escrow.cancel(id);
        vm.prank(payer);
        vm.expectRevert(EscrowPay.NotActive.selector);
        escrow.fund(id, 1); // cannot fund a cancelled escrow
        vm.prank(payer);
        vm.expectRevert(EscrowPay.NotActive.selector);
        escrow.cancel(id); // cannot cancel twice

        uint256 id2 = _create();
        _fundFull(id2);
        // Create id3 BEFORE warping: after the warp, `deadline` is in the past
        // and createEscrow would (correctly) revert with DeadlineInPast.
        uint256 id3 = _create();
        _fundFull(id3);
        vm.warp(deadline + 1);
        escrow.refund(id2);
        vm.prank(payer);
        vm.expectRevert(EscrowPay.NotActive.selector);
        escrow.cancel(id2); // cannot cancel a refunded escrow

        vm.prank(payer);
        escrow.releaseAll(id3);
        vm.expectRevert(EscrowPay.NotActive.selector);
        escrow.refund(id3); // cannot refund a completed escrow
    }

    function testUnauthorizedCallsRevert() public {
        uint256 id = _create();
        vm.prank(payee);
        vm.expectRevert(EscrowPay.NotPayer.selector);
        escrow.fundWithPermit(id, 1, block.timestamp + 1 hours, 0, bytes32(0), bytes32(0));
        _fundFull(id);
        vm.prank(payee);
        vm.expectRevert(EscrowPay.NotPayer.selector);
        escrow.releaseAll(id);
        vm.prank(payee);
        vm.expectRevert(EscrowPay.NotPayer.selector);
        escrow.cancel(id);
    }

    function testMultiEscrowInvariant() public {
        // Two escrows share one contract balance: the contract must always
        // hold exactly the sum of unreleased balances.
        uint256 id0 = _create();
        vm.prank(payer);
        uint256 id1 = escrow.createEscrow(payee, AMOUNT, deadline, "second job");
        _fundFull(id0);
        vm.prank(payer);
        escrow.fund(id1, 40_000_000);
        vm.prank(payer);
        escrow.release(id0, 30_000_000);

        EscrowPay.Escrow memory e0 = escrow.getEscrow(id0);
        EscrowPay.Escrow memory e1 = escrow.getEscrow(id1);
        assertLe(e0.released, e0.funded);
        assertLe(e0.funded, e0.amount);
        assertLe(e1.released, e1.funded);
        assertLe(e1.funded, e1.amount);
        assertEq(
            token.balanceOf(address(escrow)),
            (e0.funded - e0.released) + (e1.funded - e1.released),
            "contract must hold exactly the outstanding liabilities"
        );
        assertEq(token.balanceOf(address(escrow)), 70_000_000 + 40_000_000);
    }

    function testFuzzTwoReleasesNeverExceedFunded(uint96 rawA, uint96 rawB) public {
        uint256 id = _create();
        _fundFull(id);
        uint256 a = uint256(rawA) % (AMOUNT + 1);
        uint256 b = uint256(rawB) % (AMOUNT + 1);
        if (a == 0 || b == 0) return; // zero-amount releases are covered elsewhere
        if (a + b > AMOUNT) {
            vm.prank(payer);
            escrow.release(id, a);
            vm.prank(payer);
            if (a == AMOUNT) {
                // First release completed the escrow (released == funded), so
                // the second release hits the status guard before the amount
                // guard: NotActive, not OverRelease. Released stays AMOUNT.
                vm.expectRevert(EscrowPay.NotActive.selector);
                escrow.release(id, b);
                assertEq(escrow.getEscrow(id).released, AMOUNT);
            } else {
                vm.expectRevert(EscrowPay.OverRelease.selector);
                escrow.release(id, b);
                assertEq(escrow.getEscrow(id).released, a);
            }
            return;
        }
        vm.prank(payer);
        escrow.release(id, a);
        vm.prank(payer);
        escrow.release(id, b);
        assertEq(escrow.getEscrow(id).released, a + b);
        assertEq(token.balanceOf(payee), a + b);
        assertEq(token.balanceOf(address(escrow)), AMOUNT - (a + b));
    }

    function testCrossFunctionReentrancyDuringFundBlocked() public {
        // Attack: while fund() pulls tokens for escrow B, the token tries
        // release() on the already-funded escrow A. The guard must stop it.
        AttackToken attack = new AttackToken();
        EscrowPay escrow2 = new EscrowPay(address(attack));
        attack.mint(payer, 10_000_000_000);
        vm.prank(payer);
        attack.approve(address(escrow2), type(uint256).max);

        vm.prank(payer);
        uint256 idA = escrow2.createEscrow(payee, AMOUNT, deadline, "escrow A");
        vm.prank(payer);
        escrow2.fund(idA, AMOUNT); // mode 0: no attack during setup
        vm.prank(payer);
        uint256 idB = escrow2.createEscrow(payee, AMOUNT, deadline, "escrow B");
        attack.setTarget(address(escrow2), idB, 5);
        attack.setSecondTarget(idA);

        vm.prank(payer);
        escrow2.fund(idB, AMOUNT);

        assertTrue(attack.attacked(), "cross-function attack never attempted");
        assertEq(attack.lastError(), abi.encodeWithSelector(EscrowPay.Reentrancy.selector));
        assertEq(escrow2.getEscrow(idA).released, 0, "guard failed: cross-escrow release slipped through");
        assertEq(escrow2.getEscrow(idB).funded, AMOUNT);
    }

    function testCrossFunctionReentrancyDuringReleaseBlocked() public {
        // Attack: while release() pays escrow A, the token tries fund() on
        // the unfunded escrow B. The guard must stop it.
        AttackToken attack = new AttackToken();
        EscrowPay escrow2 = new EscrowPay(address(attack));
        attack.mint(payer, 10_000_000_000);
        vm.prank(payer);
        attack.approve(address(escrow2), type(uint256).max);

        vm.prank(payer);
        uint256 idA = escrow2.createEscrow(payee, AMOUNT, deadline, "escrow A");
        vm.prank(payer);
        escrow2.fund(idA, AMOUNT);
        vm.prank(payer);
        uint256 idB = escrow2.createEscrow(payee, AMOUNT, deadline, "escrow B");
        attack.setTarget(address(escrow2), idA, 6);
        attack.setSecondTarget(idB);

        vm.prank(payer);
        escrow2.release(idA, 10_000_000);

        assertTrue(attack.attacked(), "cross-function attack never attempted");
        assertEq(attack.lastError(), abi.encodeWithSelector(EscrowPay.Reentrancy.selector));
        assertEq(escrow2.getEscrow(idA).released, 10_000_000);
        assertEq(escrow2.getEscrow(idB).funded, 0, "guard failed: cross-escrow funding slipped through");
    }
}
