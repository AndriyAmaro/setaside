import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { buildStatement, decodeRow, dueAt, incomeId, monthOf, previousMonth, statementCsv } from "../src/statement.js";

// The first live v3 loop on 2026-11-13: 40 tUSDC paid to the Inbox on Base Sepolia and 40 to the one on Ethereum
// Sepolia, both split by the one reactive contract on Lasna.
const fixture = JSON.parse(readFileSync(new URL("./fixtures/live-v3.json", import.meta.url)));
const rows = fixture.map(({ chain, log, time }) => decodeRow(chain, log, time)).filter(Boolean);
const BASE_USDC = "0x61b133c21bbb8066184191ed9785e6c2459ffe49";
const SEPOLIA_USDC = "0x03d4086548837e73b331c4daefbe4a3f9d04f53a";
const ETH = "0x0000000000000000000000000000000000000000";
const eth = { symbol: "ETH", decimals: 18 };
const desks = [
  { key: "base", chainId: 84532, label: "Base Sepolia", blockS: 0.2, tokens: { [BASE_USDC]: { symbol: "tUSDC", decimals: 6 }, [ETH]: eth } },
  { key: "sepolia", chainId: 11155111, label: "Ethereum Sepolia", blockS: 12, tokens: { [SEPOLIA_USDC]: { symbol: "tUSDC", decimals: 6 }, [ETH]: eth } },
];

test("every payment's id is the one the reactive contract computed, with its own chain id", () => {
  for (const d of desks) {
    const paid = rows.find((r) => r.name === "Transfer" && r.chain === d.key);
    const split = rows.find((r) => r.name === "SetAside" && r.chain === d.key);
    assert.equal(incomeId(d.chainId, paid.tx, paid.logIndex), split.incomeId, d.label);
  }
});

test("both live payments are followed from the Transfer to the split, each on its own chain", () => {
  const ids = rows.filter((r) => r.name === "SetAside").map((r) => r.incomeId);
  const s = buildStatement(rows, { desks, ptax: { 202611: 5.0515 }, usd: Object.fromEntries(ids.map((id) => [id, 1])), now: 1794600000 });
  assert.equal(s.incomes.length, 2);
  const on = (chain) => s.incomes.find((p) => p.chain === chain);
  for (const p of [on("base"), on("sepolia")]) {
    assert.deepEqual([p.symbol, p.amount, p.tax, p.saved, p.spent, p.month], ["tUSDC", 40, 11, 8, 21, 202611]);
    assert.deepEqual(p.steps.map((x) => x.what), ["payment received", "split requested", "split done", "set aside"]);
    assert.equal(p.brl, 202.06);
  }
  assert.equal(on("base").loopS, 3, "15 Base Sepolia blocks");
  assert.equal(on("sepolia").loopS, 12, "the next Ethereum Sepolia block");
  assert.equal(on("sepolia").chainLabel, "Ethereum Sepolia");
  const nov = s.months.find((m) => m.month === 202611);
  assert.equal(nov.lines["base:tUSDC"].income, 40);
  assert.equal(nov.lines["sepolia:tUSDC"].income, 40, "the same symbol on two chains stays two lines");
  assert.deepEqual(nov.desks.sepolia.locked, [{ symbol: "tUSDC", amount: 11 }]);
  assert.equal(nov.state, "open");
  assert.deepEqual(s.rules[`sepolia:${SEPOLIA_USDC}`], { chain: "sepolia", token: SEPOLIA_USDC, symbol: "tUSDC", on: true, taxBps: 2750, saveBps: 2000, min: 10 });
  assert.equal(Object.keys(s.rules).length, 4, "tUSDC and ETH on each chain");
  const csv = statementCsv(s, 202611);
  assert.match(csv, /^received_at_utc,chain,payer,/);
  assert.match(csv, /\n2026-11-13T\d\d:\d\d:\d\dZ,Ethereum Sepolia,0xfc3a[0-9a-f]+,tUSDC,40,1,5\.0515,202\.06,11,8,21,0xe559/);
  assert.match(csv, /\n2026-11-13T\d\d:\d\d:\d\dZ,Base Sepolia,0xfc3a[0-9a-f]+,tUSDC,40,/);
});

test("months, due dates and the states of a month's reserves across chains", () => {
  assert.equal(monthOf(1796083199), 202611);
  assert.equal(monthOf(1796083200), 202612);
  assert.equal(dueAt(202611), 1797724800); // 2026-12-20 00:00 UTC
  assert.equal(dueAt(202612), 1800403200); // 2027-01-20
  assert.equal(previousMonth(202701), 202612);
  const tick = { chain: "lasna", block: 1, logIndex: 0, tx: "0xt", name: "Tick", month: "202612", pendingMonths: "2", time: 1796090000 };
  const closed = (chain, tx) => ({ chain, block: 2, logIndex: 0, tx, name: "MonthClosed", month: "202611", tokens: "1", time: 1796090002 });
  const half = buildStatement([...rows, tick, closed("base", "0xc1")], { desks, now: 1796090100 });
  const halfNov = half.months.find((m) => m.month === 202611);
  assert.equal(halfNov.desks.base.closed, true);
  assert.equal(halfNov.closed, false, "closed only when every chain's statement is on-chain");
  const due = buildStatement([...rows, tick, closed("base", "0xc1"), closed("sepolia", "0xc2")], { desks, now: 1797724900 });
  const nov = due.months.find((m) => m.month === 202611);
  assert.equal(nov.closed, true);
  assert.equal(nov.desks.sepolia.closedTx, "0xc2");
  assert.equal(nov.state, "due, release on the next tick");
  assert.equal(due.ticks, 1);
  assert.equal(due.incomes[0].brl, null, "no rate yet: no made-up value");
  const released = (chain, tx) => ({ chain, block: 3, logIndex: 0, tx, name: "Released", month: "202611", token: chain === "base" ? BASE_USDC : SEPOLIA_USDC, amount: "11000000", to: "0xtax", time: 1797730000 });
  assert.equal(buildStatement([...rows, released("base", "0xr1")], { desks, now: 1797730100 }).months[0].state, "due, release on the next tick", "one chain released, one still due");
  assert.equal(buildStatement([...rows, released("base", "0xr1"), released("sepolia", "0xr2")], { desks, now: 1797730100 }).months[0].state, "released");
});

test("a payment missed while the reactive contract was paused is shown as split by the later tick on its chain, once", () => {
  const at = (chain, token, time, block, extra) => ({ chain, address: token, block, logIndex: 0, time, ...extra });
  const missed = at("base", BASE_USDC, 1794500000, 100, { name: "Transfer", tx: "0xaa", from: "0xbb", to: "0xinbox", value: "1000000000" });
  const missedThere = at("sepolia", SEPOLIA_USDC, 1794500000, 50, { name: "Transfer", tx: "0xee", from: "0xbb", to: "0xinbox2", value: "5000000" });
  const later = at("base", "0xinbox", 1794510000, 200, { name: "SetAside", tx: "0xcc", incomeId: "0xdd", token: BASE_USDC, month: "202611",
    payer: "0x0000000000000000000000000000000000000000", amount: "1000000000", tax: "275000000", saved: "200000000", spent: "525000000" });
  const s = buildStatement([missed, missedThere, later], { desks, now: 1794520000 });
  assert.equal(s.incomes.find((p) => p.paidTx === "0xaa").reconciledBy, "0xcc");
  assert.equal(s.incomes.find((p) => p.paidTx === "0xee").reconciledBy, undefined, "a split on Base covers nothing on Sepolia");
  const split = s.incomes.find((p) => p.splitTx === "0xcc");
  assert.deepEqual(split.missed, ["0xaa"]);
  assert.deepEqual(split.steps.map((x) => x.what), ["split on a later tick"]);
  assert.equal(s.months.find((m) => m.month === 202611).lines["base:tUSDC"].income, 1000, "once, not twice");
});
