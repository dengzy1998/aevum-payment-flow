#!/usr/bin/env bash
# Local end-to-end smoke test: anvil (Shanghai rules, like Aevum) -> DeployLocal
# -> mint -> create -> approve -> fund -> release 30 -> releaseAll -> verify.
# Usage: bash examples/smoke-local.sh   (run from the repo root)
set -euo pipefail

export PATH="$HOME/.foundry/bin:$PATH"
RPC=http://127.0.0.1:8545
# anvil default accounts (test keys only — never real money). The key is derived
# from anvil's public default mnemonic, so no key material lives in this repo.
KEY0=$(cast wallet private-key --mnemonic "test test test test test test test test test test test junk" --mnemonic-index 0)
PAYER=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
PAYEE=0x70997970C51812dc3A010C7d01b50e0d17dc79C8

anvil --hardfork shanghai --port 8545 > /tmp/aevum-anvil-smoke.log 2>&1 &
ANVIL_PID=$!
trap 'kill $ANVIL_PID 2>/dev/null || true' EXIT
sleep 2

forge script contracts/script/DeployLocal.s.sol --rpc-url $RPC --private-key $KEY0 --broadcast > /tmp/aevum-deploy-smoke.log 2>&1
TOKEN=$(python3 -c "import json; d=json.load(open('broadcast/DeployLocal.s.sol/31337/run-latest.json')); print([c['contractAddress'] for c in d['transactions'] if c['contractName']=='MockUSD8'][0])")
ESCROW=$(python3 -c "import json; d=json.load(open('broadcast/DeployLocal.s.sol/31337/run-latest.json')); print([c['contractAddress'] for c in d['transactions'] if c['contractName']=='EscrowPay'][0])")
echo "token=$TOKEN escrow=$ESCROW"

cast send "$TOKEN" "mint(address,uint256)" "$PAYER" 10000000000 --private-key "$KEY0" --rpc-url $RPC > /dev/null
DEADLINE=$(( $(date +%s) + 7*24*3600 ))
cast send "$ESCROW" "createEscrow(address,uint256,uint256,string)" "$PAYEE" 100000000 "$DEADLINE" "Smoke test: logo design" --private-key "$KEY0" --rpc-url $RPC > /dev/null
cast send "$TOKEN" "approve(address,uint256)" "$ESCROW" 115792089237316195423570985008687907853269984665640564039457584007913129639935 --private-key "$KEY0" --rpc-url $RPC > /dev/null
cast send "$ESCROW" "fund(uint256,uint256)" 0 100000000 --private-key "$KEY0" --rpc-url $RPC > /dev/null
cast send "$ESCROW" "release(uint256,uint256)" 0 30000000 --private-key "$KEY0" --rpc-url $RPC > /dev/null
cast send "$ESCROW" "releaseAll(uint256)" 0 --private-key "$KEY0" --rpc-url $RPC > /dev/null

# Verify: escrow 0 is Completed (status 2, last tuple field), funded == released
# == 100 tUSD8, unreleased == 0, contract holds 0, payee holds 100 tUSD8.
ESCROW_STATE=$(cast call "$ESCROW" "getEscrow(uint256)" 0 --rpc-url $RPC)
# cast returns raw ABI hex for the struct: word 0 is the tuple offset, words
# 1-8 are (payer, payee, amount, funded, released, deadline, memo offset,
# status) — status is word 8 (0-based).
STATUS=$(python3 -c "h='$ESCROW_STATE'[2:]; print(int(h[8*64:9*64], 16))")
UNRELEASED=$(cast call "$ESCROW" "unreleased(uint256)" 0 --rpc-url $RPC | python3 -c "import sys; print(int(sys.stdin.read().strip(), 16))")
REMAINING=$(cast call "$ESCROW" "remainingToFund(uint256)" 0 --rpc-url $RPC | python3 -c "import sys; print(int(sys.stdin.read().strip(), 16))")
CONTRACT_BAL=$(cast call "$TOKEN" "balanceOf(address)" "$ESCROW" --rpc-url $RPC | python3 -c "import sys; print(int(sys.stdin.read().strip(), 16))")
PAYEE_BAL=$(cast call "$TOKEN" "balanceOf(address)" "$PAYEE" --rpc-url $RPC | python3 -c "import sys; print(int(sys.stdin.read().strip(), 16))")
echo "escrow0 status=$STATUS unreleased=$UNRELEASED remaining=$REMAINING contractBal=$CONTRACT_BAL payeeBal=$PAYEE_BAL"
[ "$STATUS" = "2" ] || { echo "FAIL: escrow status != Completed(2)"; exit 1; }
[ "$UNRELEASED" = "0" ] || { echo "FAIL: unreleased != 0"; exit 1; }
[ "$REMAINING" = "0" ] || { echo "FAIL: remainingToFund != 0"; exit 1; }
[ "$CONTRACT_BAL" = "0" ] || { echo "FAIL: contract still holds tokens"; exit 1; }
[ "$PAYEE_BAL" = "100000000" ] || { echo "FAIL: payee balance != 100000000"; exit 1; }
echo "SMOKE OK: escrow Completed, payee received 100 tUSD8 (100000000 base units)"
