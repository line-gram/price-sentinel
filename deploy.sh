#!/bin/bash
# Price Sentinel — one-click deploy for the Reactive Omni Buildathon (Mac).
# Runs the whole demo on testnets ONLY (Base Sepolia + Reactive Lasna).
# Needs: Foundry (forge, cast) and a fresh testnet-only PRIVATE_KEY.
# The deployer wallet must hold ~0.065 Base Sepolia ETH (CDP faucet).
set -euo pipefail

BASE_SEPOLIA_RPC="https://sepolia.base.org"
LASNA_RPC="https://lasna-rpc.rnk.dev"

need() { command -v "$1" >/dev/null 2>&1 || { echo "Missing: $1. Install Foundry: curl -L https://foundry.paradigm.xyz | bash && foundryup"; exit 1; }; }
need forge
need cast

if [ -z "${PRIVATE_KEY:-}" ]; then
  echo "Set PRIVATE_KEY first: export PRIVATE_KEY=0x...  (fresh testnet-only key, never a real wallet)"
  exit 1
fi

DEPLOYER=$(cast wallet address --private-key "$PRIVATE_KEY")
echo "Deployer: $DEPLOYER"
BAL=$(cast balance "$DEPLOYER" --rpc-url "$BASE_SEPOLIA_RPC")
echo "Base Sepolia balance: $BAL wei ($(python3 -c "print($BAL/1e18)" 2>/dev/null || echo '?') ETH)"
echo "NOTE: this is testnet only. Nothing here touches mainnet."

# --- Nonce burn: SENT must deploy at deployer nonce 3 to be token0 ---
# WETH is 0x4200...0006. SENT deploys below it only at nonce 3 (0x0b19...).
# If SENT were token1, selling it would push the price UP and the stop-loss
# would never fire. So burn throwaway txs until the nonce is 3.
NONCE=$(cast nonce "$DEPLOYER" --rpc-url "$BASE_SEPOLIA_RPC")
echo "Current deployer nonce: $NONCE"
if [ "$NONCE" -lt 3 ]; then
  BURN=$((3 - NONCE))
  echo "Burning $BURN nonce(s) with 0-ETH self-transfers..."
  for _ in $(seq 1 "$BURN"); do
    cast send "$DEPLOYER" --value 0 --gas-limit 21000 \
      --private-key "$PRIVATE_KEY" --rpc-url "$BASE_SEPOLIA_RPC" >/dev/null
  done
  echo "Nonce now: $(cast nonce "$DEPLOYER" --rpc-url "$BASE_SEPOLIA_RPC") (want 3)"
elif [ "$NONCE" -gt 3 ]; then
  echo "WARNING: nonce is already $NONCE (>3). SENT may NOT be token0."
  echo "Check build-note.md (Risks) — you may need a fresh deployer wallet."
  read -r -p "Continue anyway? [y/N] " ans
  [ "$ans" = "y" ] || exit 1
fi

# Helper: run a forge script, tee the log, and pull an address out of it.
# Usage: run_step <name> <rpc> <contract> <label> <varname>
run_step() {
  local name="$1" rpc="$2" contract="$3" label="$4" varname="$5"
  echo "=== $name ==="
  forge script "script/Deploy.s.sol:$contract" --rpc-url "$rpc" --broadcast 2>&1 | tee "deploy-$name.log"
  if [ -n "$label" ]; then
    local addr
    addr=$(grep -F "$label" "deploy-$name.log" | grep -o "0x[0-9a-fA-F]\{40\}" | head -1 || true)
    if [ -z "$addr" ]; then echo "ERROR: could not find $label in deploy-$name.log — open the log and set $varname manually."; exit 1; fi
    eval "$varname=$addr"
    echo "$varname=$addr"
  fi
}

# 1. Pool + SENT + liquidity (SENT deploys at nonce 3 = token0).
run_step "DeployPool" "$BASE_SEPOLIA_RPC" "DeployPool" "SENT:" SENT
POOL=$(grep -F "POOL:" deploy-DeployPool.log | grep -v "POOL_SETUP" | grep -o "0x[0-9a-fA-F]\{40\}" | head -1)
POOL_SETUP=$(grep -F "POOL_SETUP:" deploy-DeployPool.log | grep -o "0x[0-9a-fA-F]\{40\}" | head -1)
echo "POOL=$POOL"; echo "POOL_SETUP=$POOL_SETUP"
export SENT POOL POOL_SETUP

# 0. lREACT for the deployer (needed to pay gas on Lasna).
run_step "FundDeployer" "$BASE_SEPOLIA_RPC" "FundDeployer" "" ""

# The faucet credits lREACT on Lasna asynchronously — wait for it to land,
# otherwise DeployReactive fails for lack of gas and a re-run would redeploy
# SENT at the wrong nonce (breaking the token0 ordering).
echo "=== waiting for lREACT to land on Lasna ==="
LREACT=0
for _ in $(seq 1 60); do
  LREACT=$(cast balance "$DEPLOYER" --rpc-url "$LASNA_RPC" 2>/dev/null || echo 0)
  if [ -n "$LREACT" ] && [ "$LREACT" != "0" ]; then break; fi
  sleep 5
done
if [ -z "$LREACT" ] || [ "$LREACT" = "0" ]; then
  echo "ERROR: no lREACT on Lasna after 5 min. Faucet may be slow — resume from 'DeployReactive' manually, do NOT re-run this script."
  exit 1
fi
echo "lREACT on Lasna: $LREACT"

# 2. Reactive contract on Lasna.
run_step "DeployReactive" "$LASNA_RPC" "DeployReactive" "REACTIVE (Lasna):" REACTIVE
export REACTIVE

# 3. Callback contract + 10 SENT position on Base Sepolia.
run_step "DeployCallback" "$BASE_SEPOLIA_RPC" "DeployCallback" "CALLBACK (Base Sepolia):" CALLBACK
export CALLBACK

# 4. Link reactive -> callback (Lasna).
run_step "LinkSentinel" "$LASNA_RPC" "LinkSentinel" "" ""

# 5. Fund the reactive contract with 2 lREACT.
run_step "FundReactive" "$BASE_SEPOLIA_RPC" "FundReactive" "" ""

# 6. Trigger: sell SENT until the price crosses -20%.
run_step "TriggerDemo" "$BASE_SEPOLIA_RPC" "TriggerDemo" "" ""

echo ""
echo "================ DEPLOY DONE ================"
echo "SENT:     $SENT"
echo "POOL:     $POOL"
echo "POOL_SETUP: $POOL_SETUP"
echo "REACTIVE (Lasna): $REACTIVE"
echo "CALLBACK: $CALLBACK"
echo ""
echo "Watch the loop:"
echo "  Pool (origin Swap):   https://sepolia.basescan.org/address/$POOL"
echo "  Reactive (Lasna):     https://lasna.reactscan.net/address/$REACTIVE"
echo "  Callback (SaleExecuted): https://sepolia.basescan.org/address/$CALLBACK"
echo "Save the five addresses above — the DoraHacks submission needs them plus the tx hashes."
