import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { buildStatement, decodeRow, dueAt, incomeId, monthOf, previousMonth, statementCsv } from "../src/statement.js";

// The first live loop on 2026-11-12: 1000 tUSDC paid to the Inbox, split by the reactive contract.
const fixture = JSON.parse(readFileSync(new URL("./fixtures/live-1.json", import.meta.url)));
const rows = fixture.map(({ chain, log, time }) => decodeRow(chain, log, time)).filter(Boolean);
const USDC = "0x6120808b34f463f8354bfcf5549ca4fab63eb432";
const ETH = "0x0000000000000000000000000000000000000000";
const tokens = { [USDC]: { symbol: "tUSDC", decimals: 6 }, [ETH]: { symbol: "ETH", decimals: 18 } };

test("the payment's id is the one the reactive contract computed", () => {
  const paid = rows.find((r) => r.name === "Transfer");
  const split = rows.find((r) => r.name === "SetAside");
  assert.equal(incomeId(paid.tx, paid.logIndex), split.incomeId);
});

test("the live payment is followed from the Transfer to the split, with the loop time", () => {
  const id = rows.find((r) => r.name === "SetAside").incomeId;
  const s = buildStatement(rows, { tokens, ptax: { 202611: 5.0515 }, usd: { [id]: 1 }, now: 1794486000 });
  assert.equal(s.incomes.length, 1);
  const p = s.incomes[0];
  assert.deepEqual([p.symbol, p.amount, p.tax, p.saved, p.spent, p.month], ["tUSDC", 1000, 275, 200, 525, 202611]);
  assert.equal(p.loopS, 1.4, "7 Base Sepolia blocks");
  assert.equal(p.brl, 5051.5);
  assert.equal(p.brlTax, 1389.16);
  assert.deepEqual(p.steps.map((x) => x.what), ["payment received", "split requested", "split done", "set aside"]);
  const nov = s.months.find((m) => m.month === 202611);
  assert.equal(nov.lines.tUSDC.income, 1000);
  assert.deepEqual(nov.locked, [{ symbol: "tUSDC", amount: 275 }]);
  assert.equal(nov.state, "open");
  assert.deepEqual(s.rules[USDC], { on: true, taxBps: 2750, saveBps: 2000, min: 10 });
  assert.match(statementCsv(s, 202611), /^received_at_utc,.*\n2026-11-12T\d\d:\d\d:\d\dZ,0xfc3a.*,tUSDC,1000,1,5\.0515,5051\.5,275,200,525,0xe1df/);
});

test("months, due dates and the states of a month's reserve", () => {
  assert.equal(monthOf(1796083199), 202611);
  assert.equal(monthOf(1796083200), 202612);
  assert.equal(dueAt(202611), 1797724800); // 2026-12-20 00:00 UTC
  assert.equal(dueAt(202612), 1800403200); // 2027-01-20
  assert.equal(previousMonth(202701), 202612);
  const tick = { chain: "lasna", block: 1, logIndex: 0, tx: "0xt", name: "Tick", month: "202612", pendingMonths: "1" };
  const closed = { chain: "base", block: 2, logIndex: 0, tx: "0xc", name: "MonthClosed", month: "202611", tokens: "1" };
  const due = buildStatement([...rows, { ...tick, time: 1796090000 }, { ...closed, time: 1796090002 }], { tokens, now: 1797724900 });
  const nov = due.months.find((m) => m.month === 202611);
  assert.equal(nov.closed, true);
  assert.equal(nov.state, "due, release on the next tick");
  assert.equal(due.ticks, 1);
  assert.equal(due.incomes[0].brl, null, "no rate yet: no made-up value");
});

test("a payment missed while the reactive contract was paused is shown as split by the later tick, counted once", () => {
  const at = (time, block, extra) => ({ chain: "base", address: USDC, block, logIndex: 0, time, ...extra });
  const missed = at(1794500000, 100, { name: "Transfer", tx: "0xaa", from: "0xbb", to: "0xinbox", value: "1000000000" });
  const later = at(1794510000, 200, { name: "SetAside", address: "0xinbox", tx: "0xcc", incomeId: "0xdd", token: USDC, month: "202611",
    payer: "0x0000000000000000000000000000000000000000", amount: "1000000000", tax: "275000000", saved: "200000000", spent: "525000000" });
  const s = buildStatement([missed, later], { tokens, now: 1794520000 });
  const paid = s.incomes.find((p) => p.paidTx === "0xaa");
  const split = s.incomes.find((p) => p.splitTx === "0xcc");
  assert.equal(paid.reconciledBy, "0xcc");
  assert.deepEqual(split.missed, ["0xaa"]);
  assert.deepEqual(split.steps.map((x) => x.what), ["split on a later tick"]);
  assert.equal(s.months.find((m) => m.month === 202611).lines.tUSDC.income, 1000, "once, not twice");
});
