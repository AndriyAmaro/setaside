# Sourced by the deploy scripts: network table, key loading and a deploy helper.
# The key is read from the key file into ETH_PRIVATE_KEY for this shell only; nothing here prints it.
export PATH="$HOME/.foundry/bin:$PATH"

net_info() { # sets CHAIN_ID, PROXY, NET_GAS_PRICE (empty: the node's estimate) and CALLBACK_GAS for $1
  case "$1" in
    # Ethereum Sepolia's base fee is a few dozen wei and the Reactive relayer pays about 20 wei there. Creating
    # state costs about 7x the gas it does on Base Sepolia (the Inbox took 13.9M), so a gwei-level price (the node's
    # suggestion) would cost real faucet money: pay a few times the base fee instead. A month's first split used
    # 1.22M gas there (315k on Base Sepolia, 158k for a later split), hence the larger callback limit
    sepolia)          CHAIN_ID=11155111; PROXY=0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4; NET_GAS_PRICE=200; CALLBACK_GAS=3000000 ;;
    base_sepolia)     CHAIN_ID=84532;    PROXY=0x476F44b11F5C942c58f4c8E3d0300E5710743585; NET_GAS_PRICE=; CALLBACK_GAS=900000 ;;
    unichain_sepolia) CHAIN_ID=1301;     PROXY=0x775c9B990ADe401060B78D0e98684eEf8d2466C1; NET_GAS_PRICE=; CALLBACK_GAS=900000 ;;
    *) echo "unknown network $1" >&2; return 1 ;;
  esac
}

load_key() {
  local key_file="${KEY_FILE:-$HOME/.config/tally-reactive/deployer.json}"
  ETH_PRIVATE_KEY="$(python3 -c "import json,sys;d=json.load(open(sys.argv[1]))['data'];d=d[0] if isinstance(d,list) else d;print(d['private_key'])" "$key_file")"
  export ETH_PRIVATE_KEY
  DEPLOYER="$(cast wallet address --private-key "$ETH_PRIVATE_KEY")"
}

deploy() { # rpc contract value [args...]; prints the address, or forge's output (never the key) and fails
  local rpc="$1" contract="$2" value="$3" out addr; shift 3
  out=$(forge create --broadcast --rpc-url "$rpc" --private-key "$ETH_PRIVATE_KEY" --value "$value" "$contract" \
    ${GAS_LIMIT:+--gas-limit "$GAS_LIMIT"} ${GAS_PRICE:+--gas-price "$GAS_PRICE" --legacy} \
    ${1:+--constructor-args "$@"} 2>&1) || true
  addr=$(awk '/Deployed to:/ {print $3}' <<<"$out")
  if [ -z "$addr" ]; then
    echo "deploy of $contract on $rpc failed:" >&2
    grep -vi "private" <<<"$out" | tail -8 >&2
    return 1
  fi
  echo "$addr"
}

send() { # rpc to signature [args...]
  local rpc="$1" to="$2"; shift 2
  cast send --rpc-url "$rpc" --private-key "$ETH_PRIVATE_KEY" ${GAS_PRICE:+--gas-price "$GAS_PRICE" --legacy} "$to" "$@" >/dev/null
}
