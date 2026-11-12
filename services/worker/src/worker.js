// Cloudflare Worker for SetAside. It is not in the loop: payments are split, statements closed and reserves released by
// the reactive contract on Reactive Lasna, from events and the network's own clock. Every 5 minutes this Worker:
//   - indexes the loop's events on both chains into a journal (a Durable Object);
//   - prices each payment in reais for the accountant (dollar price at the time, the Central Bank's PTAX);
//   - keeps the two paying contracts funded (the reactive contract in lREACT, the Inbox in ETH) every 30 minutes.
// GET / is the statement page, GET /api/statement its data, GET /statement/<yyyymm>.csv a month for the accountant.
import { DurableObject } from "cloudflare:workers";
import { createPublicClient, createWalletClient, defineChain, http, parseAbi, parseEther, toHex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { baseSepolia } from "viem/chains";
import { buildStatement, decodeRow, previousMonth, statementCsv } from "./statement.js";
import PAGE from "./page.html";

const USER_AGENT = "setaside-worker/1.0";
const TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef";
const ETH = "0x0000000000000000000000000000000000000000";
const SYSTEM = "0x8888888888888888888888888888888888888888";
const LOG_SPAN = 25_000; // blocks per eth_getLogs call: Lasna refuses spans over 30k
const SAFE_LAG = { base: 10, lasna: 3 };
const FUNDING = {
  reactive: { low: parseEther("0.05"), amount: parseEther("0.1"), reserve: parseEther("0.05") }, // lREACT
  inbox: { low: parseEther("0.0005"), amount: parseEther("0.001"), reserve: parseEther("0.0005") }, // ETH
};
const ABI = parseAbi(["function debt(address) view returns (uint256)", "function coverDebt()"]);

const lasna = defineChain({
  id: 5318007,
  name: "Reactive Lasna",
  nativeCurrency: { name: "lREACT", symbol: "lREACT", decimals: 18 },
  rpcUrls: { default: { http: ["https://lasna-rpc.rnk.dev/"] } },
});

/** The loop's events, decoded, and a key-value table for cursors, rates and the snapshot. */
export class Journal extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sql.exec("CREATE TABLE IF NOT EXISTS rows (chain TEXT, block INTEGER, log_index INTEGER, json TEXT, PRIMARY KEY (chain, block, log_index))");
    this.sql.exec("CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT)");
  }
  get(k) {
    return this.sql.exec("SELECT v FROM kv WHERE k = ?", k).toArray()[0]?.v ?? null;
  }
  put(k, v) {
    this.sql.exec("INSERT OR REPLACE INTO kv VALUES (?, ?)", k, v);
  }
  withPrefix(prefix) {
    const rows = this.sql.exec("SELECT k, v FROM kv WHERE substr(k, 1, ?) = ?", prefix.length, prefix).toArray();
    return Object.fromEntries(rows.map((r) => [r.k, r.v]));
  }
  append(stream, chain, toBlock, rows) {
    this.ctx.storage.transactionSync(() => {
      for (const r of rows) this.sql.exec("INSERT OR IGNORE INTO rows VALUES (?, ?, ?, ?)", chain, r.block, r.logIndex, JSON.stringify(r));
      this.put(`cursor:${stream}`, String(toBlock));
    });
  }
  rows() {
    return this.sql.exec("SELECT json FROM rows").toArray().map((r) => JSON.parse(r.json));
  }
}

// one journal per deployment: a redeploy names a fresh one (JOURNAL_NAME), so old cursors and rows never mix in
const journalOf = (env) => env.JOURNAL.get(env.JOURNAL.idFromName(env.JOURNAL_NAME ?? "statement"));
const tokensOf = (env) => JSON.parse(env.TOKENS);

function clients(env) {
  const base = createPublicClient({ chain: baseSepolia, transport: http(env.BASE_RPC) });
  const baseLogs = createPublicClient({ chain: baseSepolia, transport: http(env.BASE_LOGS_RPC) }); // getLogs over 200 blocks
  const reactive = createPublicClient({ chain: lasna, transport: http(env.LASNA_RPC) });
  const account = env.OWNER_KEY ? privateKeyToAccount(env.OWNER_KEY) : null;
  const baseWallet = account && createWalletClient({ account, chain: baseSepolia, transport: http(env.BASE_RPC) });
  const lasnaWallet = account && createWalletClient({ account, chain: lasna, transport: http(env.LASNA_RPC) });
  return { base, baseLogs, reactive, baseWallet, lasnaWallet };
}

async function getJson(url) {
  const res = await fetch(url, { headers: { "User-Agent": USER_AGENT } });
  if (!res.ok) throw new Error(`${new URL(url).host}: HTTP ${res.status}`);
  return res.json();
}

/** Reads new logs of each stream from its cursor: the Inbox and Reserve, payments into the Inbox, the reactive contract. */
async function index(env, c, journal) {
  const inboxTopic = `0x${env.INBOX.slice(2).toLowerCase().padStart(64, "0")}`;
  const tokens = Object.keys(tokensOf(env)).filter((t) => t !== ETH);
  const streams = [
    { stream: "base", chain: "base", client: c.baseLogs, filter: { address: [env.INBOX, env.RESERVE] }, from: env.FROM_BLOCK },
    { stream: "payments", chain: "base", client: c.baseLogs, filter: { address: tokens, topics: [TRANSFER, null, inboxTopic] }, from: env.FROM_BLOCK },
    { stream: "lasna", chain: "lasna", client: c.reactive, filter: { address: [env.REACTIVE] }, from: env.LASNA_FROM_BLOCK },
  ];
  for (const { stream, chain, client, filter, from } of streams) {
    const cursor = Number((await journal.get(`cursor:${stream}`)) ?? Number(from) - 1);
    const head = Number(await client.getBlockNumber()) - SAFE_LAG[chain];
    if (head <= cursor) continue;
    const to = Math.min(head, cursor + LOG_SPAN);
    const logs = await client.request({ method: "eth_getLogs", params: [{ ...filter, fromBlock: toHex(cursor + 1), toBlock: toHex(to) }] });
    const rows = [];
    for (const log of logs) {
      // Lasna fills blockTimestamp with 0x0, so a zero means "ask the block"
      const time = Number(log.blockTimestamp ?? 0) || Number((await client.getBlock({ blockNumber: BigInt(log.blockNumber) })).timestamp);
      const row = decodeRow(chain, log, time);
      if (row) rows.push(row);
    }
    await journal.append(stream, chain, to, rows);
  }
}

/**
 * The dollar rate the accountant converts a month's foreign income with: the Central Bank's PTAX buy rate on the last
 * business day of the first half of the previous month (the rule Receita Federal sets for income received in foreign
 * currency). Shown with the source date; the page says it is for the accountant, not tax advice.
 */
async function ptaxFor(month) {
  const prev = previousMonth(month);
  const y = Math.floor(prev / 100), m = String(prev % 100).padStart(2, "0");
  const url = "https://olinda.bcb.gov.br/olinda/servico/PTAX/versao/v1/odata/CotacaoDolarPeriodo(dataInicial=@dataInicial,dataFinalCotacao=@dataFinalCotacao)"
    + `?@dataInicial='${m}-01-${y}'&@dataFinalCotacao='${m}-15-${y}'&$format=json&$select=cotacaoCompra,dataHoraCotacao`;
  const quotes = (await getJson(url)).value;
  if (!quotes?.length) throw new Error(`no PTAX quote for the first half of ${prev}`);
  const last = quotes.at(-1);
  return { rate: last.cotacaoCompra, date: last.dataHoraCotacao.slice(0, 10) };
}

/** The token's dollar price when a payment landed: 1 for a dollar token, else the Coinbase one-minute close. */
async function usdAt(spec, time) {
  if (typeof spec.usd === "number") return spec.usd;
  const minute = Math.floor(time / 60) * 60;
  const iso = (t) => new Date(t * 1000).toISOString();
  const candles = await getJson(`https://api.exchange.coinbase.com/products/${spec.usd}/candles?granularity=60&start=${iso(minute - 300)}&end=${iso(minute + 60)}`);
  if (!candles.length) throw new Error(`no ${spec.usd} candle near ${iso(minute)}`);
  return candles.sort((a, b) => b[0] - a[0]).find((k) => k[0] <= minute)?.[4] ?? candles.at(-1)[4];
}

/** Fills the rates the statement needs and does not have yet (a failed lookup is retried on the next run). */
async function prices(env, journal, rows) {
  const tokens = tokensOf(env);
  const draft = buildStatement(rows, { tokens, now: Math.floor(Date.now() / 1000) });
  const kv = await journal.withPrefix("rate:");
  for (const p of draft.incomes) {
    if (!kv[`rate:ptax:${p.month}`]) {
      try {
        kv[`rate:ptax:${p.month}`] = JSON.stringify(await ptaxFor(p.month));
        await journal.put(`rate:ptax:${p.month}`, kv[`rate:ptax:${p.month}`]);
      } catch (err) { console.warn(`PTAX ${p.month}: ${err.message}`); }
    }
    const spec = tokens[p.token];
    if (spec && !kv[`rate:usd:${p.id}`]) {
      try {
        kv[`rate:usd:${p.id}`] = String(await usdAt(spec, p.receivedAt ?? p.splitAt));
        await journal.put(`rate:usd:${p.id}`, kv[`rate:usd:${p.id}`]);
      } catch (err) { console.warn(`USD price of ${p.id}: ${err.message}`); }
    }
  }
  const ptax = {}, ptaxDates = {}, usd = {};
  for (const [k, v] of Object.entries(kv)) {
    if (k.startsWith("rate:ptax:")) { const r = JSON.parse(v); ptax[k.slice(10)] = r.rate; ptaxDates[k.slice(10)] = r.date; }
    else if (k.startsWith("rate:usd:")) usd[k.slice(9)] = Number(v);
  }
  return { ptax, ptaxDates, usd };
}

async function money(env, c) {
  const owner = c.baseWallet?.account.address ?? env.OWNER;
  const [reactive, reactiveDebt, lasnaWallet, inbox, inboxDebt, baseWallet] = await Promise.all([
    c.reactive.getBalance({ address: env.REACTIVE }),
    c.reactive.readContract({ address: SYSTEM, abi: ABI, functionName: "debt", args: [env.REACTIVE] }),
    c.reactive.getBalance({ address: owner }),
    c.base.getBalance({ address: env.INBOX }),
    c.base.readContract({ address: env.PROXY, abi: ABI, functionName: "debt", args: [env.INBOX] }),
    c.base.getBalance({ address: owner }),
  ]);
  return { reactive, reactiveDebt, lasnaWallet, inbox, inboxDebt, baseWallet };
}

const topUp = (balance, low, amount, wallet, reserve) => (balance < low && wallet >= amount + reserve ? amount : 0n);

async function keepFunded(env, c, f) {
  const plans = [
    // Lasna refuses EIP-1559 transactions with a zero tip ("Missing or invalid parameters"): send legacy ones there
    { name: "reactive", client: c.reactive, signer: c.lasnaWallet, to: env.REACTIVE, debt: f.reactiveDebt, tx: { type: "legacy" },
      send: topUp(f.reactive, FUNDING.reactive.low, FUNDING.reactive.amount, f.lasnaWallet, FUNDING.reactive.reserve) },
    { name: "inbox", client: c.base, signer: c.baseWallet, to: env.INBOX, debt: f.inboxDebt, fund: true,
      send: topUp(f.inbox, FUNDING.inbox.low, FUNDING.inbox.amount, f.baseWallet, FUNDING.inbox.reserve) },
  ];
  for (const p of plans) {
    if (p.send > 0n) {
      // the Inbox counts plain ETH as income, so its gas money goes through fund()
      const hash = p.fund
        ? await p.signer.writeContract({ address: p.to, abi: parseAbi(["function fund() payable"]), functionName: "fund", value: p.send, ...p.tx })
        : await p.signer.sendTransaction({ to: p.to, value: p.send, ...p.tx });
      await p.client.waitForTransactionReceipt({ hash });
      console.log(`funded ${p.name} with ${p.send}: ${hash}`);
    }
    if (p.debt > 0n) {
      const hash = await p.signer.writeContract({ address: p.to, abi: ABI, functionName: "coverDebt", ...p.tx });
      await p.client.waitForTransactionReceipt({ hash });
      console.log(`covered ${p.name} debt ${p.debt}: ${hash}`);
    }
  }
}

async function record(env, when) {
  const c = clients(env);
  const journal = journalOf(env);
  await index(env, c, journal);
  const rows = await journal.rows();
  const rates = await prices(env, journal, rows);
  const now = Math.floor(Date.now() / 1000);
  const statement = buildStatement(rows, { tokens: tokensOf(env), ptax: rates.ptax, usd: rates.usd, now });
  const f = await money(env, c);
  const ether = (wei) => Number(wei) / 1e18;
  const snapshot = {
    at: now, ...statement, ptax: rates.ptax, ptaxDates: rates.ptaxDates,
    contracts: { reactive: env.REACTIVE, inbox: env.INBOX, reserve: env.RESERVE, testUsdc: env.TEST_USDC, taxTo: env.TAX_TO, savingsTo: env.SAVINGS_TO },
    tryIt: env.FAUCET === "true", // the test dollar has a faucet (v2), so visitors can pay the Inbox themselves
    money: { reactiveLreact: ether(f.reactive), reactiveDebt: ether(f.reactiveDebt), inboxEth: ether(f.inbox), inboxDebt: ether(f.inboxDebt), walletLreact: ether(f.lasnaWallet), walletEth: ether(f.baseWallet) },
  };
  await journal.put("snapshot", JSON.stringify(snapshot));
  if (c.baseWallet && when.getUTCMinutes() % 30 === 5) await keepFunded(env, c, f);
}

const PAGE_HEADERS = {
  "content-type": "text/html; charset=utf-8",
  "content-security-policy": "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline' https://fonts.googleapis.com; font-src https://fonts.gstatic.com; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
};
let lastSnapshot = { at: 0, body: null }; // shortcut: per-isolate cache, one Durable Object read per 20 s per isolate

async function snapshotOf(env) {
  if (Date.now() - lastSnapshot.at > 20_000) lastSnapshot = { at: Date.now(), body: await journalOf(env).get("snapshot") };
  return lastSnapshot.body;
}

export default {
  async scheduled(event, env) {
    // awaited, not waitUntil: work left to waitUntil is cancelled about 30 s after the handler returns, and the
    // funding step comes last
    await record(env, new Date(event.scheduledTime));
  },
  async fetch(request, env) {
    if (request.method !== "GET" && request.method !== "HEAD") return new Response("GET only", { status: 405 });
    const { pathname } = new URL(request.url);
    if (pathname === "/") return new Response(PAGE, { headers: PAGE_HEADERS });
    const json = { "content-type": "application/json", "access-control-allow-origin": "*", "cache-control": "no-cache" };
    const body = await snapshotOf(env);
    if (!body) return new Response(JSON.stringify({ error: "no snapshot yet: the Worker writes one every 5 minutes" }), { status: 503, headers: json });
    if (pathname === "/api/statement") return new Response(body, { headers: json });
    const csv = pathname.match(/^\/statement\/(\d{6})\.csv$/);
    if (csv) {
      return new Response(statementCsv(JSON.parse(body), Number(csv[1])), {
        headers: { "content-type": "text/csv; charset=utf-8", "content-disposition": `attachment; filename="setaside-${csv[1]}.csv"` },
      });
    }
    return new Response("not found", { status: 404 });
  },
};
