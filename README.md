# EscrowPay — Milestone escrow for work paid in tUSD8 on Aevum

**Aevum Builder Challenge #1** (DoraHacks `qday`, 16 Nov – 11 Dec 2026) · Track: **Other business payment tools**

Paying a freelancer — or an AI agent — for a deliverable is still trust-on-a-promise:
the payer fears paying for work that never arrives, the worker fears working for
money that never comes. EscrowPay puts the payment in a contract both sides can
see: the payer locks **tUSD8** (QDay's test stablecoin) for a job, releases it in
slices as milestones are accepted, and any unreleased balance is refundable after
the deadline. No one can move the money except through the rules in the contract.

- **One working payment flow:** create escrow → fund (approve, or one-tx EIP-2612
  permit) → release per milestone → refund after deadline if work stalls.
- **Live on Aevum testnet** (chain `44005`): contract address + explorer links below.
- **Interface:** a static web UI (MetaMask, no login, no server) + a `cast`
  command-line demo. Both talk to the same contract.
- **Tests:** 31 unit tests (incl. reentrancy-attack proofs and permit
  front-running regressions) + 2 fork tests against the real tUSD8. All
  green; fork tests are skipped by default without `AEVUM_RPC_URL`.

## Live deployment (Aevum testnet, chain 44005)

| Item | Value |
| --- | --- |
| EscrowPay contract | [`0x42227D4dE6e6E1C1dd72990fc24BAc3DfBF3D106`](https://explorer-test.qday.info/address/0x42227D4dE6e6E1C1dd72990fc24BAc3DfBF3D106) |
| Deploy tx | [`0xd8e43f3162a5f32c82825aac01ba3a91b982c0364152f83ddadebaed37f07560`](https://explorer-test.qday.info/tx/0xd8e43f3162a5f32c82825aac01ba3a91b982c0364152f83ddadebaed37f07560) (block 4414016) |
| tUSD8 | [`0x456569838f1d43009A91ebA4263147Afd7233483`](https://explorer-test.qday.info/address/0x456569838f1d43009A91ebA4263147Afd7233483) |
| RPC | `https://rpc-test.qday.info` |
| Explorer | `https://explorer-test.qday.info` |
| Demo UI | [GitHub Pages](https://dengzy1998.github.io/aevum-payment-flow/web/) — connect MetaMask, add the Aevum network from the page |
| Deployed from commit | [`5a6a6d5`](https://github.com/dengzy1998/aevum-payment-flow/commit/5a6a6d5) (2026-11-29) |
| End-to-end on testnet | escrow #0, 0.5 tUSD8: create [`0x7281a5d2…`](https://explorer-test.qday.info/tx/0x7281a5d21c8b875cd92b4f396dfc013022ab4309765e99ebc63cb0b9a56faac4) → fund [`0x5dd2eb20…`](https://explorer-test.qday.info/tx/0x5dd2eb2027592a0be72ee7e233e4bf5383389b985f40b71b3f0f482495dc61cf) → release 0.15 [`0x7c8ff543…`](https://explorer-test.qday.info/tx/0x7c8ff54338fd056650b163e702fe98dba0a8de027b0f9e2edb96d3e92683ea71) → releaseAll [`0x0734ace0…`](https://explorer-test.qday.info/tx/0x0734ace02ce30c0b8de74c931509b339c0d53e56990d4868cbb02bcea88906b9). Escrow Completed; payee received exactly 0.5 tUSD8; contract holds 0. |

## How it works

```
payer                          EscrowPay                          payee
  │  createEscrow(payee, amount, deadline, memo)                     │
  │ ───────────────────────────────────────────────────────────────>│
  │  fund()  ··· tUSD8 transferFrom ···  locked in contract         │
  │  ──────────── (or fundWithPermit: permit + fund in one tx) ────>│
  │  release(30%) ── milestone 1 accepted ──> tUSD8 ──────────────> │
  │  release(70%) ── milestone 2 accepted ──> tUSD8 ──────────────> │
  │  cancel() before any release ── full refund to payer            │
  │  refund() after deadline ── unreleased balance back to payer    │
```

Rules, enforced on-chain:

- Only the payer can fund, release, or cancel. Anyone can trigger a refund after
  the deadline, so funds never get stuck.
- An escrow activates only when fully funded; partial funding is allowed.
- Releases can never exceed what is funded; a completed escrow cannot be paid twice.
- Cancel is only possible before the first release; after that, the deadline refund
  is the exit.
- Reentrancy guard is storage-based (Aevum is a Shanghai EVM — no transient
  storage), and every state change happens before the token call.
- Every fund/release verifies the exact token amount moved (balance-delta
  check): a fee-on-transfer token reverts instead of creating phantom
  escrow balances. The deployed token is the verified exact-transfer tUSD8.
- After the deadline, a release and a refund race: whichever transaction
  lands first wins. A release after the deadline only succeeds if no refund
  has executed yet.

## Architecture

```
contracts/src/EscrowPay.sol   The escrow contract (single contract, no proxies).
contracts/src/MockUSD8.sol    TEST-ONLY 6-decimal permit token for local tests.
contracts/test/EscrowPay.t.sol      Unit tests incl. reentrancy-attack proofs.
contracts/test/EscrowPayFork.t.sol  Fork tests vs the real tUSD8 (pinned block 4401231; skipped without AEVUM_RPC_URL).
contracts/script/Deploy.s.sol      Deploy to Aevum testnet (keystore, --legacy).
contracts/script/DeployLocal.s.sol Deploy MockUSD8 + EscrowPay on local anvil.
web/                          Static demo UI (ethers v6 + MetaMask, no build step).
examples/demo.sh              cast CLI demo of the full flow on testnet.
examples/smoke-local.sh       Local end-to-end smoke test (anvil -> deploy -> full flow).
docs/PLAN.md                  Design decisions, file layout, deployment checklist.
docs/REVIEW-20261129.md       Xingchi security review (FIX-FIRST) + the fixes applied.
docs/review-xingchi.log       Full review transcript (gives the 7 findings in detail).
```

Tech: Solidity 0.8.26, Foundry, OpenZeppelin (ERC20 + EIP-2612 permit, used only
by the test mock), ethers v6 for the UI. EVM version is pinned to **Shanghai** —
Aevum has no Cancun opcodes, no WebSocket RPC, and a 1,000-block `eth_getLogs`
limit (the UI scans events in 1,000-block chunks).

## Run it locally

```bash
# 1. Tools: Foundry (forge/cast/anvil) + Node 22+
# 2. Install deps
forge install

# 3. Unit tests (no network)
forge test

# 4. Fork tests against the real tUSD8 (needs network)
AEVUM_RPC_URL=https://rpc-test.qday.info forge test --match-contract EscrowPayForkTest

# 5. Local demo chain (Shanghai rules, like Aevum)
anvil --hardfork shanghai
forge script contracts/script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8545 \
  --private-key <anvil's default account-0 key, printed at startup> --broadcast
```

## Deploy to Aevum testnet

```bash
# Test wallet only. Never use a real-money key.
cast wallet import aevum-deployer --interactive
# Fund it from the faucet: https://faucet.qday.info (or the QDay Discord /faucet)
forge script contracts/script/Deploy.s.sol --rpc-url https://rpc-test.qday.info \
  --account aevum-deployer --sender <your-address> --legacy --broadcast
```

Then put the deployed address in `web/config.js` (`escrowAddress`, `deployBlock`)
and serve `web/` (or enable GitHub Pages on this repo).

## CLI demo (testnet)

```bash
export RPC_URL=https://rpc-test.qday.info
export PRIVATE_KEY=0x...   # TEST wallet only — never a real-money key
export ESCROW=0x...        # deployed EscrowPay address
bash examples/demo.sh
```

A fresh run replays the same flow and economics on a **new** escrow — it
creates a new escrow ID with new transaction hashes; it does not reproduce
the recorded escrow #0 from the demo video. `demo.sh` resolves the new ID
from `escrowCount()`, so it re-runs cleanly. The video's terminal scene
shows the three setup exports (`RPC_URL`, `PRIVATE_KEY`, `ESCROW`) on
screen before the command; the full recorded log is
`examples/e2e-20261129.log`.

## Known limitations (honest notes)

- Prices live in the app, not the contract: the contract never decides what work
  is worth; the payer does, per escrow.
- `fundWithPermit` sets the allowance to exactly the funded amount (standard
  EIP-2612 semantics). If you already approved a larger allowance, use `fund()`.
- No dispute arbitration: after a partial release the only exit is the deadline
  refund. A v2 could add a mutually-agreed split.
- The contract is deployed only against the verified tUSD8
  (`0x456569838f1d43009A91ebA4263147Afd7233483`). It must not be pointed at
  an arbitrary token: funding/release verify exact amounts, but the design
  assumes a standard exact-transfer ERC-20 with EIP-2612 permit.
- The Aevum explorer's contract verification is not working yet (per QDay docs),
  so verification is by exact commit + address, not by the explorer's badge.

## References

- QDay Wiki — Network configuration: https://wiki.qday.info/Knowledge/technical/developer-guide/network-configuration/
- QDay official links & addresses: https://qday.io/official-links
- Aevum Starter Kit docs (reference only — no code reused): https://aevum-starter-kit.vercel.app/docs
- DoraHacks challenge page: https://dorahacks.io/hackathon/qday

## License

MIT — see [LICENSE](LICENSE). Built Nov–Dec 2026 for the Aevum Builder Challenge #1.
