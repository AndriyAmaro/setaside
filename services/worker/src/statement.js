// The statement: every payment an Inbox received, on whichever chain, how the reactive contract split it, and its
// value in reais for the accountant. Pure: no network, no key. The Worker feeds it chain logs and exchange rates; the
// tests feed fixtures.
import { decodeEventLog, encodeAbiParameters, keccak256, parseAbi } from "viem";

export const EVENTS_ABI = parseAbi([
  "event Transfer(address indexed from, address indexed to, uint256 value)",
  "event ReceivedEth(address indexed from, uint256 amount)",
  "event SetAside(bytes32 indexed incomeId, address indexed token, uint256 indexed month, address payer, uint256 amount, uint256 tax, uint256 saved, uint256 spent)",
  "event SplitSkipped(bytes32 indexed incomeId, address indexed token, uint8 reason)",
  "event StatementLine(uint256 indexed month, address indexed token, uint256 income, uint256 tax, uint256 saved, uint256 spent)",
  "event MonthClosed(uint256 indexed month, uint256 tokens)",
  "event MonthReleased(uint256 indexed month, uint256 tokens)",
  "event ReleaseRefused(uint256 indexed month, uint256 dueAt)",
  "event Held(uint256 indexed month, address indexed token, uint256 amount)",
  "event Released(uint256 indexed month, address indexed token, uint256 amount, address to)",
  "event Decided(uint256 indexed chainId, bytes32 indexed id, uint8 indexed what, uint256 detail)",
  "event Tick(uint256 indexed month, uint256 pendingMonths)",
  "event InboxAdded(uint256 indexed chainId, address inbox, uint64 callbackGas)",
  "event RuleSet(uint256 indexed chainId, address indexed token, bool on, uint16 taxBps, uint16 saveBps, uint256 minAmount)",
]);

export const DECIDED = {
  1: "split requested", 2: "skipped: no rule", 3: "skipped: dust", 4: "statement requested", 5: "release requested",
  6: "set aside", 7: "statement on-chain", 8: "reserve released", 9: "release refused: not due yet",
  10: "reconcile requested",
};
const NO_PAYER = "0x0000000000000000000000000000000000000000"; // a split made by Inbox.reconcile on a later tick
const ETH = "0x0000000000000000000000000000000000000000";
export const SKIPPED = { 1: "duplicate", 2: "bad rule", 3: "money not received", 4: "transfer failed" };
export const DUE_DAY = 20;

const big = (v) => (typeof v === "bigint" ? v.toString() : v);

/** One log as a plain JSON row ({chain, block, logIndex, tx, time, name, ...fields as strings}), or null. */
export function decodeRow(chain, log, time) {
  let ev;
  try {
    ev = decodeEventLog({ abi: EVENTS_ABI, data: log.data, topics: log.topics });
  } catch {
    return null;
  }
  const row = { chain, address: log.address.toLowerCase(), block: Number(log.blockNumber), logIndex: Number(log.logIndex), tx: log.transactionHash, time, name: ev.eventName };
  for (const [k, v] of Object.entries(ev.args)) row[k] = typeof v === "string" ? v.toLowerCase() : big(v);
  if (ev.eventName === "Decided") Object.assign(row, { what: DECIDED[ev.args.what] ?? `code ${ev.args.what}`, what_code: ev.args.what });
  if (ev.eventName === "SplitSkipped") row.why = SKIPPED[ev.args.reason] ?? `code ${ev.args.reason}`;
  return row;
}

/** The id the reactive contract gives a payment: keccak256(abi.encode(chainId, txHash, logIndex)). */
export function incomeId(chainId, txHash, logIndex) {
  return keccak256(encodeAbiParameters([{ type: "uint256" }, { type: "uint256" }, { type: "uint256" }], [BigInt(chainId), BigInt(txHash), BigInt(logIndex)]));
}

/** yyyymm of a unix time, UTC, and the due date of a month's tax (00:00 UTC on the 20th of the next month). */
export const monthOf = (t) => { const d = new Date(t * 1000); return d.getUTCFullYear() * 100 + d.getUTCMonth() + 1; };
export const dueAt = (month) => Date.UTC(Math.floor(month / 100), month % 100, DUE_DAY) / 1000; // JS months are 0-based
export const previousMonth = (m) => (m % 100 === 1 ? (Math.floor(m / 100) - 1) * 100 + 12 : m - 1);

/**
 * The page's model. `desks` lists the chains with an Inbox: { key (the chain name rows carry), chainId, label,
 * blockS (seconds a block), tokens: { address (lowercase, address(0) for ETH): { symbol, decimals } } }.
 * `ptax` maps a month to the dollar's PTAX buy rate the accountant converts that month's income with;
 * `usd` maps a payment's id to the token's dollar price at the time (1 for a dollar token).
 * Tokens and rules are named with their chain ("base:0x61b1..."): an address means nothing on another chain.
 */
export function buildStatement(rows, { desks, ptax = {}, usd = {}, now }) {
  const deskOf = Object.fromEntries(desks.map((d) => [d.key, d]));
  const keyOfChainId = Object.fromEntries(desks.map((d) => [String(d.chainId), d.key]));
  const byId = new Map();
  const ensure = (id) => byId.get(id) ?? byId.set(id, { id, steps: [] }).get(id);
  const unit = (chain, token) => deskOf[chain]?.tokens[token] ?? { symbol: token.slice(0, 8), decimals: 18 };
  const amount = (chain, token, raw) => Number(raw) / 10 ** unit(chain, token).decimals;
  const months = {};
  const month = (m) => (months[m] ??= { month: m, dueAt: dueAt(m), lines: {}, desks: {} });
  const deskMonth = (m, chain) => (month(m).desks[chain] ??= { chain, label: deskOf[chain]?.label ?? chain, held: {}, released: {}, closed: false, closedTx: null, releasedTx: null });
  const rules = {};
  let lastTick = null, ticks = 0;

  for (const r of rows.slice().sort((a, b) => a.time - b.time || a.block - b.block || a.logIndex - b.logIndex)) {
    if ((r.name === "Transfer" || r.name === "ReceivedEth") && deskOf[r.chain]) {
      const p = ensure(incomeId(deskOf[r.chain].chainId, r.tx, r.logIndex));
      const token = r.name === "Transfer" ? r.address : ETH;
      Object.assign(p, { chain: r.chain, token, payer: r.from, receivedAt: r.time, paidTx: r.tx, paidBlock: r.block });
      p.amount = amount(r.chain, token, r.value ?? r.amount);
      p.steps.push(step(r, "payment received"));
    } else if (r.name === "Decided" && INCOME_CODES.has(Number(r.what_code))) {
      const p = ensure(r.id); // may come before the payment's row: the chains' clocks differ by a second or so
      p.steps.push(step(r, r.what));
      if (r.what.startsWith("skipped")) p.skipped = r.what;
    } else if (r.name === "SetAside") {
      const p = ensure(r.incomeId);
      Object.assign(p, { month: Number(r.month), tax: amount(r.chain, r.token, r.tax), saved: amount(r.chain, r.token, r.saved), spent: amount(r.chain, r.token, r.spent), splitTx: r.tx, splitBlock: r.block, splitAt: r.time });
      p.chain ??= r.chain;
      p.token ??= r.token;
      p.amount ??= amount(r.chain, r.token, r.amount);
      if (r.payer === NO_PAYER) p.reconciled = true;
      p.steps.push(step(r, p.reconciled ? "split on a later tick" : "split done"));
    } else if (r.name === "SplitSkipped" && byId.has(r.incomeId)) {
      byId.get(r.incomeId).skipped = `refused by the Inbox: ${r.why}`;
      byId.get(r.incomeId).steps.push(step(r, `split refused: ${r.why}`));
    } else if (r.name === "Held") {
      const d = deskMonth(Number(r.month), r.chain);
      d.held[r.token] = (d.held[r.token] ?? 0) + amount(r.chain, r.token, r.amount);
    } else if (r.name === "Released") {
      const d = deskMonth(Number(r.month), r.chain);
      d.released[r.token] = (d.released[r.token] ?? 0) + amount(r.chain, r.token, r.amount);
      d.releasedTx = r.tx;
    } else if (r.name === "MonthClosed") {
      const d = deskMonth(Number(r.month), r.chain);
      if (!d.closed) Object.assign(d, { closed: true, closedTx: r.tx, closedAt: r.time });
    } else if (r.name === "Tick") {
      ticks += 1;
      lastTick = { time: r.time, tx: r.tx, pending: Number(r.pendingMonths) };
    } else if (r.name === "RuleSet" && keyOfChainId[r.chainId]) {
      const chain = keyOfChainId[r.chainId];
      rules[`${chain}:${r.token}`] = { chain, token: r.token, symbol: unit(chain, r.token).symbol, on: r.on, taxBps: Number(r.taxBps), saveBps: Number(r.saveBps), min: amount(chain, r.token, r.minAmount) };
    }
  }

  for (const p of byId.values()) p.steps.sort((a, b) => (STAGE[a.what] ?? 9) - (STAGE[b.what] ?? 9) || a.time - b.time);
  const incomes = [...byId.values()].filter((p) => p.paidTx || p.splitTx).map((p) => {
    const m = p.month ?? monthOf(p.receivedAt ?? p.splitAt);
    const rate = ptax[m] ?? null; // the month's conversion rate (see the Worker: previous month's first half)
    const price = usd[p.id] ?? null;
    const brl = (x) => (x === undefined || rate === null || price === null ? null : round2(x * price * rate));
    const desk = deskOf[p.chain];
    const loopS = p.splitBlock && p.paidBlock && desk ? round2((p.splitBlock - p.paidBlock) * desk.blockS) : null;
    return { ...p, month: m, chainLabel: desk?.label ?? p.chain, symbol: unit(p.chain, p.token).symbol, usdPrice: price, ptax: rate, brl: brl(p.amount), brlTax: brl(p.tax), loopS };
  }).sort((a, b) => (b.receivedAt ?? b.splitAt) - (a.receivedAt ?? a.splitAt));

  // A later-tick split has no payer: it covers the earlier payments of its token on its chain that the reactive
  // contract never saw (it was paused), which then show as split by it instead of waiting forever. Counted once.
  for (const r of incomes.filter((p) => p.reconciled).sort((a, b) => a.splitAt - b.splitAt)) {
    const missed = incomes.filter((p) => !p.splitTx && !p.skipped && !p.reconciledBy && p.chain === r.chain && p.token === r.token && p.receivedAt <= r.splitAt);
    for (const p of missed) p.reconciledBy = r.splitTx;
    r.missed = missed.map((p) => p.paidTx);
  }

  for (const p of incomes) {
    if (!p.splitTx) continue;
    const m = month(p.month);
    deskMonth(p.month, p.chain);
    const line = (m.lines[`${p.chain}:${p.symbol}`] ??= { chain: p.chain, chainLabel: p.chainLabel, symbol: p.symbol, income: 0, tax: 0, saved: 0, spent: 0, brl: 0, brlTax: 0, count: 0 });
    line.income += p.amount; line.tax += p.tax; line.saved += p.saved; line.spent += p.spent; line.count += 1;
    if (p.brl !== null) { line.brl += p.brl; line.brlTax += p.brlTax; }
  }
  for (const m of Object.values(months)) {
    const list = Object.values(m.desks);
    for (const d of list) {
      d.locked = Object.entries(d.held).map(([t, v]) => ({ symbol: unit(d.chain, t).symbol, amount: v - (d.released[t] ?? 0) })).filter((x) => x.amount > 0);
    }
    m.closed = list.length > 0 && list.every((d) => d.closed);
    const reserves = list.filter((d) => Object.keys(d.held).length);
    m.state = reserves.length && reserves.every((d) => d.releasedTx) ? "released"
      : now >= m.dueAt ? "due, release on the next tick" : m.closed ? "closed, reserve locked" : "open";
  }
  return { incomes, months: Object.values(months).sort((a, b) => b.month - a.month), lastTick, ticks, rules };
}

const INCOME_CODES = new Set([1, 2, 3, 6]); // Decided codes about a payment (the others are about a month)
// A payment only moves forward through these, so its steps sort by stage, then time
const STAGE = { "payment received": 0, "split requested": 1, "skipped: no rule": 1, "skipped: dust": 1, "split done": 2, "split on a later tick": 2, "set aside": 3 };
const round2 = (x) => Math.round(x * 100) / 100;
const step = (r, what) => ({ chain: r.chain, what, block: r.block, tx: r.tx, time: r.time });

/** The month's statement as CSV for the accountant (one row per payment, on every chain). */
export function statementCsv(statement, month) {
  const head = "received_at_utc,chain,payer,token,amount,usd_price,ptax_buy,brl,tax_reserved,saved,spent,payment_tx,split_tx";
  const rows = statement.incomes.filter((p) => p.month === month && p.splitTx).map((p) => [
    new Date((p.receivedAt ?? p.splitAt) * 1000).toISOString().replace(".000Z", "Z"), p.chainLabel, p.payer ?? "", p.symbol, p.amount, p.usdPrice ?? "", p.ptax ?? "",
    p.brl ?? "", p.tax, p.saved, p.spent, p.paidTx ?? "", p.splitTx,
  ].join(","));
  return [head, ...rows].join("\n") + "\n";
}
