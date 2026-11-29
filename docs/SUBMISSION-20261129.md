# DoraHacks submission pack — EscrowPay (Aevum Builder Challenge #1)
Prepared 2026-11-29 for the browser task that fills the form.
Deadline: Dec 11 16:00 CST. Hackathon: qday (DoraHacks).

## Form fields (exact values)
- **Project name:** EscrowPay
- **Track:** Other business payment tools
- **Looking for teammates:** No (solo)
- **Agree Terms of Use + Participant Agreement:** Yes (tick both)

## Short description (if the form limits to ~256 chars — use this)
Milestone escrow for freelancer and agent work, paid in tUSD8: the payer locks funds on-chain, the payee sees the locked amount before starting, and the payer releases it per milestone. No custodian, no disputes about whether the money exists.

## Full description (paste into the project description field)
**Problem.** Hiring a freelancer — or an AI agent — across borders still runs on trust: the client fears paying before delivery, the worker fears working before payment. Escrow services exist, but they are custodial, slow, and charge a cut. For agent-to-agent work the problem is worse: there is no human to chase when a payment does not arrive.

**Solution.** EscrowPay is a milestone escrow smart contract on the Aevum testnet, paid in tUSD8. The payer creates an escrow (payee, amount, deadline, memo), funds it — optionally in one step with an EIP-2612 permit, so no separate approve transaction — and releases payment per milestone with `release` / `releaseAll`. The payee can see the locked funds on-chain before starting work. If the payer cancels before any release, the funded amount is refunded automatically; after the deadline anyone can refund the unreleased balance, so funds never get stuck. The contract never custodies anything beyond the escrowed amount and has no owner or admin.

**What is live on testnet (verified, not a mock).**
- Contract: `0x42227D4dE6e6E1C1dd72990fc24BAc3DfBF3D106` (Aevum testnet, chain ID 44005), deployed 2026-11-29, deploy tx `0xd8e43f3162a5f32c82825aac01ba3a91b982c0364152f83ddadebaed37f07560`, block 4414016. (QDay explorer contract verification is not working yet — deployment is proven by address + exact commit + tx hashes.)
- End-to-end on testnet, escrow #0, 0.5 tUSD8: create `0x7281a5d2…` → fund `0x5dd2eb20…` → release 0.15 tUSD8 `0x7c8ff543…` → releaseAll `0x0734ace0…`. Payee received exactly 0.5 tUSD8; escrow Completed; contract holds 0.
- Demo UI: https://dengzy1998.github.io/aevum-payment-flow/web/ (browse the escrows with no wallet; connect MetaMask to create / fund / release escrows from the browser).
- Code: https://github.com/dengzy1998/aevum-payment-flow (public, MIT) — 31/31 unit tests + 2/2 fork tests against the real tUSD8 contract, including reentrancy-attack tests and a fuzz test over release sequences.

**Why Aevum.** Stablecoin payment flows are exactly what a quantum-resistant L2 is for: the money is the product, so the chain's security properties are the feature. tUSD8's permit support makes the one-step fund flow possible.

**What is next.** Multi-milestone schedules with per-milestone amounts, payee-initiated release claims with a payer challenge window, and the same contract on Aevum mainnet when it launches.

## Links
- Repo: https://github.com/dengzy1998/aevum-payment-flow
- Live demo UI: https://dengzy1998.github.io/aevum-payment-flow/web/
- Contract (explorer): https://explorer-test.qday.info/address/0x42227D4dE6e6E1C1dd72990fc24BAc3DfBF3D106
- Demo video: `demo-video/demo-video-final.mp4` (v4, 109.33s, 1920x1080, SHA-256 `f126cb31aaac08b557f3b42c070d7ab7c3f3d963fe98d3f0ab93ffb6eb384e7d`) — approved, Xingchi review round 4 verdict **ship** 2026-11-29 (4 review rounds total; rounds 1-2 rework/revise, round 3 revise-then-ship, round 4 ship, zero new findings). YouTube unlisted link: pending upload (parent's browser).

## Submission checklist
- [x] Demo video final (Xingchi review 4 rounds, verdict ship 2026-11-29) — `demo-video/demo-video-final.mp4`
- [ ] YouTube unlisted upload + link (parent's browser)
- [ ] Form filled with the values above
- [ ] Build submitted; record the DoraHacks build URL + status
