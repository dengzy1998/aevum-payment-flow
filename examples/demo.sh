#!/usr/bin/env bash
# EscrowPay CLI demo on Aevum testnet (chain 44005) using cast.
# Requires: RPC_URL, PRIVATE_KEY (TEST wallet only), ESCROW (deployed address).
# Aevum uses legacy (type-0) transactions: every send passes --legacy.
# Recorded run (2026-11-29, examples/e2e-20261129.log):
#   AMOUNT=500000 RELEASE1=150000 MEMO="Landing page build" \
#   PAYEE=0xA1544c87Cc0da3F8e4b748451171d3F3259615Ed bash examples/demo.sh
# The script resolves the new escrow's ID from escrowCount() before creating
# it, so the same command re-runs cleanly against the same deployment
# (it creates the next escrow instead of reusing a completed one).
set -euo pipefail
: "${RPC_URL:?set RPC_URL, e.g. https://rpc-test.qday.info}"
: "${PRIVATE_KEY:?set PRIVATE_KEY of a TEST wallet funded from faucet.qday.info}"
: "${ESCROW:?set ESCROW to the deployed EscrowPay address}"

TUSD8=0x456569838f1d43009A91ebA4263147Afd7233483
ME=$(cast wallet address --private-key "$PRIVATE_KEY")
PAYEE=${PAYEE:-0x000000000000000000000000000000000000dEaD}
AMOUNT=${AMOUNT:-100000000}   # 100 tUSD8 (6 decimals)
RELEASE1=${RELEASE1:-30000000}  # first milestone release (base units)
MEMO=${MEMO:-"EscrowPay demo"}  # memo stored on-chain with the escrow
# Validate amounts BEFORE any transaction: positive decimal integers with
# 0 < RELEASE1 < AMOUNT. (RELEASE1 = AMOUNT would complete the escrow on the
# first release and make releaseAll revert; RELEASE1 = 0 reverts ZeroAmount
# after funding; non-integers must fail here, not mid-run.) Comparison is
# length-then-lexicographic, so it is exact for any uint256-sized value.
cmp_num() { # $1 vs $2: returns 0 equal, 1 greater, 2 less
  local a b
  a=$(printf '%s' "$1" | sed 's/^0*//'); b=$(printf '%s' "$2" | sed 's/^0*//')
  [ -z "$a" ] && a=0; [ -z "$b" ] && b=0
  if [ ${#a} -gt ${#b} ]; then return 1; fi
  if [ ${#a} -lt ${#b} ]; then return 2; fi
  if [ "$a" \> "$b" ]; then return 1; fi
  if [ "$a" \< "$b" ]; then return 2; fi
  return 0
}
for v in AMOUNT RELEASE1; do
  val=${!v}
  case "$val" in ''|*[!0-9]*)
    echo "error: $v must be a positive decimal integer (got '$val')"; exit 1;;
  esac
  stripped=$(printf '%s' "$val" | sed 's/^0*//')
  [ -z "$stripped" ] && { echo "error: $v must be > 0"; exit 1; }
done
c=0; cmp_num "$RELEASE1" "$AMOUNT" || c=$?
if [ "$c" -ne 2 ]; then
  echo "error: RELEASE1 ($RELEASE1) must be < AMOUNT ($AMOUNT) — otherwise the first release completes the escrow and releaseAll reverts"
  exit 1
fi
DEADLINE=$(( $(date +%s) + 7*86400 ))

echo "== EscrowPay demo =="
echo "payer : $ME"
echo "payee : $PAYEE"
echo "escrow: $ESCROW"
echo "tUSD8 balance: $(cast call --rpc-url "$RPC_URL" "$TUSD8" "balanceOf(address)(uint256)" "$ME")"

echo "== 1. create escrow ($AMOUNT base units, deadline $DEADLINE, memo \"$MEMO\") =="
ID=$(cast call --rpc-url "$RPC_URL" "$ESCROW" "escrowCount()(uint256)")
cast send --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --legacy "$ESCROW" \
  "createEscrow(address,uint256,uint256,string)(uint256)" "$PAYEE" "$AMOUNT" "$DEADLINE" "$MEMO"
echo "created escrow #$ID"

echo "== 2. approve + fund escrow #$ID =="
cast send --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --legacy "$TUSD8" \
  "approve(address,uint256)(bool)" "$ESCROW" "$AMOUNT"
cast send --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --legacy "$ESCROW" \
  "fund(uint256,uint256)" "$ID" "$AMOUNT"

echo "== 3. release $RELEASE1 base units (milestone 1) =="
cast send --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --legacy "$ESCROW" \
  "release(uint256,uint256)" "$ID" "$RELEASE1"

echo "== 4. release the rest (milestone 2) =="
cast send --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --legacy "$ESCROW" \
  "releaseAll(uint256)" "$ID"

echo "== 5. final state =="
# NOTE: getEscrow returns a struct; cast needs the return wrapped as a
# single tuple or decoding fails with "buffer overrun". The flat form
# getEscrow(uint256)(address,address,...) does NOT decode — do not use it.
# These are informational reads AFTER the payments: an RPC failure here must
# not hide the fact that the transactions completed, so they are guarded
# instead of aborting under set -e.
STATE_OK=1
if ! cast call --rpc-url "$RPC_URL" "$ESCROW" \
  "getEscrow(uint256)((address,address,uint256,uint256,uint256,uint256,string,uint8))" "$ID"; then
  echo "warning: transactions completed, but the final on-chain state could not be fetched (RPC error) — verify on the explorer."
  STATE_OK=0
fi
BAL=$(cast call --rpc-url "$RPC_URL" "$TUSD8" "balanceOf(address)(uint256)" "$PAYEE" 2>/dev/null || echo "")
if [ -z "$BAL" ]; then
  echo "warning: payee balance could not be fetched (RPC error)."
  STATE_OK=0
else
  echo "payee tUSD8 balance: $BAL"
fi
if [ "$STATE_OK" = 1 ]; then
  echo "done — escrow $ID should be Completed."
else
  echo "done — escrow $ID transactions completed, but the final state could not be verified from the RPC; check the explorer."
fi
