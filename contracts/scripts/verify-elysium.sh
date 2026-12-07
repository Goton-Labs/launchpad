#!/usr/bin/env bash
# verify-elysium.sh
# Verifies the Elysium (99901) stack deployed by script/elysium/DeployElysium.s.sol on the Elysium
# Explorer (Blockscout, no API key needed), plus the limit orders and team splitter factory.
#
# Usage:
#   bash scripts/verify-elysium.sh                   # factory, hook, splitter deployer, vesting vault, router, buyback
#   TOKEN_ADDRESS=0x... bash scripts/verify-elysium.sh --token
#
# Requires: foundry (forge, cast) and ELYSIUM_V4_FACTORY_ADDRESS (env or contracts/.env).
# Optional: ELYSIUM_V4_ROUTER, ELYSIUM_LIMIT_ORDERS, ELYSIUM_TEAM_SPLITTER_FACTORY, ELYSIUM_RPC_URL.
# Run it from the commit the contracts were deployed from: the source must match byte for byte.
# Constructor arguments are recovered from each contract's creation transaction.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/../.env"

if [[ -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  source "$ENV_FILE"
fi

: "${ELYSIUM_V4_FACTORY_ADDRESS:?ELYSIUM_V4_FACTORY_ADDRESS not set}"
RPC_URL="${ELYSIUM_RPC_URL:-https://rpc.elysium.kinetiq.xyz}"
VERIFIER_URL="https://elysium.kinetiq.xyz/explorer/api/"
CHAIN_ID=99901

cd "$SCRIPT_DIR/.."

read_addr() { cast call "$1" "$2" --rpc-url "$RPC_URL"; }

verify() {
  local address="$1" contract="$2"
  echo "==> Verifying $contract at $address ..."
  forge verify-contract "$address" "$contract" \
    --chain-id "$CHAIN_ID" \
    --verifier blockscout \
    --verifier-url "$VERIFIER_URL" \
    --rpc-url "$RPC_URL" \
    --guess-constructor-args \
    --watch
}

if [[ "${1:-}" == "--token" ]]; then
  : "${TOKEN_ADDRESS:?TOKEN_ADDRESS not set}"
  verify "$TOKEN_ADDRESS" src/core/LaunchpadToken.sol:LaunchpadToken
  exit 0
fi

FACTORY="$ELYSIUM_V4_FACTORY_ADDRESS"
HOOK=$(read_addr "$FACTORY" "hook()(address)")
SPLITTER_DEPLOYER=$(read_addr "$FACTORY" "splitterDeployer()(address)")
VESTING_VAULT=$(read_addr "$FACTORY" "vestingVault()(address)")
BUYBACK=$(read_addr "$FACTORY" "buybackVault()(address)")

verify "$HOOK" src/core/GotonV4Hook.sol:GotonV4Hook
verify "$SPLITTER_DEPLOYER" src/core/GotonFeeSplitter.sol:GotonFeeSplitterDeployer
verify "$VESTING_VAULT" src/core/VestingVault.sol:VestingVault
verify "$FACTORY" src/chains/elysium/LaunchpadV2FactoryElysium.sol:LaunchpadV2FactoryElysium
verify "$BUYBACK" src/core/GotonV4Buyback.sol:GotonV4Buyback

if [[ -n "${ELYSIUM_V4_ROUTER:-}" ]]; then
  verify "$ELYSIUM_V4_ROUTER" src/core/GotonV4Router.sol:GotonV4Router
fi
if [[ -n "${ELYSIUM_LIMIT_ORDERS:-}" ]]; then
  verify "$ELYSIUM_LIMIT_ORDERS" src/core/GotonLimitOrders.sol:GotonLimitOrders
fi
if [[ -n "${ELYSIUM_TEAM_SPLITTER_FACTORY:-}" ]]; then
  verify "$ELYSIUM_TEAM_SPLITTER_FACTORY" src/core/GotonTeamSplitter.sol:GotonTeamSplitterFactory
fi

echo "==> Elysium stack verified."
