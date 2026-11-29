// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {EscrowPay, IERC20, IERC20Permit} from "../src/EscrowPay.sol";

/// @notice Fork tests against the REAL tUSD8 on Aevum testnet (chain 44005).
///         Skipped by default (no AEVUM_RPC_URL set). Run explicitly:
///         AEVUM_RPC_URL=https://rpc-test.qday.info forge test --match-contract EscrowPayForkTest
///         Fork is pinned to block 4401231 (observed live 2026-11-29).
interface IERC20Metadata {
    function decimals() external view returns (uint8);
}

contract EscrowPayForkTest is Test {
    address constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;
    uint256 constant FORK_BLOCK = 4401231; // observed live 2026-11-29

    EscrowPay escrow;
    uint256 payerKey = 0xF0A7;
    uint256 payeeKey = 0xBEEF;
    address payer;
    address payee;

    uint256 constant AMOUNT = 5_000_000; // 5 tUSD8 — the Discord faucet amount
    uint256 deadline;

    function setUp() public {
        string memory rpc = vm.envOr("AEVUM_RPC_URL", string(""));
        if (bytes(rpc).length == 0) vm.skip(true);
        vm.createSelectFork(rpc, FORK_BLOCK);
        assertEq(block.chainid, 44005, "fork must be Aevum testnet");
        assertGt(TUSD8.code.length, 0, "tUSD8 must exist at the pinned block");
        assertEq(IERC20Metadata(TUSD8).decimals(), 6, "tUSD8 must be 6 decimals");
        payer = vm.addr(payerKey);
        payee = vm.addr(payeeKey);
        escrow = new EscrowPay(TUSD8);
        deadline = block.timestamp + 7 days;

        // Give the payer real tUSD8 on the fork (faucet-sized balance).
        deal(TUSD8, payer, 5_000_000);
        vm.prank(payer);
        IERC20(TUSD8).approve(address(escrow), type(uint256).max);
    }

    function testForkEndToEndRealTusd8() public {
        vm.prank(payer);
        uint256 id = escrow.createEscrow(payee, AMOUNT, deadline, "Fork test: logo design");

        vm.prank(payer);
        escrow.fund(id, AMOUNT);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Active));
        assertEq(IERC20(TUSD8).balanceOf(address(escrow)), AMOUNT);

        vm.prank(payer);
        escrow.release(id, 2_000_000);
        assertEq(IERC20(TUSD8).balanceOf(payee), 2_000_000);

        vm.prank(payer);
        escrow.releaseAll(id);
        assertEq(IERC20(TUSD8).balanceOf(payee), AMOUNT);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Completed));
    }

    function testForkPermitRealTusd8() public {
        vm.prank(payer);
        uint256 id = escrow.createEscrow(payee, AMOUNT, deadline, "Fork test: permit funding");

        // Zero allowance: the REAL tUSD8 permit must authorize the funding.
        vm.prank(payer);
        IERC20(TUSD8).approve(address(escrow), 0);
        uint256 nonceBefore = IERC20Permit(TUSD8).nonces(payer);

        uint256 permitDeadline = block.timestamp + 1 hours;
        bytes32 domainSeparator = IERC20Permit(TUSD8).DOMAIN_SEPARATOR();
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                payer,
                address(escrow),
                AMOUNT,
                IERC20Permit(TUSD8).nonces(payer),
                permitDeadline
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(payerKey, digest);

        vm.prank(payer);
        escrow.fundWithPermit(id, AMOUNT, permitDeadline, v, r, s);
        assertEq(IERC20Permit(TUSD8).nonces(payer), nonceBefore + 1, "real permit nonce must advance");
        assertEq(IERC20(TUSD8).allowance(payer, address(escrow)), 0, "real permit allowance must be consumed");
        assertEq(escrow.getEscrow(id).funded, AMOUNT);
        assertEq(uint256(escrow.getEscrow(id).status), uint256(EscrowPay.Status.Active));
    }
}
