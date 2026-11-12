#!/usr/bin/env bash
# Deploys SetAside: the reactive contract on Lasna, then the Inbox (which creates its Reserve) and a test dollar on
# the destination chain, then wires them and sets the rules.
#   script/deploy.sh                      (NET=base_sepolia by default)
# The deployer owns everything and is the spending address. The tax and savings addresses are public addresses
# from ~/.config/setaside/wallets.json. Public addresses go to deployments/<net>.json.
set -euo pipefail
cd "$(dirname "$0")/.."
source script/common.sh

NET="${NET:-base_sepolia}"
net_info "$NET"
REACTIVE_FUND="${REACTIVE_FUND:-0.15ether}" # lREACT for react() and the clock ticks
INBOX_FUND="${INBOX_FUND:-0.002ether}"      # destination-chain ETH for callbacks
load_key
wallets="$HOME/.config/setaside/wallets.json"
TAX_TO=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['tax']['address'])" "$wallets")
SAVINGS_TO=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['savings']['address'])" "$wallets")

lasna_block=$(cast block-number --rpc-url lasna) # the journal starts reading here
net_block=$(cast block-number --rpc-url "$NET")
# forge's own estimate fails on Lasna for this contract; v1 needed ~1.68M, v2 (reconcile) about 2.1M; only the gas
# used is charged (Lasna gas is 100 gwei)
reactive=$(GAS_LIMIT=2600000 GAS_PRICE=100gwei deploy lasna src/SetAsideReactive.sol:SetAsideReactive "$REACTIVE_FUND" "$CHAIN_ID")
echo "SetAsideReactive lasna  $reactive"
inbox=$(deploy "$NET" src/Inbox.sol:Inbox "$INBOX_FUND" "$PROXY" "$reactive" "$TAX_TO" "$DEPLOYER" "$SAVINGS_TO")
echo "Inbox            $NET  $inbox"
reserve=$(cast call --rpc-url "$NET" "$inbox" "reserve()(address)")
echo "Reserve          $NET  $reserve"
usdc="${USDC:-$(deploy "$NET" src/TestUSDC.sol:TestUSDC 0)}" # USDC=0x... reuses an existing test dollar
echo "TestUSDC         $NET  $usdc"

send lasna "$reactive" "setInbox(address)" "$inbox"
send lasna "$reactive" "setRule(address,bool,uint16,uint16,uint256)" "$usdc" true 2750 2000 10000000
send lasna "$reactive" "setRule(address,bool,uint16,uint16,uint256)" 0x0000000000000000000000000000000000000000 true 2750 0 1000000000000000
echo "wired; rules: tUSDC 27.5% tax + 20% savings (dust under 10), ETH 27.5% tax (dust under 0.001)"

mkdir -p deployments
cat > "deployments/$NET.json" <<JSON
{"chain": "$NET", "chain_id": $CHAIN_ID, "callback_proxy": "$PROXY", "owner": "$DEPLOYER",
 "reactive": "$reactive", "inbox": "$inbox", "reserve": "$reserve", "test_usdc": "$usdc",
 "tax_to": "$TAX_TO", "savings_to": "$SAVINGS_TO", "spend_to": "$DEPLOYER",
 "deployed_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)", "from_block": $net_block, "lasna_from_block": $lasna_block}
JSON
echo "wrote deployments/$NET.json"
