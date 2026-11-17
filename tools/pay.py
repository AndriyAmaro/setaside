#!/usr/bin/env python3
"""Pays test dollars into a SetAside Inbox from a terminal and waits for the reactive contract's split.

  ETH_PRIVATE_KEY=0x... python3 tools/pay.py base 20      pay 20 tUSDC into the Inbox on Base Sepolia
  ETH_PRIVATE_KEY=0x... python3 tools/pay.py sepolia 10   the same on Ethereum Sepolia
  DEPLOYMENT=demo-fast ETH_PRIVATE_KEY=0x... python3 tools/pay.py base 20   the 4-hour-month demo

The wallet needs tUSDC (the test token's public `faucet()` gives 100 a day to each address) and a little
test ETH for gas. The key is read from the environment and handed to `cast`, never printed. Needs
Foundry's `cast`. Prints the payment, then the split when the Inbox emits it.
"""
import json
import os
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

# DEPLOYMENT=demo-fast pays the 4-hour-month demo instead of the live deployment
DEP = json.loads((Path(__file__).resolve().parent.parent / f"deployments/{os.environ.get('DEPLOYMENT', 'v3')}.json").read_text())
CHAINS = {
    "base": {"key": "base_sepolia", "label": "Base Sepolia", "rpc": "https://sepolia.base.org",
             "logs": "https://base-sepolia-rpc.publicnode.com", "block_s": 0.2, "gas": []},
    # Ethereum Sepolia: legacy at 200 wei (its base fee is ~17 wei; the suggested 1 gwei tip wastes test ETH)
    "sepolia": {"key": "sepolia", "label": "Ethereum Sepolia", "rpc": "https://ethereum-sepolia-rpc.publicnode.com",
                "logs": "https://ethereum-sepolia-rpc.publicnode.com", "block_s": 12.0, "gas": ["--legacy", "--gas-price", "200"]},
}
SET_ASIDE = "0xe5274d2357fc3fe6d8d1053f81d426786483c4796bb0ff38ac19163835948ea7"
CAST = os.environ.get("CAST", "cast")


def rpc(url: str, method: str, params: list):
    req = urllib.request.Request(url, data=json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode(),
                                 headers={"Content-Type": "application/json", "User-Agent": "setaside-pay/0.1"})
    body = json.load(urllib.request.urlopen(req, timeout=20))
    if "error" in body:
        raise RuntimeError(f"{method}: {body['error']}")
    return body["result"]


def main() -> None:
    name, amount = sys.argv[1], float(sys.argv[2])
    c = CHAINS[name]
    desk = DEP["chains"][c["key"]]
    key = os.environ.get("ETH_PRIVATE_KEY")
    if not key:
        raise SystemExit("set ETH_PRIVATE_KEY to a testnet wallet's key")
    payer_address = subprocess.run([CAST, "wallet", "address", "--private-key", key],
                                   capture_output=True, text=True, check=True).stdout.strip()
    units = int(round(amount * 1e6))
    out = subprocess.run([CAST, "send", desk["test_usdc"], "transfer(address,uint256)", desk["inbox"], str(units),
                          "--rpc-url", c["rpc"], "--json", "--private-key", key, *c["gas"]], capture_output=True, text=True)
    if out.returncode != 0:
        raise SystemExit(out.stderr.strip().splitlines()[-1])
    receipt = json.loads(out.stdout)
    paid_block = int(receipt["blockNumber"], 16)
    print(f"paid {amount:g} tUSDC into the Inbox on {c['label']}: block {paid_block}, {receipt['transactionHash']}", flush=True)
    print("waiting for the reactive contract on Reactive Lasna to split it...", flush=True)
    end = time.time() + 180
    while time.time() < end:
        head = int(rpc(c["logs"], "eth_blockNumber", []), 16)
        for lg in rpc(c["logs"], "eth_getLogs", [{"address": desk["inbox"], "topics": [SET_ASIDE],
                                                 "fromBlock": hex(paid_block), "toBlock": hex(head)}]):
            d = lg["data"][2:]
            payer, got, tax, saved, spent = ("0x" + d[24:64], *(int(d[i:i + 64], 16) for i in range(64, 320, 64)))
            if payer.lower() == payer_address.lower() and got == units:
                blocks = int(lg["blockNumber"], 16) - paid_block
                print(f"split in block {int(lg['blockNumber'], 16)}, {blocks} blocks later (about {blocks * c['block_s']:g} s): "
                      f"{tax / 1e6:g} tUSDC tax locked, {saved / 1e6:g} saved, {spent / 1e6:g} to spend", flush=True)
                print(f"  {lg['transactionHash']}")
                return
        time.sleep(0.5)
    raise SystemExit("no split after 3 minutes: check the reactive contract's balance on Lasna")


if __name__ == "__main__":
    main()
