<div align="center">

# SetAside

### Taxes set aside the moment income lands: a Reactive Network automation I keep running for myself

[![Track: Set It and Forget It](https://img.shields.io/badge/track-Set%20It%20and%20Forget%20It-12806f)](#why-this-needs-a-reactive-contract)
[![Reactive Omni: Lasna](https://img.shields.io/badge/Reactive%20Omni-Lasna-7b4dc4)](https://lasna.reactscan.net/address/0x43cA027708bf3252dAE69e02c4CFe469cC3e0f1c)
[![Inbox: Base Sepolia](https://img.shields.io/badge/Inbox-Base%20Sepolia-0052ff)](https://sepolia.basescan.org/address/0x31C6b8ba3663C08FA837169bC06220f17D6c947c)
[![Inbox: Ethereum Sepolia](https://img.shields.io/badge/Inbox-Ethereum%20Sepolia-4a5fc1)](https://sepolia.etherscan.io/address/0xE1D13BfD8CCcd433d708F1982AE39935873FD627)
[![CI](https://github.com/AndriyAmaro/setaside/actions/workflows/ci.yml/badge.svg)](https://github.com/AndriyAmaro/setaside/actions/workflows/ci.yml)
[![Foundry: 57 tests, incl. 5 invariants](https://img.shields.io/badge/Foundry-57%20tests%20(incl.%205%20invariants)-23784a)](#tested-like-it-matters)
[![Mutants: 188 of 190 killed, 2 equivalent](https://img.shields.io/badge/mutants-188%2F190%20killed%20(2%20equivalent)-23784a)](#tested-like-it-matters)
[![License: MIT](https://img.shields.io/badge/license-MIT-555)](LICENSE)

**[Live statement](https://setaside.andrifullstackdev.workers.dev/)** &nbsp;|&nbsp;
[For the judges](#what-the-judges-asked-for-and-where-it-is) &nbsp;|&nbsp;
[The first payments](#the-first-payments-end-to-end) &nbsp;|&nbsp;
[Why a reactive contract](#why-this-needs-a-reactive-contract) &nbsp;|&nbsp;
[When lREACT runs out](#when-the-reactive-contract-runs-out-of-lreact) &nbsp;|&nbsp;
[Check the books](#check-the-books-yourself)

*Brazil taxes monthly income received in foreign currency (the carnê-leão); 27.5% is the top bracket, locked as a flat reserve so the bill on dollar income is always covered.*

</div>

<br>

**What it does, in four lines:** the tax can only ever go to the tax address, and only after the 20th of the next month; the network's own clock closes each
month and puts its statement on-chain, with nobody pressing anything (November closed by itself on 2026-12-01, on both chains); a payment the contract missed
is split by the clock a few ticks later; and the statement comes in reais at the Central Bank's PTAX rate, with a CSV per month.

<table>
  <tr><td align="right"><b>27.5%</b></td><td>of every payment locked in a Reserve with no owner until the 20th of the next month, payable only to my tax address</td></tr>
  <tr><td align="right"><b>3&nbsp;h</b></td><td>for a payment the reactive contract skipped to be split anyway, by the network's clock alone, <a href="#when-the-reactive-contract-runs-out-of-lreact">live on Base Sepolia</a></td></tr>
  <tr><td align="right"><b>4&nbsp;h</b></td><td>months on a demo calendar that runs the same contracts: a payment split, its month closed with the statement on-chain, and its tax released to the tax address, <a href="#the-whole-month-live-in-four-hours">live on 2026-11-17</a></td></tr>
  <tr><td align="right"><b>R$</b></td><td>every payment priced in reais at the Central Bank's PTAX rate, with a CSV per month for the tax return</td></tr>
  <tr><td align="right"><b>2&nbsp;chains</b></td><td>one reactive contract keeps the books of an Inbox on Base Sepolia and one on Ethereum Sepolia: a prize lands on whichever chain the organizer pays from</td></tr>
  <tr><td align="right"><b>0</b></td><td>servers in the decision path: token transfers, the Inbox's own events and the network's clock drive everything</td></tr>
  <tr><td align="right"><b>1.7&nbsp;s</b></td><td>median from a payment landing to its split on Base Sepolia (8.5 blocks over 8 payments); on Ethereum Sepolia the split lands in the next block (4 of 5)</td></tr>
  <tr><td align="right"><b>4&nbsp;/&nbsp;4</b></td><td>checks of the books pass in <code>tools/check.py</code>, from public chain data only: three on both live chains, and the release check on the four-hour-month demo (the live chains' first release comes after December 20)</td></tr>
</table>

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/statement-dark.png">
  <img src="docs/img/statement-light.png" width="760" alt="The live statement page: an Inbox address to pay on Base Sepolia and one on Ethereum Sepolia, the try-it box (connect a wallet, take 100 test dollars, pay them to the Inbox), and the last payment, 10 tUSDC on Ethereum Sepolia: 27.50% locked as tax until 20 Dec, 20% to savings, 52.50% to spending, with the four transactions of the loop on Ethereum Sepolia and Reactive Lasna.">
</picture>
<br><sub>The <a href="https://setaside.andrifullstackdev.workers.dev/">live statement</a>: an Inbox per chain, every split, the reserve per month, and the CSV for the tax return.</sub>
</p>

## Check it in 10 minutes

1. **Pay it yourself, with no wallet.** Open the [live statement](https://setaside.andrifullstackdev.workers.dev/) and press **Pay 10 tUSDC for me**: a funding wallet pays 10 test dollars into the
   Base Sepolia Inbox and the page shows the payment and its split, usually within two seconds (one press a minute, ten a day for everyone). With a wallet of your own, the *Try it* box pays 100.
2. **November, closed by the clock.** At the first tick of December, 2026-12-01, the network's clock closed November on both chains: Base Sepolia
   [`0xb9813f8e…`](https://sepolia.basescan.org/tx/0xb9813f8e970605142fb1d36b0bde5cd1f38503aeeedc61317a98b7ddbe3645e0) at 01:56:34 UTC and Ethereum Sepolia
   [`0x6bf2fd28…`](https://sepolia.etherscan.io/tx/0x6bf2fd28508edae30867d0ef54763e4b6877fd8d030aff397becb38ba937e2d1) at 01:56:36 UTC; the statement lines are in [November closed by the clock](#november-closed-by-the-clock-on-the-real-calendar).
3. **Rebuild the books from public data.** `python3 tools/check.py` (standard library, no key, a few minutes) checks that every split adds up and moved as booked, that each Reserve holds what was held minus what was
   released, that nothing left early, and that every payment is accounted for: *all checks passed* on 2026-12-01, output in [`docs/check-2026-12-01.txt`](docs/check-2026-12-01.txt).
4. **Contracts:** the reactive contract [`0x43cA0277…`](https://lasna.reactscan.net/address/0x43cA027708bf3252dAE69e02c4CFe469cC3e0f1c) on Reactive Lasna; on each chain an Inbox and its Reserve
   (the [page](https://setaside.andrifullstackdev.workers.dev/) lists all addresses).
5. **Two payers.** Payments come from two different wallets: the testnet wallet that runs `tools/pay.py` and the funding wallet behind the button (the *From* column of the statement shows both).

**Limits, stated plainly.** This runs on testnets only, with a test dollar (tUSDC) that anyone can mint; no prize has reached the Inbox yet, SetAside is built to be in place before the first one does. The 27.5% is a flat reserve, not a tax bill,
and the statement is a record for the tax return, not tax advice. A funding wallet that owns nothing keeps the contracts paid in test gas, and the owner key never reaches the server. Everything about running it on mainnet is in [Going live](#going-live).

## What the judges asked for, and where it is

| Asked for | Where it is |
|:--|:--|
| **Set It and Forget It**: a tool you'd actually keep running | it has run on its own since 2026-11-12 (on two chains since 2026-11-13), a clock tick about every 3 hours; the clock closed November by itself at the first tick of December (2026-12-01, 01:56 UTC, on both chains: [Base Sepolia](https://sepolia.basescan.org/tx/0xb9813f8e970605142fb1d36b0bde5cd1f38503aeeedc61317a98b7ddbe3645e0), [Ethereum Sepolia](https://sepolia.etherscan.io/tx/0x6bf2fd28508edae30867d0ef54763e4b6877fd8d030aff397becb38ba937e2d1)), and its tax reserve is released after the 20th, with nobody pressing anything ([live statement](https://setaside.andrifullstackdev.workers.dev/)) |
| **Set It and Forget It**: a clear personal purpose | my own money: the crypto hackathon prizes I compete for, and Brazil's monthly *carnê-leão*, whose money I must not spend first (testnets today) ([the problem](#the-problem)) |
| **Set It and Forget It**: a creative take on event-driven logic | three kinds of events and no server: token transfers into an Inbox split the money, the Inbox's own events confirm it, and the network's clock closes months, releases the tax and splits a payment the contract missed ([live, 3 h later](#when-the-reactive-contract-runs-out-of-lreact)) |
| **Set It and Forget It**: the month close and the release, by the clock alone | live on a four-hour-month demo of the same contracts: the clock closed the month with its statement on-chain and released its tax to the tax address ([the whole month in four hours](#the-whole-month-live-in-four-hours)); on the real calendar the first close is the first tick of December and the first release the first tick after December 20, and tests drive both to the second (`test_a_due_month_is_released_at_the_first_second_of_the_20th`, `test_the_clock_closes_and_releases_every_chain`) |
| **Execution**: reactive transactions and callbacks on-chain | every payment is a loop of four transactions across Base Sepolia or Ethereum Sepolia and Lasna, each listed on the page; [the first payments](#the-first-payments-end-to-end) with their hashes, and `tools/pay.py` pays one from a terminal and prints its split |
| **Integration**: the reactive contract does real work | it holds the rules and the books of every chain, decides each split, closes and releases the months by the clock, and retries what a callback lost; the Inbox only carries out its callbacks ([why a reactive contract](#why-this-needs-a-reactive-contract)) |
| **Usefulness**: a real problem | the tax is out of reach until it is due, savings happen without willpower, and the month comes in reais at the Central Bank's PTAX rate, with a CSV for the tax return |
| **Craft**: readable code, a working demo, docs to follow | 57 Foundry tests, one of them a suite of 5 invariants, on one chain and on two, 188 of 190 mutants killed (2 equivalent), CI on every push; `tools/check.py` rebuilds the books from public data ([check them yourself](#check-the-books-yourself)), and the page lets anyone [try it](#try-it) with test dollars |

## The problem

I am a developer in Brazil, and I compete in hackathons that pay their prizes in crypto: stablecoins or network
tokens, on whatever chain the organizer pays from. SetAside is built to be in place before the first one lands. Part
of such a payment belongs to the tax office (monthly *carnê-leão*), and the classic mistake is to spend it before it
is due.

**SetAside takes that mistake out of my hands** (on testnets today, with test money). An organizer gets my **Inbox** address on their chain (one on Base
Sepolia, one on Ethereum Sepolia today), and every payment is split the moment it lands, by one reactive contract on
Reactive Network (on Lasna, its testnet, where gas is paid in test REACT, lREACT), with no server and no button:

- **27.5% tax**, locked in a **Reserve** until the tax is due. The Reserve has no owner and one rule: nothing leaves
  before the 20th of the next month, and then only to my tax address. Not even I can take it early.
- **20% savings**, sent to my savings address.
- **The rest** to my spending wallet.

The network's own clock does the monthly work: on the first tick of a month the last month's statement goes
on-chain, and on the first tick after the 20th the reserve is released to the tax address. Each month's statement is in reais at the Central Bank's PTAX rate, with a CSV. On mainnet, the plan is to sell the month's
reserve from the tax wallet for reais
and pay the *carnê-leão* DARF (the federal tax payment slip), due on the last business day of the month
after the income, for the amount computed from the statement;
27.5% is the top rate of the table, so on dollar income the reserve covers it and what is left over stays mine (a
token whose price moves, such as ETH, can be worth less by the time it is sold).

```mermaid
sequenceDiagram
    autonumber
    participant P as Payer<br/>(hackathon, client)
    participant I as Base Sepolia, Ethereum Sepolia<br/>Inbox · Reserve on each
    participant R as Reactive Lasna<br/>SetAsideReactive
    participant C as Reactive clock<br/>(Cron10000)
    P->>I: pays tUSDC or ETH to the Inbox  (Transfer / ReceivedEth)
    I-->>R: react(): that chain's rule for the token, dust ignored
    R->>I: callback to the same chain: Inbox.split(...)  tax to the Reserve, savings, spending  (SetAside)
    I-->>R: react(SetAside): the month now holds a reserve
    C-->>R: every tick, on every chain: reconcile anything the contract missed
    C-->>R: tick on the 1st, on every chain: closeMonth(last month)  (StatementLine, MonthClosed)
    C-->>R: tick after the 20th, on every chain: release(month)  (Released to the tax address)
```

## The first payments, end to end

40 tUSDC paid to each Inbox on 2026-11-13, with the rule 27.5% tax and 20% savings on both chains. One reactive
contract on Lasna split both, each with a callback to its own chain:

| Chain | Block | Step | Transaction |
|:--|--:|:--|:--|
| Base Sepolia | 58352438 | payment lands in the Inbox | [`0xe593c99e…`](https://sepolia.basescan.org/tx/0xe593c99e5789d0eebb2b2a209fb00933c19d7337af5eec4d91c232fb188defeb) |
| Reactive Lasna | 8263662 | reactive contract applies Base Sepolia's rule: split requested | [`0xc7b9b468…`](https://lasna.reactscan.net/tx/0xc7b9b4686b8ac08ba1e2dea755fdc2694a43bea15d710012abe1586561e47634) |
| Base Sepolia | 58352453 | Inbox splits, 15 blocks (3 s) after the payment: 11 locked, 8 saved, 21 to spend | [`0x51d6d2da…`](https://sepolia.basescan.org/tx/0x51d6d2da8c68b301d222f788dd7bbf754edee7a635bebabc6fe0ba4f5e26b502) |
| Reactive Lasna | 8263663 | reactive contract records that November holds a reserve on Base Sepolia | [`0x09f28ec1…`](https://lasna.reactscan.net/tx/0x09f28ec1c675c91d2987e802ab78431072f2ce9a55ba3cbb6190597275f1eaff) |
| Ethereum Sepolia | 12127572 | payment lands in the Inbox | [`0xe559b6b4…`](https://sepolia.etherscan.io/tx/0xe559b6b44303f7dad5dfc3c2a043518fa066ac101bfe335c8def3fc713b2f4ea) |
| Reactive Lasna | 8263684 | reactive contract applies Ethereum Sepolia's rule: split requested, the same second | [`0x22cca173…`](https://lasna.reactscan.net/tx/0x22cca173a74de94b07d76167df8eecf968efbd26dd9ef06763a717acda846a8d) |
| Ethereum Sepolia | 12127573 | Inbox splits **in the next block** (12 s): 11 locked, 8 saved, 21 to spend | [`0xa4ff93a9…`](https://sepolia.etherscan.io/tx/0xa4ff93a9b54ec6c8b12aeb11a974d856dafa468233ff6e7cc5d132ff2d4a94c4) |
| Reactive Lasna | 8263696 | reactive contract records that November holds a reserve on Ethereum Sepolia | [`0x4a17ff89…`](https://lasna.reactscan.net/tx/0x4a17ff895a83c7f190576cf11c80e01d00ad20f5d53c2fc6ae9a88a50105bcf6) |

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/payments-dark.png">
  <img src="docs/img/payments-light.png" width="760" alt="The statement's table of every payment: ten payments alternating between Ethereum Sepolia and Base Sepolia, each with its amount, tax locked, savings, spending, value in reais at the PTAX rate, and how long the split took: 1.0 to 3.0 s on Base Sepolia, 12 s (one block) on Ethereum Sepolia, once 24 s.">
</picture>
</p>

Four more payments of 10 tUSDC on each chain followed, one at a time, then a sixth on Base Sepolia (20 tUSDC from a terminal with `tools/pay.py` on 2026-11-15) and two more on 2026-11-16 from a test of the statement page's pay button: the eight direct splits on Base Sepolia took 15, 9, 8, 8, 5, 9, 9 and 8 blocks (median 8.5 blocks of 0.2 s, 1.7 s); the five on Ethereum Sepolia took 1, 1, 1, 1 and 2 blocks. All are on the [live statement](https://setaside.andrifullstackdev.workers.dev/), with their transactions.

Earlier one-chain deployments did the same on Base Sepolia: v2 split 40 tUSDC 6 blocks (1.2 s) after it landed, v1
split 1000 tUSDC in 7 blocks and 0.0015 ETH (0.0004125 ETH locked) about a second after it landed.

## The whole month, live in four hours

A real month takes 50 days to show its payoff: November's statement went on-chain on December 1 ([below](#november-closed-by-the-clock-on-the-real-calendar)) and its tax leaves
after December 20. So the same contracts also ran on a calendar of four-hour months, deployed apart and labeled as a
demo ([`deployments/demo-fast.json`](deployments/demo-fast.json)). [`src/demo/FastMonths.sol`](src/demo/FastMonths.sol)
overrides only the calendar: a month lasts four hours, and its tax is due 2 h 32 min into the next one, the place of
the 20th in a 30-day month. The split, the clock, the close, the statement and the release are the production code.

On 2026-11-17 on Base Sepolia, with nobody touching anything after the payment (Lasna's clock runs about a second
ahead):

| Chain | Block | Time (UTC) | Step | Transaction |
|:--|--:|--:|:--|:--|
| Base Sepolia | 59957927 | 11:04:14 | 20 tUSDC land in the demo Inbox, in month 124646 (08:00 to 12:00) | [`0xa2c7301d…`](https://sepolia.basescan.org/tx/0xa2c7301dce7071db764d28cbcba188a39122f839fde0e9c7ba174888121b50dc) |
| Reactive Lasna | 8565709 | 11:04:13 | reactive contract applies the rule: split requested | [`0xff57d161…`](https://lasna.reactscan.net/tx/0xff57d16170d72e0728ae74b1833060a1bb55e41409710250389fb765759ca08f) |
| Base Sepolia | 59957934 | 11:04:15 | Inbox splits, 7 blocks later: 5.5 locked, 4 saved, 10.5 to spend | [`0xb1aaba65…`](https://sepolia.basescan.org/tx/0xb1aaba65d227409e928427685743ce8a2d938cfef4f429ff6c69bd317e9f213e) |
| Reactive Lasna | 8570001 | 12:20:33 | first clock tick after the month ends: close month 124646 | [`0x94f09294…`](https://lasna.reactscan.net/tx/0x94f092944c55b447571601728d9b210980717d0190ef9f161ae37b79c667bb34) |
| Base Sepolia | 59980838 | 12:20:36 | the month's statement goes on-chain (`StatementLine`, `MonthClosed`) | [`0xef91131e…`](https://sepolia.basescan.org/tx/0xef91131e7dc8d17248631c8e5885a8ce69c39db66b59f462130583cb5a81e491) |
| Reactive Lasna | 8580001 | 15:18:19 | first clock tick after the tax was due at 14:32: release month 124646 | [`0x025dfc6d…`](https://lasna.reactscan.net/tx/0x025dfc6d096a6998558571c3ff1fae0f4faa4a102cec5194ece663c6c984712b) |
| Base Sepolia | 60034171 | 15:18:23 | the Reserve pays the 5.5 tUSDC to the tax address (`Released`, `MonthReleased`) | [`0xf9c32ad7…`](https://sepolia.basescan.org/tx/0xf9c32ad77c7df3e7d5e154ea04b5a3c5e67edef248329759580e86b76000b750) |

`python3 tools/check.py --deployment demo-fast` then passes all four checks, the release check with data:

```
3. Releases came on or after the due date and paid only the tax address
ok    124646 released 5500000 at 2026-11-17 15:18 UTC (due 2026-11-17) to 0x53f4221c445f002ff9475a43fef74d208a0c15a9
```

The demo was switched off after the proof and its lREACT withdrawn. The two-chain deployment below is the one that
keeps running, and closed its first real month on December 1 and releases it after December 20.

## November closed by the clock, on the real calendar

On 2026-12-01 the first clock tick of the month closed November on both chains, with nobody touching anything. It is
the same code as the four-hour-month demo above, on the real calendar.

| Chain | Time (UTC) | Step | Transaction |
|:--|:--|:--|:--|
| Base Sepolia | 01:56:34 | the clock tick closes November: its statement goes on-chain and the reserve stays locked | [`0xb9813f8e…`](https://sepolia.basescan.org/tx/0xb9813f8e970605142fb1d36b0bde5cd1f38503aeeedc61317a98b7ddbe3645e0) |
| Ethereum Sepolia | 01:56:36 | the same tick, on the second chain | [`0x6bf2fd28…`](https://sepolia.etherscan.io/tx/0x6bf2fd28508edae30867d0ef54763e4b6877fd8d030aff397becb38ba937e2d1) |

November's statement, as the [live page](https://setaside.andrifullstackdev.workers.dev/) shows it: on Base Sepolia 10
payments, 160 tUSDC, of which 44 tax (locked), 32 savings and 84 to spend (R$ 808.27 at the Central Bank's PTAX rate);
on Ethereum Sepolia 5 payments, 80 tUSDC, 22 tax, 16 savings and 42 to spend (R$ 404.14). The Reserves hold the 44 and
the 22 tUSDC until after 2026-12-20, then release them only to the tax address.

## Why this needs a reactive contract

- **It reacts to money arriving, wherever it comes from.** The reactive contract subscribes to ERC-20 `Transfer`
  events *into each Inbox* (one topic-filtered subscription per chain and token I have a rule for) and to each
  Inbox's `ReceivedEth`. Payers do nothing special: an ordinary transfer is the trigger.
- **One contract, every chain it is paid on.** It keeps a desk per chain (the Inbox, its months, its pending
  reserves, its rules) and sends every callback back to the chain that asked for it; each clock tick closes,
  releases and reconciles every chain. Nothing crosses chains but the decisions: Base Sepolia's money is split on
  Base Sepolia, Ethereum Sepolia's on Ethereum Sepolia, and each chain's statement stands alone. Chains price gas
  differently, so each desk has its own callback gas limit: a month's first split used [1.22M gas](https://sepolia.etherscan.io/tx/0xa4ff93a9b54ec6c8b12aeb11a974d856dafa468233ff6e7cc5d132ff2d4a94c4) on
  Ethereum Sepolia, which prices new state far higher, against [315k](https://sepolia.basescan.org/tx/0x51d6d2da8c68b301d222f788dd7bbf754edee7a635bebabc6fe0ba4f5e26b502)
  on Base Sepolia, where a later split in the month uses [158k](https://sepolia.basescan.org/tx/0x0f769e0c37c677e961d3aa576121893ac1af6ec9f8b3d7d401cb0fc26cba7d59).
- **It keeps time without a cron job of mine.** It subscribes to Reactive Network's own clock (`Cron10000` from the
  system contract, about every 3 hours) and does the monthly work on the first tick after each date. Each Reserve
  checks the date again with its own chain's clock, so a wrong clock can never release money early.
- **It holds the rules; the Inbox holds nothing back.** Rules live on Reactive Lasna (`setRule`), dust is ignored
  before any callback is paid for, and every split, statement and release comes back as an event the reactive
  contract confirms, so what a lost callback left undone is done on a later tick instead of forgotten.

## When the reactive contract runs out of lREACT

A reactive contract that cannot pay for its reactions goes into debt, and the network stops delivering events to it
until the debt is covered. A payment that lands in that window would never be seen. SetAside does not rely on that
never happening:

- **Nothing is lost, only delayed.** On every clock tick the reactive contract asks the Inbox to `reconcile`: the
  Inbox splits the token balance that was already there at the previous tick. A split payment never stays in the
  Inbox, so such a balance is a payment the reactive contract missed (paused, or a callback lost), and it is split
  one or two ticks later, booked in the month like any other. Only as much as was already there at the previous tick
  is taken, and a split for money that is no longer there is refused, so a fresh payment whose split is on its way
  is never split twice (a test drives exactly that race).
- **The Worker keeps it funded.** Every 30 minutes it tops up the reactive contract and the Inbox when they run low
  and covers any debt, from a funding wallet of its own that holds a little test gas money and owns nothing: top-ups
  and debt covers are open to anyone, so the owner key never reaches the Worker. Its top-ups are legacy transactions,
  because Lasna refuses EIP-1559 transactions with a zero tip; the first automatic top-up covered a real debt on
  2026-11-12.
- **The tax is never at risk.** The Reserve holds no gas money, and anyone can release a due month, so a stopped
  network delays a release but never keeps the tax from its address.

ETH is the one exception: the Inbox's ETH balance is also its gas money, so an ETH payment missed during a pause
stays in the Inbox for the owner to move.

This ran live on 2026-11-14. To stand in for a payment the reactive contract missed, I switched the rule off, paid
the Inbox, and switched it back on. Nobody touched the payment after that; two clock ticks later it was split and
booked like any other, and `tools/check.py` reports it as covered by a later-tick split:

| Chain | Block | Time (UTC) | Step | Transaction |
|:--|--:|--:|:--|:--|
| Reactive Lasna | 8339062 | 16:05:02 | I switch Base Sepolia's tUSDC rule off | [`0x98ec712a…`](https://lasna.reactscan.net/tx/0x98ec712af6fc7548ce945559492b437768d8b4ad2bb37e3aca9a1ae9c1ba94f5) |
| Base Sepolia | 58752189 | 16:05:06 | 20 tUSDC land in the Inbox | [`0x8255412a…`](https://sepolia.basescan.org/tx/0x8255412a85afabf4436b89763b721e3f7f529ede236d3f0509250b9cbadbc684) |
| Reactive Lasna | 8339066 | 16:05:06 | reactive contract skips it: no rule for this token | [`0x831ecc19…`](https://lasna.reactscan.net/tx/0x831ecc1974af376aee888659200c4cfa72ec5f246d88603c93b6f8e6ef442a3b) |
| Reactive Lasna | 8339106 | 16:05:48 | I switch the rule back on and touch nothing else | [`0x47456da1…`](https://lasna.reactscan.net/tx/0x47456da140a3a4e36c021b576361a023da3557eddea201459e6e45c6a9798587) |
| Reactive Lasna | 8340001 | 16:21:33 | clock tick: the Inbox notes the 20 tUSDC, too young to split | [`0x5a409a5b…`](https://lasna.reactscan.net/tx/0x5a409a5b63c1ac9ba2f918dd68f72e09b4ad06552933992de4b052006b00f680) |
| Reactive Lasna | 8350001 | 19:19:31 | next clock tick asks the Inbox to reconcile again | [`0xcd1e6220…`](https://lasna.reactscan.net/tx/0xcd1e6220cc1c5416bc5a5abf26ea12951cd2b6d7ddb48d2bfe08e9fe95a24bcc) |
| Base Sepolia | 58810528 | 19:19:34 | Inbox splits the 20 tUSDC it had seen: 5.5 locked, 4 saved, 10.5 to spend | [`0x286fcb96…`](https://sepolia.basescan.org/tx/0x286fcb96f9ca2176522fcb49945eb662874c7f7de1492506ab5aee39b527930d) |
| Reactive Lasna | 8350003 | 19:19:34 | reactive contract records that November holds a reserve on Base Sepolia | [`0xf0759ec0…`](https://lasna.reactscan.net/tx/0xf0759ec005fd7b9e02f0bd390f83f8a17dcf33b599d1e5a28be285d54e28f6b3) |

## Safety rules, in the contracts

- Callbacks are accepted only from the Reactive callback proxy **and** only on behalf of this reactive contract.
- The Reserve has no owner; it releases a month only after its due date, and only to the tax address set at
  deployment. Releasing a due month is open to anyone, so the money is never stuck if the network stops.
- The Reserve holds no gas money, so callback fees can never eat into the tax reserve.
- A payment is split once (its id is the chain, transaction and log index); a split for money that never arrived,
  or with a bad rule, is refused and reported, never reverted, so the reactive contract always learns the outcome.
- Gas money for callbacks goes through `Inbox.fund()`, so a top-up is never mistaken for income.
- A payment that cannot be split stays in the Inbox, where the owner can move it; the Reserve is out of reach.

## Limits, stated plainly

- **It runs on gas money that someone tops up.** The clock costs about 0.16 lREACT a day and each payment about
  0.028, paid from the reactive contract's balance. The Worker refills it from a funding wallet, and that wallet is
  refilled by hand from Reactive's free faucet; a contract that runs dry pauses until it is covered, and the
  payments of the pause are then [split by the clock](#when-the-reactive-contract-runs-out-of-lreact).
- **SetAside guards against habit, not against a decision.** Before money arrives, the owner key can switch a rule
  off or set its tax to 0 (`setRule`), change where savings and spending go (`setRoutes`), or move a payment that was
  never split (`sweep`, `withdraw`). Each change is a public transaction from the owner key. What no key can do is take a split payment's
  tax early: the Reserve has no owner.
- **27.5% is a reserve, not a tax bill.** It is the top rate of Brazil's monthly income tax table, used as a flat
  reserve so it covers the tax on dollar income (a token whose price moves, such as ETH, can lose value before it
  is sold); the actual tax is computed from the statement in reais, and the tax address is the wallet I
  pay it from.
- **A release is all or nothing for a month.** If a token in the Reserve refused its transfer, that month's release
  would fail on every tick until the token allowed it. The two tokens in use, the test dollar and ETH, never refuse.
- **A reconciled payment is booked when it is reconciled.** A payment missed during a pause is split one or two ticks
  later and booked in that month, so one that lands minutes before midnight on a month's last day can fall into the
  next month. A pause longer than a month would also skip one month's statement, because a tick closes only the
  previous month.

## Tested like it matters

- **57 Foundry tests** (56 plus the invariant suite, which counts as one) drive the loop end to end: splits, dust, rules switched off, the clock closing a month and
  releasing it to the second, a payment missed during a pause and the race with its own split, a token that returns
  `false` on transfer, forged logs, a release confirmed twice, and the calendar over 130 years. Ten of them
  ([`test/TwoChains.t.sol`](test/TwoChains.t.sol)) run two Inboxes with different rules: each chain splits by its
  own rule, the clock closes and releases both, a payment missed on one chain is reconciled there, a transfer to one
  chain's Inbox reported from another chain is refused, and each chain gets callbacks with its own gas limit.
- **5 invariants hold on both chains over 64 random runs of 40 actions each**
  ([`test/Invariants.t.sol`](test/Invariants.t.sol)): the fuzzer pays on either chain (seen, missed during a pause,
  or dust), moves the clock hours to days at a time, and asks either Reserve to release any month, due or not.
  After every action, on each chain, every dollar is in one of five places, the books match the money (the Reserve
  holds exactly the unreleased tax), no month's tax reaches the tax address before its due date, each month splits
  by its own chain's rule, and two ticks after that chain's last payment only dust is left in its Inbox.
- **[`test/LoopSim.sol`](test/LoopSim.sol)** stands in for the network in Foundry: it places contracts on chains,
  matches subscriptions with their topic filters and wildcards, delivers clock ticks, runs callbacks through each
  chain's proxy until the loop settles, and refuses a callback addressed to a contract on another chain.
- **Mutation testing: 188 of 190 mutants killed** (the full run: [`docs/mutation.txt`](docs/mutation.txt)).
  [`tools/mutate.py`](tools/mutate.py) breaks one thing at a time
  in the five source files (the demo calendar aside) and checks that a test fails. The first run killed 131 and
  named 52 survivors, each of which has a test now; the two-chain contract's run named one more (a log from a chain
  with no Inbox, sent to the zero address), now refused by a test. The two left are equivalent: they loosen a strict
  comparison (`<` to `<=`, `>` to `>=`) where both sides give the same value.

## Check the books yourself

`python3 tools/check.py` reads each chain's Inbox, Reserve and test dollar events from public RPCs and checks, chain
by chain, without trusting the statement page (an excerpt from 2026-11-14; the totals have grown since):

```
== Base Sepolia ==
1. Splits add up and their money moved
ok    split 0x51d6d2da… tUSDC: 40000000 = 11000000 tax + 8000000 saved + 21000000 spent, moved as booked
...
ok    later-tick split 0x286fcb96… tUSDC: 20000000 = 5500000 tax + 4000000 saved + 10500000 spent, moved as booked
2. The Reserve holds what was held minus what was released
ok    tUSDC: held - released = 27500000, Reserve balance 27500000
4. Every payment into the Inbox was split, refused and reported, covered later, or left as dust
ok    tUSDC payment 0xe593c99e… at 2026-11-13 17:52 UTC: split
...
ok    tUSDC payment 0x8255412a… at 2026-11-14 16:05 UTC: covered by a later-tick split

== Ethereum Sepolia ==
1. Splits add up and their money moved
ok    split 0xa4ff93a9… tUSDC: 40000000 = 11000000 tax + 8000000 saved + 21000000 spent, moved as booked
...
2. The Reserve holds what was held minus what was released
ok    tUSDC: held - released = 22000000, Reserve balance 22000000
4. Every payment into the Inbox was split, refused and reported, covered later, or left as dust
ok    tUSDC payment 0xe559b6b4… at 2026-11-13 17:53 UTC: split
...

all checks passed
```

Standard library only, no key (it carries its own Keccak-256, checked against Foundry's `cast`). Check 3 (the
Reserve paid only the tax address, and only after the due date) passed on the [four-hour-month demo](#the-whole-month-live-in-four-hours)
and has nothing to check on the live chains until their first release: November's statement goes on-chain on the first clock tick of 2026-12-01 (UTC), and November's reserve is released
on the first tick after 2026-12-20 00:00 UTC.

## Try it

The test dollar has a faucet on both chains: call `faucet()` on `TestUSDC` (100 tUSDC a day per address), send 10
tUSDC or more to that chain's Inbox, and the split lands seconds later (usually in the next block on Ethereum Sepolia); the
statement page shows it within five minutes. On Base Sepolia the page itself walks you through it with your wallet.
From a terminal, with Foundry's `cast` and a testnet key that holds some tUSDC and a little test ETH for gas:

```bash
ETH_PRIVATE_KEY=0x... python3 tools/pay.py base 20     # pays the Inbox, then prints the split when it lands
```

```
paid 20 tUSDC into the Inbox on Base Sepolia: block 59219318, 0xaecbc9eb59104394a53f59fe05dd44a6e711dbea32a31c86a4822804fafa2619
waiting for the reactive contract on Reactive Lasna to split it...
split in block 59219327, 9 blocks later (about 1.8 s): 5.5 tUSDC tax locked, 4 saved, 10.5 to spend
  0x0f769e0c37c677e961d3aa576121893ac1af6ec9f8b3d7d401cb0fc26cba7d59
```

## Going live

For the buildathon it runs on testnets with a test dollar. On mainnet the contracts stay as they are; only the
addresses they are given change:

- the reactive contract on Reactive mainnet (chain 1597, `https://mainnet-rpc.rnk.dev/`), paid in REACT;
- an Inbox on Base (chain 8453), wired to Base's callback proxy `0xCc780DdE33f56f55dE778D42c930959374a4a068` (from
  [Reactive's docs](https://dev.reactive.network/origins-and-destinations)), one more line in `net_info`
  ([`script/common.sh`](script/common.sh));
- a rule for Base's USDC (`0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`): 27.5% tax, 20% savings;
- real wallets for tax, savings and spending, and the Worker pointed at the new addresses.

The gas is the same as measured here, paid in REACT on Reactive and in ETH on Base.

## What it costs

Each payment is one reactive transaction to decide, one callback to split, and one reactive transaction to confirm;
each clock tick is one reactive transaction (about 8 a day) and one reconcile callback per chain. Measured on Lasna:
a payment costs about 0.028 lREACT, and a tick costs 0.0153 lREACT with one chain and 0.0201 with two (the first v3 tick, [`0x2cbf9b90…`](https://lasna.reactscan.net/tx/0x2cbf9b90c3f9c9261598681312e45c333d919a93c1ef4978059af6ceed42aaa5)),
so the clock alone burns about 0.16 lREACT a day. Callbacks are paid in each chain's ETH
by its Inbox: about 9.5e-7 ETH a split on Base Sepolia (1.9e-6 for a month's first, which creates its storage),
and under 3e-11 ETH on Ethereum Sepolia (2.6e-11 for a month's first, 1.22M gas at 21 wei), where the Reactive
relayer pays about 20 wei of gas. Two lessons set the callback gas limits. From the first deployment
([`deployments/base_sepolia-v0.json`](deployments/base_sepolia-v0.json)): the callback proxy keeps part of the limit
for itself (of 500k, the split received about 318k and ran out after its transfers), so Base Sepolia gets 900k. From
Ethereum Sepolia: a month's first split used 1.22M gas there (315k on Base Sepolia), so it gets 3M.
Fees follow the gas used, not the limit.

## The statement

[`services/worker`](services/worker) is a Cloudflare Worker that is **not in the loop**. Every 5 minutes it indexes
the events of every chain into a journal (a Durable Object), follows each payment from its transfer to its split, and
prices it in reais: the token's dollar price at the time, times the Central Bank's PTAX dollar buy rate for the last
business day of the first half of the previous month (the rule for income received in foreign currency). It shows
the reserve's lock and due date per month and chain, and serves a CSV per month with a chain column. It also tops up
the reactive contract and each Inbox when they run low. The rates are for the tax return; SetAside does not compute
tax.

## Live on testnet

| Contract | Chain | Address |
|:--|:--|:--|
| `SetAsideReactive` | Reactive Lasna | [`0x43cA027708bf3252dAE69e02c4CFe469cC3e0f1c`](https://lasna.reactscan.net/address/0x43cA027708bf3252dAE69e02c4CFe469cC3e0f1c) |
| `Inbox` (pay here) | Base Sepolia | [`0x31C6b8ba3663C08FA837169bC06220f17D6c947c`](https://sepolia.basescan.org/address/0x31C6b8ba3663C08FA837169bC06220f17D6c947c) |
| `Reserve` | Base Sepolia | [`0xAE92D6535d9a3d4101dB11423d023bFDb20a4e32`](https://sepolia.basescan.org/address/0xAE92D6535d9a3d4101dB11423d023bFDb20a4e32) |
| `TestUSDC` (test dollar, `faucet()`) | Base Sepolia | [`0x61b133c21BBB8066184191ed9785e6C2459Ffe49`](https://sepolia.basescan.org/address/0x61b133c21BBB8066184191ed9785e6C2459Ffe49) |
| `Inbox` (pay here) | Ethereum Sepolia | [`0xE1D13BfD8CCcd433d708F1982AE39935873FD627`](https://sepolia.etherscan.io/address/0xE1D13BfD8CCcd433d708F1982AE39935873FD627) |
| `Reserve` | Ethereum Sepolia | [`0x3637E13f700C9D16cca7b363363C2589Ed674fc7`](https://sepolia.etherscan.io/address/0x3637E13f700C9D16cca7b363363C2589Ed674fc7) |
| `TestUSDC` (test dollar, `faucet()`) | Ethereum Sepolia | [`0x03D4086548837E73B331C4DAeFbE4a3F9D04F53A`](https://sepolia.etherscan.io/address/0x03D4086548837E73B331C4DAeFbE4a3F9D04F53A) |

All of it in [`deployments/v3.json`](deployments/v3.json). Earlier one-chain deployments, kept for their history:
[v2](deployments/base_sepolia-v2.json) (`reconcile` and the faucet), [v1](deployments/base_sepolia-v1.json) (the first
payments, and the first debt the Worker covered) and [v0](deployments/base_sepolia-v0.json) (the callback gas lesson above).

## Reproduce

```bash
git clone --recurse-submodules https://github.com/AndriyAmaro/setaside && cd setaside
forge test                                     # 57 tests (56 plus the suite of 5 invariants), on one chain and on two
python3 tools/check.py                         # the books on both chains, from public chain data
python3 tools/check.py --deployment demo-fast  # the four-hour-month demo, its release included
(cd services/worker && npm ci && npm test)     # the statement: the first live payments on both chains
script/deploy.sh                               # your own, on both chains (needs below)
```

`script/deploy.sh` needs Foundry, a testnet key file (`KEY_FILE`, JSON `{"data": {"private_key": "0x..."}}`, never
printed) holding test gas on Lasna, Base Sepolia and Ethereum Sepolia, and `~/.config/setaside/wallets.json` naming
the tax and savings addresses (`{"tax": {"address": "0x..."}, "savings": {"address": "0x..."}}`); the deployer
owns the contracts and is the spending address.

## Repository map

| Path | What it is |
|:--|:--|
| `src/SetAsideReactive.sol` | the reactive contract on Lasna: a desk per chain, rules, splits, the clock, reconcile |
| `src/Inbox.sol` | where income is paid; executes splits, reconciles, statements and releases |
| `src/Reserve.sol` | the tax reserve: no owner, locked until due, pays only the tax address |
| `src/Calendar.sol` | months and due dates in UTC |
| `src/TestUSDC.sol` | the test dollar used on testnet, with a daily faucet |
| `src/demo/FastMonths.sol` | the demo calendar: four-hour months over the same contracts |
| `test/` | Foundry tests (one chain and two), the invariants and the loop simulator |
| `script/` | the deployment (`deploy.sh`, its helpers in `common.sh`) and the Worker's wiring (`wire_worker.py`) |
| `services/worker/` | the statement page, the CSV and the funding monitor |
| `tools/check.py`, `tools/pay.py`, `tools/mutate.py` | the books from public chain data; a payment from a terminal, with its split; mutation testing |
| `deployments/` | public addresses |
| `docs/img/` | screenshots of the statement page |

## Disclosure

Built by Andri Amaro with the help of an AI coding agent, during the Reactive Omni Buildathon. Testnet only, with a
test dollar. The statement is a record for the tax return, not tax advice.

License: [MIT](LICENSE).
