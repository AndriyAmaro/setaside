#!/usr/bin/env python3
"""Points the statement Worker at a deployment: rewrites the [vars] of services/worker/wrangler.toml from
deployments/<name>.json (public addresses and start blocks only), one desk per chain with an Inbox, names a fresh
journal for it, and turns on the page's "try it" box (on Base Sepolia, whose test dollar has a faucet).

  python3 script/wire_worker.py --journal statement-v3 [--deployment v3] [--faucet]
Then: (cd services/worker && npx wrangler deploy)
"""
import argparse
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WRANGLER = ROOT / "services/worker/wrangler.toml"
ETH = "0x0000000000000000000000000000000000000000"
# What the Worker needs to know about each chain besides the deployment's addresses. Funding is in the chain's ETH:
# a callback costs about 6e-7 ETH on Base Sepolia and about 3e-11 on Ethereum Sepolia (its relayer pays ~20 wei gas).
NETS = {
    "base_sepolia": {"key": "base", "label": "Base Sepolia", "rpc": "https://sepolia.base.org",
                     "logsRpc": "https://base-sepolia-rpc.publicnode.com",  # sepolia.base.org caps getLogs at 200 blocks
                     "explorer": "https://sepolia.basescan.org/", "blockS": 0.2, "safeLag": 10,
                     "funding": {"low": "0.0005", "amount": "0.001", "reserve": "0.0005"}},
    "sepolia": {"key": "sepolia", "label": "Ethereum Sepolia", "rpc": "https://ethereum-sepolia-rpc.publicnode.com",
                "explorer": "https://sepolia.etherscan.io/", "blockS": 12, "safeLag": 3,
                "funding": {"low": "0.00005", "amount": "0.0001", "reserve": "0.00005"},
                "gasPriceWei": 1000},  # the node's suggested tip (~1 gwei) dwarfs the base fee (a few dozen wei)
}
OBSOLETE = ("BASE_RPC", "BASE_LOGS_RPC", "INBOX", "RESERVE", "TEST_USDC", "PROXY", "FROM_BLOCK", "TOKENS")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--deployment", default="v3")
    ap.add_argument("--journal", required=True, help="a journal name not used before, e.g. statement-v3")
    ap.add_argument("--faucet", action="store_true", help="the Base Sepolia test dollar has faucet(): show the try-it box")
    args = ap.parse_args()
    dep = json.loads((ROOT / f"deployments/{args.deployment}.json").read_text())
    desks = []
    for net, c in dep["chains"].items():
        tokens = {c["test_usdc"].lower(): {"symbol": "tUSDC", "decimals": 6, "usd": 1},
                  ETH: {"symbol": "ETH", "decimals": 18, "usd": "ETH-USD"}}
        desks.append({**NETS[net], "chainId": c["chain_id"], "inbox": c["inbox"], "reserve": c["reserve"],
                      "proxy": c["callback_proxy"], "testUsdc": c["test_usdc"], "fromBlock": c["from_block"],
                      "tokens": tokens, "tryIt": net == "base_sepolia"})
    values = {
        "REACTIVE": dep["reactive"], "TAX_TO": dep["tax_to"], "SAVINGS_TO": dep["savings_to"], "OWNER": dep["owner"],
        "LASNA_FROM_BLOCK": str(dep["lasna_from_block"]), "JOURNAL_NAME": args.journal,
        "FAUCET": "true" if args.faucet else "false",
    }
    text = WRANGLER.read_text()
    head, sep, tail = text.partition("[vars]\n")
    assert sep, "no [vars] table in wrangler.toml"
    drop = "|".join([*values, *OBSOLETE, "DESKS"])
    lines = [ln for ln in tail.splitlines() if not re.match(r"^(%s) =" % drop, ln)]
    lines += [f'{k} = "{v}"' for k, v in values.items()]
    lines.append(f"DESKS = '{json.dumps(desks)}'")
    WRANGLER.write_text(head + sep + "\n".join(lines) + "\n")
    print(f"wrangler.toml now points at {dep['reactive']} with {len(desks)} chains "
          f"(journal {args.journal}, faucet {'on' if args.faucet else 'off'})")


if __name__ == "__main__":
    main()
