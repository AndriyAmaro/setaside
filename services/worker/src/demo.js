// The no-wallet demo: on a visitor's click the funding wallet pays a small test payment into the Inbox, so anyone can
// watch the reactive contract split it without a wallet or test ETH. The Worker only pays, like any payer would; the
// split is still the reactive contract's. Rate-limited, and the test dollar's faucet (100 a day) caps it too.
export const DEMO = { units: 10_000_000n, gapS: 60, perDay: 10 }; // 10 tUSDC: the rule's minimum for a split

/** Whether a demo payment may go out at `nowS`, given the last one and today's count (UTC); the new state if so. */
export function demoSlot({ last = 0, day = "", count = 0 } = {}, nowS) {
  const today = new Date(nowS * 1000).toISOString().slice(0, 10);
  const used = day === today ? count : 0;
  if (nowS - last < DEMO.gapS) return { ok: false, retryAfter: DEMO.gapS - (nowS - last) };
  if (used >= DEMO.perDay) return { ok: false, retryAfter: 86_400 - (nowS % 86_400) };
  return { ok: true, state: { last: nowS, day: today, count: used + 1 } };
}

/** The Inbox's SetAside event (decoded by viem) that split `payer`'s payment of `units`, or undefined. */
export const splitOf = (logs, payer, units) =>
  logs.find((l) => l.args.payer.toLowerCase() === payer.toLowerCase() && l.args.amount === units);
