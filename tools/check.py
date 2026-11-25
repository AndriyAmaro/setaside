#!/usr/bin/env python3
"""Check SetAside's books from public chain data, without trusting the statement page.

Reads the Inbox's, the Reserve's and the test dollar's events on every chain of the deployment (Base Sepolia,
Ethereum Sepolia) from public RPCs and checks, chain by chain:

  1. every split adds up (tax + saved + spent = amount) and its tokens really moved: the tax into the Reserve
     (its Held event), the savings and the spending out of the Inbox (ERC-20 Transfer logs in the same transaction);
  2. the Reserve holds exactly what was held minus what was released, per token, against its live balance;
  3. every release happened on or after the month's due date (the 20th of the next month, 00:00 UTC) by the
     block's own clock, and paid only the tax address;
  4. every payment into the Inbox was split (matched by the id the reactive contract computes), skipped and
     reported, covered by a later-tick split of the same token, or left alone as dust by the rule; a payment
     younger than one clock tick may still be on its way.

Standard library only, no key.  python3 tools/check.py [--deployment v3]  (or base_sepolia-v2, a one-chain one,
or demo-fast, the 4-hour-month demo, whose due dates come from the calendar it names)
Exit code 1 if any check fails.
"""
import argparse
import json
import sys
import time
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# publicnode first (sepolia.base.org caps getLogs at 200 blocks); some of its nodes drop old logs ("pruned history
# unavailable") or trail the head, and Tenderly's public gateway answers then
RPCS = {
    "base_sepolia": ["https://base-sepolia-rpc.publicnode.com", "https://base-sepolia.gateway.tenderly.co"],
    "sepolia": ["https://ethereum-sepolia-rpc.publicnode.com", "https://sepolia.gateway.tenderly.co"],
}
LABELS = {"base_sepolia": "Base Sepolia", "sepolia": "Ethereum Sepolia"}
RPC = RPCS["base_sepolia"]  # the chain being checked, in order of preference; main() sets it
SPAN = 25_000
TICK_S = 10_000 * 1.0  # Cron10000: 10,000 Lasna blocks of about a second
TOPIC = {
    "Transfer": "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef",
    "ReceivedEth": "0x52a6cdf67c40ce333b3d846e4e143db87f71dd7935612a4cafcf6ba76047ca1f",
    "SetAside": "0xe5274d2357fc3fe6d8d1053f81d426786483c4796bb0ff38ac19163835948ea7",
    "SplitSkipped": "0x697f496d304aeaa8d0a4a7e52454231807c4f00ce6e1bff56b92152308f8b366",
    "Held": "0x71f420934e7387144284be6535f1bb7d3a2d4234400debee1117d127a1af9079",
    "Released": "0x89ccb81a080f998c6d21f573e5464d693e085cef774481dc4b5c3c0d66ce11da",
}
ETH = "0x" + "0" * 40
NO_PAYER = ETH  # a later-tick split (Inbox.reconcile) has no payer
# shortcut: the dust thresholds script/deploy.sh sets with setRule on Lasna; read RuleSet there if a rule changes
DUST = {"tUSDC": 10_000_000, "ETH": 10 ** 15}
DECIMALS = {"tUSDC": 6, "ETH": 18}


# ---------------------------------------------------------------- Keccak-256 (hashlib's sha3_256 is NIST SHA-3)

_RC = [0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000, 0x000000000000808B,
       0x0000000080000001, 0x8000000080008081, 0x8000000000008009, 0x000000000000008A, 0x0000000000000088,
       0x0000000080008009, 0x000000008000000A, 0x000000008000808B, 0x800000000000008B, 0x8000000000008089,
       0x8000000000008003, 0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
       0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008]
_ROT = [[0, 36, 3, 41, 18], [1, 44, 10, 45, 2], [62, 6, 43, 15, 61], [28, 55, 25, 21, 56], [27, 20, 39, 8, 14]]
_M = (1 << 64) - 1


def _rol(x: int, n: int) -> int:
    return ((x << n) | (x >> (64 - n))) & _M if n else x


def _permute(a: list[list[int]]) -> None:
    for rc in _RC:
        c = [a[x][0] ^ a[x][1] ^ a[x][2] ^ a[x][3] ^ a[x][4] for x in range(5)]
        d = [c[(x - 1) % 5] ^ _rol(c[(x + 1) % 5], 1) for x in range(5)]
        for x in range(5):
            for y in range(5):
                a[x][y] ^= d[x]
        b = [[0] * 5 for _ in range(5)]
        for x in range(5):
            for y in range(5):
                b[y][(2 * x + 3 * y) % 5] = _rol(a[x][y], _ROT[x][y])
        for x in range(5):
            for y in range(5):
                a[x][y] = b[x][y] ^ (~b[(x + 1) % 5][y] & b[(x + 2) % 5][y])
        a[0][0] ^= rc


def keccak256(data: bytes) -> bytes:
    rate = 136
    padded = bytearray(data) + b"\x01"  # Keccak's pad10*1, with the original (pre-SHA-3) domain byte
    padded += b"\x00" * (-len(padded) % rate)
    padded[-1] |= 0x80
    a = [[0] * 5 for _ in range(5)]
    for off in range(0, len(padded), rate):
        block = padded[off:off + rate]
        for i in range(rate // 8):
            a[i % 5][i // 5] ^= int.from_bytes(block[8 * i:8 * i + 8], "little")
        _permute(a)
    return b"".join(a[i % 5][i // 5].to_bytes(8, "little") for i in range(4))


assert keccak256(b"").hex() == "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"
assert "0x" + keccak256(b"Transfer(address,address,uint256)").hex() == TOPIC["Transfer"]


# ---------------------------------------------------------------- chain data

def rpc(method: str, params: list):
    error = None
    # every endpoint in turn, three rounds: a dropped connection or a failed DNS lookup should not fail the check
    for url in [u for _ in range(3) for u in RPC]:
        if error is not None and url == RPC[0]:
            time.sleep(2)
        req = urllib.request.Request(url, data=json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode(),
                                     headers={"Content-Type": "application/json", "User-Agent": "setaside-check/0.1"})
        try:
            body = json.load(urllib.request.urlopen(req, timeout=30))
        except (OSError, ValueError) as err:
            error = err
            continue
        if "error" not in body:
            return body["result"]
        error = body["error"]
    raise RuntimeError(f"{method}: {error}")


def logs(address, topics, from_block: int) -> list[dict]:
    head = int(rpc("eth_blockNumber", []), 16)
    out = []
    for start in range(from_block, head + 1, SPAN):
        out += rpc("eth_getLogs", [{"address": address, "topics": topics, "fromBlock": hex(start), "toBlock": hex(min(start + SPAN - 1, head))}])
    return out


def words(data: str) -> list[int]:
    d = data[2:]
    return [int(d[i:i + 64], 16) for i in range(0, len(d), 64)]


def addr(word) -> str:
    return "0x" + (format(word, "064x") if isinstance(word, int) else word[2:])[-40:]


_times: dict[int, int] = {}


def block_time(block: int) -> int:
    if block not in _times:
        _times[block] = int(rpc("eth_getBlockByNumber", [hex(block), False])["timestamp"], 16)
    return _times[block]


# A demo deployment (src/demo/FastMonths.sol) names its calendar: months of `month_seconds`, each due `due_offset`
# seconds into the next one. main() sets it; the civil calendar (yyyymm, due on the 20th) otherwise.
FAST = None


def due_at(month: int) -> int:
    if FAST:
        return (month + 1) * FAST["month_seconds"] + FAST["due_offset"]
    y, m = divmod(month, 100)
    y, m = (y + 1, 1) if m == 12 else (y, m + 1)
    return int(datetime(y, m, 20, tzinfo=timezone.utc).timestamp())


def income_id(chain_id: int, tx: str, log_index: int) -> str:
    return "0x" + keccak256(chain_id.to_bytes(32, "big") + int(tx, 16).to_bytes(32, "big") + log_index.to_bytes(32, "big")).hex()


# ---------------------------------------------------------------- checks

def main() -> int:
    global RPC
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--deployment", default="v3")
    args = ap.parse_args()
    dep = json.loads((ROOT / f"deployments/{args.deployment}.json").read_text())
    global FAST
    FAST = dep.get("calendar") if dep.get("calendar", {}).get("month_seconds") else None
    chains = dep["chains"] if "chains" in dep else {dep["chain"]: dep}  # v3 has a desk per chain; older ones one chain
    failures: list[str] = []

    def check(ok: bool, text: str) -> None:
        print(("ok    " if ok else "FAIL  ") + text)
        if not ok:
            failures.append(text)

    for name, c in chains.items():
        RPC = RPCS[name]
        _times.clear()
        print(f"== {LABELS[name]} ==")
        check_chain(c, dep, check)
        print()
    print(f"{len(failures)} check(s) failed" if failures else "all checks passed")
    return 1 if failures else 0


def check_chain(c: dict, dep: dict, check) -> None:
    inbox, reserve, usdc = c["inbox"].lower(), c["reserve"].lower(), c["test_usdc"].lower()
    tax_to, savings_to, spend_to = dep["tax_to"].lower(), dep["savings_to"].lower(), dep["spend_to"].lower()
    start, chain_id = int(c["from_block"]), int(c["chain_id"])
    pad = lambda a: "0x" + a[2:].rjust(64, "0")

    inbox_logs = logs(inbox, [[TOPIC["SetAside"], TOPIC["SplitSkipped"], TOPIC["ReceivedEth"]]], start)
    reserve_logs = logs(reserve, [[TOPIC["Held"], TOPIC["Released"]]], start)
    usdc_in = logs(usdc, [TOPIC["Transfer"], None, pad(inbox)], start)
    usdc_out = logs(usdc, [TOPIC["Transfer"], pad(inbox)], start)
    held_by_tx = {lg["transactionHash"]: words(lg["data"])[0] for lg in reserve_logs if lg["topics"][0] == TOPIC["Held"]}
    out_by_tx: dict[str, list[tuple[str, int]]] = {}
    for lg in usdc_out:
        out_by_tx.setdefault(lg["transactionHash"], []).append((addr(lg["topics"][2]), words(lg["data"])[0]))

    print("1. Splits add up and their money moved")
    splits = [lg for lg in inbox_logs if lg["topics"][0] == TOPIC["SetAside"]]
    for lg in splits:
        token = addr(lg["topics"][2])
        payer, amount, tax, saved, spent = words(lg["data"])
        tx = lg["transactionHash"]
        moved = held_by_tx.get(tx) == tax if tax else True
        if token == usdc:
            outs = out_by_tx.get(tx, [])
            moved = moved and (reserve, tax) in outs and (savings_to, saved) in outs + [(savings_to, 0)] and (spend_to, spent) in outs + [(spend_to, 0)]
        kind = "later-tick split" if addr(payer) == NO_PAYER else "split"
        check(tax + saved + spent == amount and moved,
              f"{kind} {tx[:10]}… {'ETH' if token == ETH else 'tUSDC'}: {amount} = {tax} tax + {saved} saved + {spent} spent, moved as booked")

    print("2. The Reserve holds what was held minus what was released")
    totals: dict[str, int] = {}
    for lg in reserve_logs:
        token = addr(lg["topics"][2])
        value = words(lg["data"])[0]
        totals[token] = totals.get(token, 0) + (value if lg["topics"][0] == TOPIC["Held"] else -value)
    for token, expected in totals.items():
        live = int(rpc("eth_getBalance", [reserve, "latest"]), 16) if token == ETH else \
            int(rpc("eth_call", [{"to": token, "data": "0x70a08231" + reserve[2:].rjust(64, "0")}, "latest"]), 16)
        check(live == expected, f"{'ETH' if token == ETH else 'tUSDC'}: held - released = {expected}, Reserve balance {live}")

    print("3. Releases came on or after the due date and paid only the tax address")
    releases = [lg for lg in reserve_logs if lg["topics"][0] == TOPIC["Released"]]
    for lg in releases:
        month = int(lg["topics"][1], 16)
        amount, to = words(lg["data"])
        when = block_time(int(lg["blockNumber"], 16))
        check(when >= due_at(month) and addr(to) == tax_to,
              f"{month} released {amount} at {datetime.fromtimestamp(when, timezone.utc):%Y-%m-%d %H:%M} UTC (due {datetime.fromtimestamp(due_at(month), timezone.utc):%Y-%m-%d}) to {addr(to)}")
    if not releases:
        print("      no release yet (the first is due on the 20th of the month after the first split)")

    print("4. Every payment into the Inbox was split, refused and reported, covered later, or left as dust")
    split_ids = {lg["topics"][1] for lg in splits}
    skipped_ids = {lg["topics"][1] for lg in inbox_logs if lg["topics"][0] == TOPIC["SplitSkipped"]}
    later = [(addr(lg["topics"][2]), block_time(int(lg["blockNumber"], 16)))
             for lg in splits if addr(words(lg["data"])[0]) == NO_PAYER]
    now = block_time(int(rpc("eth_blockNumber", []), 16))
    payments = [(lg, "tUSDC", usdc) for lg in usdc_in] + \
        [(lg, "ETH", ETH) for lg in inbox_logs if lg["topics"][0] == TOPIC["ReceivedEth"]]
    for lg, symbol, token in payments:
        pid = income_id(chain_id, lg["transactionHash"], int(lg["logIndex"], 16))
        when = block_time(int(lg["blockNumber"], 16))
        state = "split" if pid in split_ids else "refused and reported" if pid in skipped_ids \
            else f"dust, left by the rule (under {DUST[symbol] / 10 ** DECIMALS[symbol]:g} {symbol})" \
            if words(lg["data"])[0] < DUST[symbol] \
            else "covered by a later-tick split" if any(tk == token and t >= when for tk, t in later) \
            else "on its way (younger than a tick)" if now - when < TICK_S else None
        check(state is not None, f"{symbol} payment {lg['transactionHash'][:10]}… at {datetime.fromtimestamp(when, timezone.utc):%Y-%m-%d %H:%M} UTC: {state or 'NOT SPLIT'}")


if __name__ == "__main__":
    sys.exit(main())
