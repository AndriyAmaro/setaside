#!/usr/bin/env python3
"""Points the statement Worker at a deployment: rewrites the [vars] of services/worker/wrangler.toml from
deployments/<net>.json (public addresses and start blocks only), names a fresh journal for it, and turns on the
page's "try it" box when the test dollar has a faucet.

  python3 script/wire_worker.py [--net base_sepolia] [--journal statement-v2] [--faucet]
Then: (cd services/worker && npx wrangler deploy)
"""
import argparse
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WRANGLER = ROOT / "services/worker/wrangler.toml"


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--net", default="base_sepolia")
    ap.add_argument("--journal", required=True, help="a journal name not used before, e.g. statement-v2")
    ap.add_argument("--faucet", action="store_true", help="the test dollar has faucet(): show the try-it box")
    args = ap.parse_args()
    dep = json.loads((ROOT / f"deployments/{args.net}.json").read_text())
    usdc = dep["test_usdc"].lower()
    tokens = {usdc: {"symbol": "tUSDC", "decimals": 6, "usd": 1},
              "0x0000000000000000000000000000000000000000": {"symbol": "ETH", "decimals": 18, "usd": "ETH-USD"}}
    values = {
        "REACTIVE": dep["reactive"], "INBOX": dep["inbox"], "RESERVE": dep["reserve"], "TEST_USDC": dep["test_usdc"],
        "TAX_TO": dep["tax_to"], "SAVINGS_TO": dep["savings_to"], "OWNER": dep["owner"], "PROXY": dep["callback_proxy"],
        "FROM_BLOCK": str(dep["from_block"]), "LASNA_FROM_BLOCK": str(dep["lasna_from_block"]),
        "JOURNAL_NAME": args.journal, "FAUCET": "true" if args.faucet else "false",
    }
    text = WRANGLER.read_text()
    head, sep, tail = text.partition("[vars]\n")
    assert sep, "no [vars] table in wrangler.toml"
    lines = [ln for ln in tail.splitlines() if not re.match(r"^(%s|TOKENS) =" % "|".join(values), ln)]
    lines += [f'{k} = "{v}"' for k, v in values.items()]
    lines.append(f"TOKENS = '{json.dumps(tokens)}'")
    WRANGLER.write_text(head + sep + "\n".join(lines) + "\n")
    print(f"wrangler.toml now points at {dep['inbox']} (journal {args.journal}, faucet {'on' if args.faucet else 'off'})")


if __name__ == "__main__":
    main()
