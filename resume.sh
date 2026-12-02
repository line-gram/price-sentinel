#!/bin/bash
# State-aware resume for the Price Sentinel deploy.
# DeployPool already succeeded (SENT is token0 at nonce 3) — never re-run deploy.sh.
set -uo pipefail
export PATH="$PATH:$HOME/.foundry/bin"
cd "$(dirname "$0")"

BASE_RPC="${BASE_RPC:-https://base-sepolia-rpc.publicnode.com}"
LASNA_RPC="${LASNA_RPC:-https://lasna-rpc.rnk.dev}"

SENT=0x0b19128D399124dE29a188127fabe3DE2D21AdDf
POOL=0x256115941aDEfF7BdD708dbCfF51b13A0D7Aee63
POOL_SETUP=0x1BA920dCAaF71F48690F5503516F35C0bBe69464
export SENT POOL POOL_SETUP

[ -n "${PRIVATE_KEY:-}" ] || { echo "set PRIVATE_KEY"; exit 1; }
DEPLOYER=$(cast wallet address --private-key "$PRIVATE_KEY")
echo "Deployer: $DEPLOYER"

[ -f addresses.txt ] && REACTIVE=$(grep '^REACTIVE=' addresses.txt | cut -d= -f2) || REACTIVE=""
[ -f addresses.txt ] && CALLBACK=$(grep '^CALLBACK=' addresses.txt | cut -d= -f2) || CALLBACK=""
[ -n "$REACTIVE" ] && export REACTIVE
[ -n "$CALLBACK" ] && export CALLBACK

bal() { cast balance "$1" --rpc-url "$2" 2>/dev/null || echo 0; }

# step <name> <rpc> <contract> [extra forge args]
step() {
  echo ""
  echo "=== $1 ==="
  forge script "script/Deploy.s.sol:$3" --rpc-url "$2" --broadcast ${4:-} 2>&1 | tee "deploy-$1.log"
  local rc=${PIPESTATUS[0]}
  echo "[exit=$rc] $1"
  return $rc
}

# ---------- 0. lREACT for the deployer (skip if already credited) ----------
DL=$(bal "$DEPLOYER" "$LASNA_RPC")
if [ -n "$DL" ] && [ "$DL" != "0" ]; then
  echo "FundDeployer: already funded ($DL) — skip"
else
  step FundDeployer "$BASE_RPC" FundDeployer || { echo "STOP at FundDeployer"; exit 1; }
  echo "=== waiting for lREACT on Lasna ==="
  for _ in $(seq 1 90); do
    DL=$(bal "$DEPLOYER" "$LASNA_RPC")
    [ -n "$DL" ] && [ "$DL" != "0" ] && break
    sleep 5
  done
  [ "$DL" != "0" ] || { echo "STOP: no lREACT on Lasna"; exit 1; }
  echo "lREACT on Lasna: $DL"
fi

# ---------- 2. Reactive contract on Lasna ----------
if [ -n "$REACTIVE" ] && [ "$(cast codesize "$REACTIVE" --rpc-url "$LASNA_RPC" 2>/dev/null || echo 0)" != "0" ]; then
  echo "DeployReactive: already at $REACTIVE — skip"
else
  step DeployReactive "$LASNA_RPC" DeployReactive || { echo "STOP at DeployReactive"; exit 1; }
  REACTIVE=$(grep -F "REACTIVE (Lasna):" deploy-DeployReactive.log | grep -o "0x[0-9a-fA-F]\{40\}" | head -1)
  [ -n "$REACTIVE" ] || { echo "STOP: no REACTIVE address"; exit 1; }
  export REACTIVE
  echo "REACTIVE=$REACTIVE"
  printf "SENT=%s\nPOOL=%s\nPOOL_SETUP=%s\nREACTIVE=%s\n" "$SENT" "$POOL" "$POOL_SETUP" "$REACTIVE" > addresses.txt
fi

# ---------- 3. Callback + position on Base Sepolia ----------
if [ -n "$CALLBACK" ] && [ "$(cast codesize "$CALLBACK" --rpc-url "$BASE_RPC" 2>/dev/null || echo 0)" != "0" ]; then
  echo "DeployCallback: already at $CALLBACK — skip"
else
  step DeployCallback "$BASE_RPC" DeployCallback || { echo "STOP at DeployCallback"; exit 1; }
  CALLBACK=$(grep -F "CALLBACK (Base Sepolia):" deploy-DeployCallback.log | grep -o "0x[0-9a-fA-F]\{40\}" | head -1)
  [ -n "$CALLBACK" ] || { echo "STOP: no CALLBACK address"; exit 1; }
  export CALLBACK
  echo "CALLBACK=$CALLBACK"
  printf "CALLBACK=%s\n" "$CALLBACK" >> addresses.txt
fi

# ---------- 4. Link (Lasna) ----------
RCP=$(cast call "$REACTIVE" "callbackRecipient()(address)" --rpc-url "$LASNA_RPC" 2>/dev/null || echo "")
if [ "$(echo "$RCP" | tr 'A-F' 'a-f')" = "$(echo "$CALLBACK" | tr 'A-F' 'a-f')" ]; then
  echo "LinkSentinel: already linked to $RCP — skip"
else
  step LinkSentinel "$LASNA_RPC" LinkSentinel || { echo "STOP at LinkSentinel"; exit 1; }
fi

# ---------- 5. lREACT for the reactive contract ----------
RB=$(bal "$REACTIVE" "$LASNA_RPC")
if [ -n "$RB" ] && [ "$RB" != "0" ]; then
  echo "FundReactive: already funded ($RB) — skip"
else
  step FundReactive "$BASE_RPC" FundReactive || { echo "STOP at FundReactive"; exit 1; }
  echo "=== waiting for lREACT on the reactive contract ==="
  for _ in $(seq 1 90); do
    RB=$(bal "$REACTIVE" "$LASNA_RPC")
    [ -n "$RB" ] && [ "$RB" != "0" ] && break
    sleep 5
  done
  echo "reactive lREACT: $RB"
fi

# ---------- 6. Trigger ----------
SP=$(cast call "$POOL" "slot0()(uint160,int24,uint16,uint16,uint16,uint8,bool)" --rpc-url "$BASE_RPC" 2>/dev/null | head -1)
echo ""
echo "pool sqrtPriceX96 now: ${SP:-?} (threshold 2240910838991445596749277529)"
step TriggerDemo "$BASE_RPC" TriggerDemo || { echo "STOP at TriggerDemo"; exit 1; }

echo ""
echo "================ DONE ================"
cat addresses.txt
