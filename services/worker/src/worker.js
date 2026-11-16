// Cloudflare Worker for SetAside. It is not in the loop: payments are split, statements closed and reserves released by
// the reactive contract on Reactive Lasna, from events and the network's own clock. Every 5 minutes this Worker:
//   - indexes the loop's events on every chain with an Inbox and on Lasna into a journal (a Durable Object);
//   - prices each payment in reais for the accountant (dollar price at the time, the Central Bank's PTAX);
//   - keeps the paying contracts funded (the reactive contract in lREACT, each Inbox in its chain's ETH) every 30 minutes.
// GET / is the statement page, GET /api/statement its data, GET /statement/<yyyymm>.csv a month for the accountant;
// POST /api/demo-pay pays a small test payment into the Inbox for a visitor without a wallet (src/demo.js).
import { DurableObject } from "cloudflare:workers";
import { createPublicClient, createWalletClient, defineChain, http, parseAbi, parseAbiItem, parseEther, toHex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { DEMO, demoSlot, splitOf } from "./demo.js";
import { buildStatement, decodeRow, previousMonth, statementCsv } from "./statement.js";
import PAGE from "./page.html";

const USER_AGENT = "setaside-worker/1.0";
const TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef";
const ETH = "0x0000000000000000000000000000000000000000";
const SYSTEM = "0x8888888888888888888888888888888888888888";
const LOG_SPAN = 25_000; // blocks per eth_getLogs call: Lasna refuses spans over 30k
const LASNA_SAFE_LAG = 3;
// lREACT: a payment costs about 0.028 (two reactions), so 0.15 covers a burst of visitors between two checks
const REACTIVE_FUNDING = { low: parseEther("0.15"), amount: parseEther("0.3"), reserve: parseEther("0.1") };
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
  // check and take a demo slot in one call, so two visitors at once cannot both pass the limit
  claimDemo(nowS) {
    const slot = demoSlot(JSON.parse(this.get("demo") ?? "{}"), nowS);
    if (slot.ok) this.put("demo", JSON.stringify(slot.state));
    return slot;
  }
}

// one journal per deployment: a redeploy names a fresh one (JOURNAL_NAME), so old cursors and rows never mix in
const journalOf = (env) => env.JOURNAL.get(env.JOURNAL.idFromName(env.JOURNAL_NAME ?? "statement"));

/**
 * The chains with an Inbox, from DESKS in wrangler.toml: { key, chainId, label, rpc, logsRpc, explorer, blockS,
 * safeLag, inbox, reserve, proxy, testUsdc, fromBlock, tokens, funding: { low, amount, reserve } in ETH,
 * gasPriceWei (optional: a fixed legacy gas price, for chains whose suggested tip dwarfs the base fee), tryIt }.
 */
const desksOf = (env) => JSON.parse(env.DESKS).map((d) => ({ ...d, tokens: Object.fromEntries(Object.entries(d.tokens).map(([t, v]) => [t.toLowerCase(), v])) }));

function clients(env, desks) {
  const reactive = createPublicClient({ chain: lasna, transport: http(env.LASNA_RPC) });
  // the funding wallet's key: it pays top-ups and debt covers, which anyone may send; it owns nothing
  const account = env.FUNDER_KEY ? privateKeyToAccount(env.FUNDER_KEY) : null;
  const lasnaWallet = account && createWalletClient({ account, chain: lasna, transport: http(env.LASNA_RPC) });
  const on = {};
  for (const d of desks) {
    const chain = defineChain({ id: d.chainId, name: d.label, nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 }, rpcUrls: { default: { http: [d.rpc] } } });
    on[d.key] = {
      client: createPublicClient({ chain, transport: http(d.rpc) }),
      logs: createPublicClient({ chain, transport: http(d.logsRpc ?? d.rpc) }), // sepolia.base.org caps getLogs at 200 blocks
      wallet: account && createWalletClient({ account, chain, transport: http(d.rpc) }),
    };
  }
  return { reactive, lasnaWallet, on };
}

async function getJson(url) {
  const res = await fetch(url, { headers: { "User-Agent": USER_AGENT } });
  if (!res.ok) throw new Error(`${new URL(url).host}: HTTP ${res.status}`);
  return res.json();
}

/** Reads new logs of each stream from its cursor: per chain the Inbox and Reserve and payments into the Inbox; Lasna. */
async function index(env, desks, c, journal) {
  const streams = [];
  for (const d of desks) {
    const inboxTopic = `0x${d.inbox.slice(2).toLowerCase().padStart(64, "0")}`;
    const tokens = Object.keys(d.tokens).filter((t) => t !== ETH);
    streams.push(
      { stream: d.key, chain: d.key, client: c.on[d.key].logs, lag: d.safeLag, filter: { address: [d.inbox, d.reserve] }, from: d.fromBlock },
      { stream: `${d.key}:payments`, chain: d.key, client: c.on[d.key].logs, lag: d.safeLag, filter: { address: tokens, topics: [TRANSFER, null, inboxTopic] }, from: d.fromBlock },
    );
  }
  streams.push({ stream: "lasna", chain: "lasna", client: c.reactive, lag: LASNA_SAFE_LAG, filter: { address: [env.REACTIVE] }, from: env.LASNA_FROM_BLOCK });
  for (const { stream, chain, client, lag, filter, from } of streams) {
    const cursor = Number((await journal.get(`cursor:${stream}`)) ?? Number(from) - 1);
    const head = Number(await client.getBlockNumber()) - lag;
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
async function prices(desks, journal, rows) {
  const deskOf = Object.fromEntries(desks.map((d) => [d.key, d]));
  const draft = buildStatement(rows, { desks, now: Math.floor(Date.now() / 1000) });
  const kv = await journal.withPrefix("rate:");
  for (const p of draft.incomes) {
    if (!kv[`rate:ptax:${p.month}`]) {
      try {
        kv[`rate:ptax:${p.month}`] = JSON.stringify(await ptaxFor(p.month));
        await journal.put(`rate:ptax:${p.month}`, kv[`rate:ptax:${p.month}`]);
      } catch (err) { console.warn(`PTAX ${p.month}: ${err.message}`); }
    }
    const spec = deskOf[p.chain]?.tokens[p.token];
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

async function money(env, desks, c) {
  const funder = c.lasnaWallet?.account.address ?? env.FUNDER;
  const [reactive, reactiveDebt, lasnaWallet] = await Promise.all([
    c.reactive.getBalance({ address: env.REACTIVE }),
    c.reactive.readContract({ address: SYSTEM, abi: ABI, functionName: "debt", args: [env.REACTIVE] }),
    c.reactive.getBalance({ address: funder }),
  ]);
  const inboxes = {};
  await Promise.all(desks.map(async (d) => {
    const { client } = c.on[d.key];
    const [inbox, debt, wallet] = await Promise.all([
      client.getBalance({ address: d.inbox }),
      client.readContract({ address: d.proxy, abi: ABI, functionName: "debt", args: [d.inbox] }),
      client.getBalance({ address: funder }),
    ]);
    inboxes[d.key] = { inbox, debt, wallet };
  }));
  return { reactive, reactiveDebt, lasnaWallet, inboxes };
}

const topUp = (balance, low, amount, wallet, reserve) => (balance < low && wallet >= amount + reserve ? amount : 0n);

async function keepFunded(env, desks, c, f) {
  const plans = [
    // Lasna refuses EIP-1559 transactions with a zero tip ("Missing or invalid parameters"): send legacy ones there
    { name: "reactive", client: c.reactive, signer: c.lasnaWallet, to: env.REACTIVE, debt: f.reactiveDebt, tx: { type: "legacy" },
      send: topUp(f.reactive, REACTIVE_FUNDING.low, REACTIVE_FUNDING.amount, f.lasnaWallet, REACTIVE_FUNDING.reserve) },
  ];
  for (const d of desks) {
    const m = f.inboxes[d.key], fund = d.funding;
    plans.push({ name: `inbox on ${d.label}`, client: c.on[d.key].client, signer: c.on[d.key].wallet, to: d.inbox, debt: m.debt, fund: true,
      tx: d.gasPriceWei ? { type: "legacy", gasPrice: BigInt(d.gasPriceWei) } : {},
      send: topUp(m.inbox, parseEther(fund.low), parseEther(fund.amount), m.wallet, parseEther(fund.reserve)) });
  }
  for (const p of plans) {
    try {
      if (p.send > 0n) {
        // an Inbox counts plain ETH as income, so its gas money goes through fund()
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
    } catch (err) {
      console.error(`keeping ${p.name} funded failed: ${err.shortMessage ?? err.message}`); // the other plans still run
    }
  }
}

async function record(env, when) {
  const desks = desksOf(env);
  const c = clients(env, desks);
  const journal = journalOf(env);
  await index(env, desks, c, journal);
  const rows = await journal.rows();
  const rates = await prices(desks, journal, rows);
  const now = Math.floor(Date.now() / 1000);
  const statement = buildStatement(rows, { desks, ptax: rates.ptax, usd: rates.usd, now });
  const f = await money(env, desks, c);
  const ether = (wei) => Number(wei) / 1e18;
  const tryDesk = desks.find((d) => d.tryIt);
  const snapshot = {
    at: now, ...statement, ptax: rates.ptax, ptaxDates: rates.ptaxDates,
    contracts: {
      reactive: env.REACTIVE, taxTo: env.TAX_TO, savingsTo: env.SAVINGS_TO,
      desks: desks.map((d) => ({ key: d.key, chainId: d.chainId, label: d.label, explorer: d.explorer, inbox: d.inbox, reserve: d.reserve, testUsdc: d.testUsdc })),
    },
    // the test dollar has a faucet, so visitors can pay that chain's Inbox from their own wallet
    tryIt: env.FAUCET === "true" && tryDesk ? { key: tryDesk.key, chainId: tryDesk.chainId, label: tryDesk.label, rpc: tryDesk.rpc, explorer: tryDesk.explorer, inbox: tryDesk.inbox, testUsdc: tryDesk.testUsdc, blockS: tryDesk.blockS,
      demo: env.DEMO_PAY === "true" && Boolean(env.FUNDER_KEY) } : null,
    money: {
      reactiveLreact: ether(f.reactive), reactiveDebt: ether(f.reactiveDebt), walletLreact: ether(f.lasnaWallet),
      inboxes: Object.fromEntries(desks.map((d) => [d.key, { label: d.label, eth: ether(f.inboxes[d.key].inbox), debt: ether(f.inboxes[d.key].debt), walletEth: ether(f.inboxes[d.key].wallet) }])),
    },
  };
  await journal.put("snapshot", JSON.stringify(snapshot));
  if (c.lasnaWallet && when.getUTCMinutes() % 30 === 5) await keepFunded(env, desks, c, f);
}

const JSON_HEADERS = { "content-type": "application/json", "access-control-allow-origin": "*", "cache-control": "no-cache" };
const reply = (body, status = 200) => new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
const TOKEN_ABI = parseAbi(["function balanceOf(address) view returns (uint256)", "function faucet()", "function transfer(address, uint256) returns (bool)"]);
const SET_ASIDE_EVENT = parseAbiItem("event SetAside(bytes32 indexed incomeId, address indexed token, uint256 indexed month, address payer, uint256 amount, uint256 tax, uint256 saved, uint256 spent)");

/** POST /api/demo-pay: the funding wallet pays DEMO.units test dollars into the try-it Inbox, then waits for the split. */
async function demoPay(env) {
  const desk = desksOf(env).find((d) => d.tryIt);
  if (env.DEMO_PAY !== "true" || !env.FUNDER_KEY || !desk) return reply({ error: "the demo payment is off" }, 404);
  const slot = await journalOf(env).claimDemo(Math.floor(Date.now() / 1000));
  if (!slot.ok) return reply({ error: `One demo payment a minute and ten a day: try again in ${slot.retryAfter} s.`, retryAfter: slot.retryAfter }, 429);
  const { client, logs, wallet } = clients(env, [desk]).on[desk.key];
  const payer = wallet.account.address;
  const send = async (functionName, args = []) => {
    const hash = await wallet.writeContract({ address: desk.testUsdc, abi: TOKEN_ABI, functionName, args });
    const receipt = await client.waitForTransactionReceipt({ hash });
    if (receipt.status !== "success") throw new Error(`${functionName} reverted: ${hash}`);
    return { hash, block: Number(receipt.blockNumber) };
  };
  const usd = (units) => Number(units) / 1e6; // the test dollar has 6 decimals
  try {
    const held = await client.readContract({ address: desk.testUsdc, abi: TOKEN_ABI, functionName: "balanceOf", args: [payer] });
    if (held < DEMO.units) await send("faucet");
    const paid = await send("transfer", [desk.inbox, DEMO.units]);
    for (let i = 0; i < 25; i++) { // a split lands about 2 s after the payment on Base Sepolia
      const found = splitOf(await logs.getLogs({ address: desk.inbox, event: SET_ASIDE_EVENT, args: { token: desk.testUsdc }, fromBlock: BigInt(paid.block) }), payer, DEMO.units);
      if (found) {
        const { tax, saved, spent } = found.args;
        return reply({ payer, paid, split: { hash: found.transactionHash, block: Number(found.blockNumber), tax: usd(tax), saved: usd(saved), spent: usd(spent) } });
      }
      await new Promise((r) => setTimeout(r, 1000));
    }
    return reply({ payer, paid, split: null });
  } catch (err) {
    console.error(`demo payment failed: ${err.shortMessage ?? err.message}`);
    return reply({ error: `The demo payment failed: ${err.shortMessage ?? err.message}` }, 502);
  }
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
    const { pathname } = new URL(request.url);
    if (pathname === "/api/demo-pay") return request.method === "POST" ? demoPay(env) : new Response("POST only", { status: 405 });
    if (request.method !== "GET" && request.method !== "HEAD") return new Response("GET only", { status: 405 });
    if (pathname === "/") return new Response(PAGE, { headers: PAGE_HEADERS });
    const body = await snapshotOf(env);
    if (!body) return reply({ error: "no snapshot yet: the Worker writes one every 5 minutes" }, 503);
    if (pathname === "/api/statement") return new Response(body, { headers: JSON_HEADERS });
    const csv = pathname.match(/^\/statement\/(\d{6})\.csv$/);
    if (csv) {
      return new Response(statementCsv(JSON.parse(body), Number(csv[1])), {
        headers: { "content-type": "text/csv; charset=utf-8", "content-disposition": `attachment; filename="setaside-${csv[1]}.csv"` },
      });
    }
    return new Response("not found", { status: 404 });
  },
};
