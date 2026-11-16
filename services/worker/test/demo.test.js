import { test } from "node:test";
import assert from "node:assert/strict";
import { DEMO, demoSlot, splitOf } from "../src/demo.js";

const NOON = Date.UTC(2026, 10, 16, 12) / 1000;

test("a demo payment goes out at most once a minute", () => {
  const first = demoSlot({}, NOON);
  assert.deepEqual(first, { ok: true, state: { last: NOON, day: "2026-11-16", count: 1 } });
  assert.deepEqual(demoSlot(first.state, NOON + 59), { ok: false, retryAfter: 1 });
  assert.equal(demoSlot(first.state, NOON + 60).ok, true);
});

test("and at most ten times a UTC day, counted afresh the next day", () => {
  const full = { last: NOON - 3600, day: "2026-11-16", count: DEMO.perDay };
  assert.deepEqual(demoSlot(full, NOON), { ok: false, retryAfter: 12 * 3600 });
  const tomorrow = demoSlot(full, NOON + 12 * 3600);
  assert.deepEqual(tomorrow, { ok: true, state: { last: NOON + 12 * 3600, day: "2026-11-17", count: 1 } });
});

test("the split found is the one of the demo payer's payment, whatever the address case", () => {
  const payer = "0xfab57AbC4f0aCbd35B1c186d4281aCa035cb4Cf3";
  const log = (who, amount) => ({ args: { payer: who, amount }, transactionHash: `${who}-${amount}` });
  const logs = [log("0x0000000000000000000000000000000000000001", DEMO.units), log(payer, 20_000_000n), log(payer.toLowerCase(), DEMO.units)];
  assert.equal(splitOf(logs, payer, DEMO.units), logs[2]);
  assert.equal(splitOf(logs.slice(0, 2), payer, DEMO.units), undefined);
});
