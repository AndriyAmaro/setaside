#!/usr/bin/env bash
# Deploys SetAside: the reactive contract on Lasna, then on each chain in NETS an Inbox (which creates its Reserve)
# and a test dollar, then wires each Inbox into the reactive contract and sets that chain's rules.
#   script/deploy.sh                      (NETS="base_sepolia sepolia" by default)
#   USDC_base_sepolia=0x... script/deploy.sh   reuses an existing test dollar on that chain
#   DEMO=fast NETS=base_sepolia OUT=deployments/demo-fast.json script/deploy.sh
#                                         the demo calendar (src/demo/FastMonths.sol): 4-hour months, so a whole
#                                         cycle, close and tax release included, happens on-chain within a day
# The deployer owns everything and is the spending address. The tax and savings addresses are public addresses
# from ~/.config/setaside/wallets.json. Public addresses go to $OUT (deployments/v3.json by default).
set -euo pipefail
cd "$(dirname "$0")/.."
source script/common.sh

NETS="${NETS:-base_sepolia sepolia}"
OUT="${OUT:-deployments/v3.json}"
REACTIVE_FUND="${REACTIVE_FUND:-0.3ether}" # lREACT for react() and the clock ticks
INBOX_FUND="${INBOX_FUND:-0.0003ether}"    # each chain's ETH for its callbacks (Base: ~6e-7 a callback)
if [ "${DEMO:-}" = fast ]; then
  REACTIVE_SRC=src/demo/FastMonths.sol:FastSetAsideReactive INBOX_SRC=src/demo/FastMonths.sol:FastInbox
  CALENDAR='{"name": "fast", "month_seconds": 14400, "due_offset": 9120}' # FastMonths.PERIOD and DUE_OFFSET
else
  REACTIVE_SRC=src/SetAsideReactive.sol:SetAsideReactive INBOX_SRC=src/Inbox.sol:Inbox
  CALENDAR='{"name": "civil"}'
fi
load_key
wallets="$HOME/.config/setaside/wallets.json"
TAX_TO=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['tax']['address'])" "$wallets")
SAVINGS_TO=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['savings']['address'])" "$wallets")

lasna_block=$(cast block-number --rpc-url lasna) # the journal starts reading here
# forge's own estimate fails on Lasna for this contract; v2 needed about 2.1M; only the gas used is charged (Lasna
# gas is 100 gwei)
reactive=$(GAS_LIMIT=3000000 GAS_PRICE=100gwei deploy lasna "$REACTIVE_SRC" "$REACTIVE_FUND")
echo "SetAsideReactive lasna  $reactive"

chains=""
for NET in $NETS; do
  net_info "$NET"
  net_block=$(cast block-number --rpc-url "$NET")
  inbox=$(GAS_PRICE="$NET_GAS_PRICE" deploy "$NET" "$INBOX_SRC" "$INBOX_FUND" "$PROXY" "$reactive" "$TAX_TO" "$DEPLOYER" "$SAVINGS_TO")
  reserve=$(cast call --rpc-url "$NET" "$inbox" "reserve()(address)")
  reuse="USDC_$NET"
  # forge's estimate for the test dollar fails on Ethereum Sepolia (it needs about 3.05M there, 0.45M on Base)
  usdc="${!reuse:-$(GAS_LIMIT=4000000 GAS_PRICE="$NET_GAS_PRICE" deploy "$NET" src/TestUSDC.sol:TestUSDC 0)}"
  echo "Inbox $inbox, Reserve $reserve, TestUSDC $usdc on $NET"

  send lasna "$reactive" "addInbox(uint256,address,uint64)" "$CHAIN_ID" "$inbox" "$CALLBACK_GAS"
  send lasna "$reactive" "setRule(uint256,address,bool,uint16,uint16,uint256)" "$CHAIN_ID" "$usdc" true 2750 2000 10000000
  send lasna "$reactive" "setRule(uint256,address,bool,uint16,uint16,uint256)" "$CHAIN_ID" 0x0000000000000000000000000000000000000000 true 2750 0 1000000000000000
  chains+="${chains:+, }\"$NET\": {\"chain_id\": $CHAIN_ID, \"callback_proxy\": \"$PROXY\", \"callback_gas\": $CALLBACK_GAS, \"inbox\": \"$inbox\", \"reserve\": \"$reserve\", \"test_usdc\": \"$usdc\", \"from_block\": $net_block}"
done
echo "wired; rules on every chain: tUSDC 27.5% tax + 20% savings (dust under 10), ETH 27.5% tax (dust under 0.001)"

mkdir -p deployments
cat > "$OUT" <<JSON
{"version": 3, "owner": "$DEPLOYER", "reactive": "$reactive", "lasna_from_block": $lasna_block,
 "tax_to": "$TAX_TO", "savings_to": "$SAVINGS_TO", "spend_to": "$DEPLOYER",
 "deployed_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)", "calendar": $CALENDAR,
 "chains": {$chains}}
JSON
python3 -m json.tool "$OUT" >/dev/null
echo "wrote $OUT"
