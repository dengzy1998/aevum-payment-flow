# EscrowPay — design plan (Aevum Builder Challenge #1)

## Problem
Paying a freelancer or an AI agent for a deliverable is trust-on-a-promise.
The payer fears paying for work that never arrives; the worker fears working
for money that never comes. Stablecoins fix the money movement, not the trust.

## Chosen flow: milestone escrow in tUSD8
One contract, one payment flow, demoable end-to-end in under two minutes:

1. **Create** — payer agrees an escrow: payee, total amount, deadline, memo.
2. **Fund** — payer locks tUSD8 (`approve` + `fund`, or one-tx `fundWithPermit`
   via tUSD8's EIP-2612 permit). Partial funding allowed; activation at 100%.
3. **Release** — payer releases slices as milestones are accepted
   (`release` / `releaseAll`). Fully released → Completed.
4. **Exit** — `cancel` before any release (full refund); `refund` after the
   deadline returns the unreleased balance (callable by anyone).

## Why this track, not the kit's Checkout
The official starter kit already ships an invoice `Checkout.sol`, and at least
one competitor (RelayPay) ships batch/scheduled payments. A milestone escrow is
a different, real business tool (freelancer/agent work), it is not a kit clone,
and its state machine is small enough to test exhaustively and demo cleanly.
Track entered: **Other business payment tools**.

## Architecture
- Single contract `EscrowPay.sol`, no proxies, no admin keys, no upgrade path.
  Ownerless by design: every rule is enforced by caller + state, not by an owner.
- Token is an immutable constructor arg (tUSD8 on Aevum; MockUSD8 locally).
- Minimal external surface: only the ERC-20 calls the token exposes, plus
  `permit` for the gasless-ish funding path.
- Events are the receipt/audit trail (`EscrowCreated`, `Funded`,
  `EscrowActivated`, `Released`, `EscrowCompleted`, `Cancelled`, `Refunded`).
  The UI rebuilds the escrow list from events in 1,000-block chunks (Aevum's
  `eth_getLogs` limit).

## Aevum constraints respected
- **Shanghai EVM** (`evm_version = "shanghai"`): no `TSTORE`/`TLOAD`,
  no `MCOPY`, no blob opcodes. Reentrancy guard is storage-based. No
  OpenZeppelin `*Transient*` contracts anywhere (OZ is used only for the
  test mock's ERC20 + permit).
- **Legacy transactions** (`--legacy` in forge scripts, `type: 0` in cast).
- **No WebSocket RPC**: the UI polls over HTTPS; no `watchContractEvent`.
- **Explorer verification broken** (per QDay docs): submission proves the
  deployment with the contract address + exact commit + tx hashes instead.

## File layout
```
contracts/src/EscrowPay.sol          core contract
contracts/src/MockUSD8.sol          test-only mock token (6 dp + permit)
contracts/test/EscrowPay.t.sol      unit tests + reentrancy-attack proofs
contracts/test/EscrowPayFork.t.sol  fork tests vs real tUSD8 (opt-in)
contracts/script/Deploy.s.sol      testnet deploy (keystore)
contracts/script/DeployLocal.s.sol local deploy (anvil)
web/index.html + web/app.js + web/config.js   static demo UI (GitHub Pages)
examples/demo.sh                    cast CLI demo of the full flow
docs/PLAN.md                        this file
```

## Test plan
- Unit: create/fund/release/cancel/refund happy paths + every revert branch,
  partial funding, permit funding (+ expired signature), fuzz on release amounts.
- Attack tests: a malicious token that re-enters `fund()` / `release()` mid-call;
  the inner call must revert with `Reentrancy()` and state must be exact.
- Fork: the same end-to-end flow against the real tUSD8 on a local fork of
  Aevum (chain 44005), including a real EIP-2612 permit (domain name "tUSD8",
  version "2").

## Deployment checklist (Phase 2, after this run)
- [ ] Faucet: get tQDAY + tUSD8 for a fresh agent test wallet
      (web faucet faucet.qday.info, or QDay Discord `/faucet` — needs a Discord
      account; 1 tQDAY + 5 tUSD8, once per Discord account + once per address)
- [ ] DoraHacks registration confirmed (parallel browser task)
- [ ] Deploy EscrowPay to Aevum testnet via keystore + `--legacy`
- [ ] Record address + deploy tx + exact commit in README; verify code present via RPC
- [ ] Fill `web/config.js`, enable GitHub Pages, smoke-test the UI end-to-end
- [ ] Run `examples/demo.sh` on testnet, collect tx hashes for the submission
- [ ] Record a <3-min demo video; submit before Dec 11 08:00 UTC

## Open needs / blockers (for the parent agent)
- Testnet faucet access for the deployer wallet (no funds needed for Phase 1).
- DoraHacks registration confirmation (browser task running in parallel).
- Nothing else: no KYC, no payment, no personal wallets involved.

## Status — Phase 1 complete (2026-11-29)

- Repo public at https://github.com/dengzy1998/aevum-payment-flow, commit `b57bbbc`.
- Contract + 31 unit tests + 2 fork tests (real tUSD8, pinned block 4401231),
  all green; anvil smoke test green; Xingchi review FIX-FIRST addressed
  (see docs/REVIEW-20261129.md).
- NOT done yet (Phase 2): testnet deployment (needs faucet tQDAY + tUSD8 for
  a fresh agent test wallet), DoraHacks registration (parallel browser task),
  GitHub Pages for the demo UI, demo video, DoraHacks submission.
  Deadline Dec 11 16:00 CST.
