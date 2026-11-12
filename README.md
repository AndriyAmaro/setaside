<div align="center">

# SetAside

### Taxes set aside the moment income lands: a Reactive Network automation I keep running for myself

[![Track: Set It and Forget It](https://img.shields.io/badge/track-Set%20It%20and%20Forget%20It-12806f)](#why-this-needs-a-reactive-contract)
[![Reactive Omni: Lasna](https://img.shields.io/badge/Reactive%20Omni-Lasna-7b4dc4)](https://lasna.reactscan.net/address/0xF818D158B2B95f6DBe1b627eFF678Ab6931E8123)
[![Destination: Base Sepolia](https://img.shields.io/badge/destination-Base%20Sepolia-0052ff)](https://sepolia.basescan.org/address/0x8BF43Cc4Ef75D5DEcBF6D90496526B879E880266)
[![CI](https://github.com/AndriyAmaro/setaside/actions/workflows/ci.yml/badge.svg)](https://github.com/AndriyAmaro/setaside/actions/workflows/ci.yml)
[![Foundry: 43 tests and 5 invariants](https://img.shields.io/badge/Foundry-43%20tests%20%2B%205%20invariants-23784a)](#tested-like-it-matters)
[![Mutants: 181 of 183 killed, 2 equivalent](https://img.shields.io/badge/mutants-181%2F183%20killed%20(2%20equivalent)-23784a)](#tested-like-it-matters)
[![License: MIT](https://img.shields.io/badge/license-MIT-555)](LICENSE)

**[Live statement](https://setaside.andrifullstackdev.workers.dev/)** &nbsp;|&nbsp;
[The first payment](#the-first-payment-end-to-end) &nbsp;|&nbsp;
[Why a reactive contract](#why-this-needs-a-reactive-contract) &nbsp;|&nbsp;
[When lREACT runs out](#when-the-reactive-contract-runs-out-of-lreact) &nbsp;|&nbsp;
[Check the books](#check-the-books-yourself)

</div>

<br>

<table>
  <tr><td align="right"><b>~1&nbsp;s</b></td><td>from a payment landing in the Inbox to its split: 6 Base Sepolia blocks on the live deployment, 7 for the first 1,000 tUSDC</td></tr>
  <tr><td align="right"><b>27.5%</b></td><td>of every payment locked in a Reserve with no owner until the 20th of the next month, payable only to my tax address</td></tr>
  <tr><td align="right"><b>R$</b></td><td>every payment priced in reais at the Central Bank's PTAX rate, with a CSV per month for my accountant</td></tr>
  <tr><td align="right"><b>0</b></td><td>servers in the decision path: token transfers, the Inbox's own events and the network's clock drive everything</td></tr>
  <tr><td align="right"><b>4&nbsp;/&nbsp;4</b></td><td>checks of the books passing in <code>tools/check.py</code>, from public chain data only</td></tr>
</table>

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/statement-dark.png">
  <img src="docs/img/statement-light.png" width="760" alt="The live statement page: the try-it box (connect a wallet, take 100 test dollars, pay them to the Inbox), and the last payment, 40 tUSDC split 1.2 s after it landed: 27.50% locked as tax until 20 Dec, 20% to savings, 52.50% to spending, with the four transactions of the loop on Base Sepolia and Reactive Lasna.">
</picture>
<br><sub>The <a href="https://setaside.andrifullstackdev.workers.dev/">live statement</a>: every split, the reserve per month, and the CSV for the accountant.</sub>
</p>

## The problem

I am a freelance developer in Brazil, and more and more of my income arrives in crypto: hackathon prizes in
stablecoins or network tokens, on whatever chain the organizer pays from. Part of every payment belongs to the tax
office (monthly *carnê-leão*), and the classic mistake is to spend it before it is due.

**SetAside makes that mistake impossible.** I give organizers my **Inbox** address, and every payment is split the
moment it lands, by a reactive contract on Reactive Network, with no server and no button:

- **27.5% tax**, locked in a **Reserve** until the tax is due. The Reserve has no owner and one rule: nothing leaves
  before the 20th of the next month, and then only to my tax address. Not even I can take it early.
- **20% savings**, sent to my savings address.
- **The rest** to my spending wallet.

The network's own clock does the monthly work: on the first tick of a month the last month's statement goes
on-chain, and on the first tick after the 20th the reserve is released to the tax address. My accountant gets a
statement in reais at the Central Bank's PTAX rate, with a CSV per month.

```mermaid
sequenceDiagram
    autonumber
    participant P as Payer<br/>(hackathon, client)
    participant I as Base Sepolia<br/>Inbox · Reserve
    participant R as Reactive Lasna<br/>SetAsideReactive
    participant C as Reactive clock<br/>(Cron10000)
    P->>I: pays tUSDC or ETH to the Inbox  (Transfer / ReceivedEth)
    I-->>R: react(): the token's rule, dust ignored
    R->>I: callback Inbox.split(...)  tax to the Reserve, savings, spending  (SetAside)
    I-->>R: react(SetAside): the month now holds a reserve
    C-->>R: every tick: reconcile anything the contract missed
    C-->>R: tick on the 1st: closeMonth(last month)  (StatementLine, MonthClosed)
    C-->>R: tick after the 20th: release(month)  (Released to the tax address)
```

## The first payment, end to end

40 tUSDC paid to the Inbox on 2026-11-12, with the rule 27.5% tax and 20% savings:

| Chain | Block | Step | Transaction |
|:--|--:|:--|:--|
| Base Sepolia | 57985896 | payment lands in the Inbox | [`0x1fba4c40…`](https://sepolia.basescan.org/tx/0x1fba4c408f2aab691a06fbda08b248ee936bfce0b57936a6d44a773c8f382492) |
| Reactive Lasna | 8194797 | reactive contract applies the rule: split requested | [`0xfcde6825…`](https://lasna.reactscan.net/tx/0xfcde6825b00f60b437e6d42f327c819a6ce20d14ce2a1c21da00ef6091be23e3) |
| Base Sepolia | 57985902 | Inbox splits, **6 blocks (1.2 s) after the payment**: 11 locked, 8 saved, 21 to spend | [`0xac00b6c0…`](https://sepolia.basescan.org/tx/0xac00b6c053cfa57902150be6a873ee65c64092ba84e0ec7840b602c3f7f9f028) |
| Reactive Lasna | 8194798 | reactive contract records that November holds a reserve | [`0x6638cbca…`](https://lasna.reactscan.net/tx/0x6638cbca53d521ade2ff1d24fd32295dad7adbeafb21530c923430075a26a3a7) |

The first deployment ([`deployments/base_sepolia-v1.json`](deployments/base_sepolia-v1.json)) did the same with
1000 tUSDC (split 7 blocks, 1.4 s, after the payment) and with ETH: 0.0015 ETH left 0.0004125 ETH (27.5%) locked in
its Reserve about a second later.

## Why this needs a reactive contract

- **It reacts to money arriving, wherever it comes from.** The reactive contract subscribes to ERC-20 `Transfer`
  events *into the Inbox* (one topic-filtered subscription per token I have a rule for) and to the Inbox's
  `ReceivedEth`. Payers do nothing special: an ordinary transfer is the trigger.
- **It keeps time without a cron job of mine.** It subscribes to Reactive Network's own clock (`Cron10000` from the
  system contract, about every 3 hours) and does the monthly work on the first tick after each date. The Reserve
  checks the date again with Base Sepolia's own clock, so a wrong clock can never release money early.
- **It holds the rules; the Inbox holds nothing back.** Rules live on Reactive Lasna (`setRule`), dust is ignored
  before any callback is paid for, and every split, statement and release comes back as an event the reactive
  contract confirms, so a lost callback is retried on the next tick instead of forgotten.

## When the reactive contract runs out of lREACT

A reactive contract that cannot pay for its reactions goes into debt, and the network stops delivering events to it
until the debt is covered. A payment that lands in that window would never be seen. SetAside does not rely on that
never happening:

- **Nothing is lost, only delayed.** On every clock tick the reactive contract asks the Inbox to `reconcile`: the
  Inbox splits the token balance that was already there at the previous tick. A split payment never stays in the
  Inbox, so such a balance is a payment the reactive contract missed (paused, or a callback lost), and it is split
  one or two ticks later, booked in the month like any other. Money younger than one tick is left alone, so a fresh
  payment whose split is on its way is never split twice (a test drives exactly that race).
- **The Worker keeps it funded.** Every 30 minutes it tops up the reactive contract and the Inbox when they run low
  and covers any debt. It learned this the hard way: Lasna refuses EIP-1559 transactions with a zero tip, so the
  first top-ups failed in silence until the scheduled run surfaced the error; they are legacy transactions now, and
  the first automatic top-up covered a real debt on 2026-11-12.
- **The tax is never at risk.** The Reserve holds no gas money, and anyone can release a due month, so a stopped
  network delays a release but never keeps the tax from its address.

ETH is the one exception: the Inbox's ETH balance is also its gas money, so an ETH payment missed during a pause
stays in the Inbox for the owner to move.

## Safety rules, in the contracts

- Callbacks are accepted only from the Reactive callback proxy **and** only on behalf of this reactive contract.
- The Reserve has no owner; it releases a month only after its due date, and only to the tax address set at
  deployment. Releasing a due month is open to anyone, so the money is never stuck if the network stops.
- The Reserve holds no gas money, so callback fees can never eat into the tax reserve.
- A payment is split once (its id is the chain, transaction and log index); a split for money that never arrived,
  or with a bad rule, is refused and reported, never reverted, so the reactive contract always learns the outcome.
- Gas money for callbacks goes through `Inbox.fund()`, so a top-up is never mistaken for income.
- A payment that cannot be split stays in the Inbox, where the owner can move it; the Reserve is out of reach.

## Tested like it matters

- **43 Foundry tests** drive the loop end to end: splits, dust, rules switched off, the clock closing a month and
  releasing it to the second, a payment missed during a pause and the race with its own split, a token that returns
  `false` on transfer, forged logs, a release confirmed twice, and the calendar over 130 years.
- **5 invariants hold under 2,560 random actions per run** ([`test/Invariants.t.sol`](test/Invariants.t.sol)):
  the fuzzer pays (seen, missed during a pause, or dust), moves the clock hours to days at a time, and asks the
  Reserve to release any month, due or not. After every action, every dollar is in one of five places, the books
  match the money, the Reserve holds exactly the unreleased tax, no month's tax reaches the tax address before its
  due date, and two ticks after the last payment only dust is left in the Inbox. Two bugs planted on purpose (a
  Reserve without its date check, a reconcile that never splits) each break one of them.
- **[`test/LoopSim.sol`](test/LoopSim.sol)** stands in for the network in Foundry: it matches subscriptions with their
  topic filters and wildcards, delivers clock ticks, and runs callbacks through the proxy until the loop settles.
- **Mutation testing: 181 of 183 mutants killed.** [`tools/mutate.py`](tools/mutate.py) breaks one thing at a time
  in the five contracts and checks that a test fails. The first run killed 131 and named 52 survivors, each of which
  has a test now. The two left are equivalent: they swap `<` for `<=` where both sides give the same value.

## Check the books yourself

`python3 tools/check.py` reads the Inbox's, the Reserve's and the test dollar's events from a public RPC and checks,
without trusting the statement page:

```
1. Splits add up and their money moved
ok    split 0x5a43dc08… tUSDC: 1000000000 = 275000000 tax + 200000000 saved + 525000000 spent, moved as booked
ok    split 0x12347f70… ETH: 1500000000000000 = 412500000000000 tax + 0 saved + 1087500000000000 spent, moved as booked
2. The Reserve holds what was held minus what was released
ok    tUSDC: held - released = 275000000, Reserve balance 275000000
ok    ETH: held - released = 412500000000000, Reserve balance 412500000000000
3. Releases came on or after the due date and paid only the tax address
      no release yet (the first is due on the 20th of the month after the first split)
4. Every payment into the Inbox was split, refused and reported, or covered later
ok    tUSDC payment 0xe1dfbc10… at 2026-11-12 06:26 UTC: split
ok    ETH payment 0x2ecc7823… at 2026-11-12 06:35 UTC: split

all checks passed
```

Standard library only, no key (it carries its own Keccak-256, checked against Foundry's `cast`).

## Try it

The test dollar has a faucet: call `faucet()` on `TestUSDC` (100 tUSDC a day per address), send 10 tUSDC or more
to the Inbox, and the split lands about a second later; the statement page shows it within five minutes.

## What it costs

Each payment is one reactive transaction to decide, one callback to split, and one reactive transaction to confirm;
each clock tick is one reactive transaction (about 8 a day) and one reconcile callback. Measured on Lasna: a tick
costs 0.0153 lREACT and a payment about 0.029 lREACT, so the clock alone needs about 0.12 lREACT a day. A first split of the month
uses under 400k gas (a test keeps it there). Lessons from the first deployment
([`deployments/base_sepolia-v0.json`](deployments/base_sepolia-v0.json)): the callback proxy keeps part of the
callback's gas limit for itself (of 500k, the split received about 318k and ran out after its transfers), so the
limit is 900k; fees follow the gas used, not the limit.

## The statement

[`services/worker`](services/worker) is a Cloudflare Worker that is **not in the loop**. Every 5 minutes it indexes
the events of both chains into a journal (a Durable Object), follows each payment from its transfer to its split, and
prices it in reais: the token's dollar price at the time, times the Central Bank's PTAX dollar buy rate for the last
business day of the first half of the previous month (the rule for income received in foreign currency). It shows
the reserve's lock and due date per month and serves a CSV per month. It also tops up the reactive contract and the
Inbox when they run low. The rates are for my accountant; SetAside does not compute tax.

## Live on testnet

| Contract | Chain | Address |
|:--|:--|:--|
| `SetAsideReactive` | Reactive Lasna | [`0xF818D158B2B95f6DBe1b627eFF678Ab6931E8123`](https://lasna.reactscan.net/address/0xF818D158B2B95f6DBe1b627eFF678Ab6931E8123) |
| `Inbox` (pay here) | Base Sepolia | [`0x8BF43Cc4Ef75D5DEcBF6D90496526B879E880266`](https://sepolia.basescan.org/address/0x8BF43Cc4Ef75D5DEcBF6D90496526B879E880266) |
| `Reserve` | Base Sepolia | [`0x098B80c1ceA73ab5CbA485134D111B82bAb70E45`](https://sepolia.basescan.org/address/0x098B80c1ceA73ab5CbA485134D111B82bAb70E45) |
| `TestUSDC` (test dollar, `faucet()`) | Base Sepolia | [`0x61b133c21BBB8066184191ed9785e6C2459Ffe49`](https://sepolia.basescan.org/address/0x61b133c21BBB8066184191ed9785e6C2459Ffe49) |

Earlier deployments, kept for their history: [v1](deployments/base_sepolia-v1.json) (the first payments and the pause,
before `reconcile`) and [v0](deployments/base_sepolia-v0.json) (the callback gas lesson below).

## Reproduce

```bash
git clone --recurse-submodules https://github.com/AndriyAmaro/setaside && cd setaside
forge test                                     # 43 tests: the split, the clock, the lock, the guards, a pause
python3 tools/check.py                         # the books, from public chain data
(cd services/worker && npm ci && npm test)     # the statement: the first live payment, a later-tick split
script/deploy.sh                               # your own: needs a testnet key file (never printed)
```

## Repository map

| Path | What it is |
|:--|:--|
| `src/SetAsideReactive.sol` | the reactive contract on Lasna: rules, splits, the clock, reconcile |
| `src/Inbox.sol` | where income is paid; executes splits, reconciles, statements and releases |
| `src/Reserve.sol` | the tax reserve: no owner, locked until due, pays only the tax address |
| `src/Calendar.sol` | months and due dates in UTC |
| `src/TestUSDC.sol` | the test dollar used on testnet, with a daily faucet |
| `test/` | Foundry tests, the invariants and the loop simulator |
| `services/worker/` | the statement page, the CSV and the funding monitor |
| `tools/check.py`, `tools/mutate.py` | the books from public chain data; mutation testing |
| `deployments/` | public addresses |
| `docs/img/` | screenshots of the statement page |

## Disclosure

Built by Andri Amaro with the help of an AI coding agent, during the Reactive Omni Buildathon. Testnet only, with a
test dollar. The statement is a record for an accountant, not tax advice.

License: [MIT](LICENSE).
