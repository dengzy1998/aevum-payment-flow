#!/usr/bin/env bash
# EscrowPay CLI demo on Aevum testnet (chain 44005) using cast.
# Requires: RPC_URL, PRIVATE_KEY (TEST wallet only), ESCROW (deployed address).
# Aevum uses legacy (type-0) transactions: every send passes --legacy.
set -euo pipefail
: "${RPC_URL:?set RPC_URL, e.g. https://rpc-test.qday.info}"
: "${PRIVATE_KEY:?set PRIVATE_KEY of a TEST wallet funded from faucet.qday.info}"
: "${ESCROW:?set ESCROW to the deployed EscrowPay address}"

TUSD8=0x456569838f1d43009A91ebA4263147Afd7233483
ME=$(cast wallet address --private-key "$PRIVATE_KEY")
PAYEE=${PAYEE:-0x000000000000000000000000000000000000dEaD}
AMOUNT=${AMOUNT:-100000000}   # 100 tUSD8 (6 decimals)
RELEASE1=${RELEASE1:-30000000}  # first milestone release (base units)
DEADLINE=$(( $(date +%s) + 7*86400 ))

echo "== EscrowPay demo =="
echo "payer : $ME"
echo "payee : $PAYEE"
echo "escrow: $ESCROW"
echo "tUSD8 balance: $(cast call --rpc-url "$RPC_URL" "$TUSD8" "balanceOf(address)(uint256)" "$ME")"

echo "== 1. create escrow ($AMOUNT base units, deadline $DEADLINE) =="
cast send --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --legacy "$ESCROW" \
  "createEscrow(address,uint256,uint256,string)(uint256)" "$PAYEE" "$AMOUNT" "$DEADLINE" "CLI demo: logo design"

echo "== 2. approve + fund =="
cast send --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --legacy "$TUSD8" \
  "approve(address,uint256)(bool)" "$ESCROW" "$AMOUNT"
cast send --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --legacy "$ESCROW" \
  "fund(uint256,uint256)" 0 "$AMOUNT"

echo "== 3. release $RELEASE1 base units (milestone 1) =="
cast send --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --legacy "$ESCROW" \
  "release(uint256,uint256)" 0 "$RELEASE1"

echo "== 4. release the rest (milestone 2) =="
cast send --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --legacy "$ESCROW" \
  "releaseAll(uint256)" 0

echo "== 5. final state =="
cast call --rpc-url "$RPC_URL" "$ESCROW" \
  "getEscrow(uint256)(address,address,uint256,uint256,uint256,uint256,string,uint8)" 0
echo "payee tUSD8 balance: $(cast call --rpc-url "$RPC_URL" "$TUSD8" "balanceOf(address)(uint256)" "$PAYEE")"
echo "done — escrow 0 should be Completed."
