# SetAside

**Taxes set aside the moment income lands.** A Reactive Network automation I keep running for myself.

I am a freelance developer in Brazil, and more and more of my income arrives in crypto: hackathon prizes in
stablecoins or network tokens, on whatever chain the organizer pays from. Part of every payment belongs to the tax
office (monthly *carnê-leão*), and the classic mistake is to spend it before it is due. SetAside makes that mistake
impossible: I give organizers my **Inbox** address, and every payment is split the moment it lands, by a reactive
contract on Reactive Network, with no server and no button:

- **27.5% tax**, locked in a **Reserve** until the tax is due. The Reserve has no owner and one rule: nothing leaves
  before the 20th of the next month, and then only to my tax address. Not even I can take it early.
- **20% savings**, sent to my savings address.
- **The rest** to my spending wallet.

The network's own clock does the monthly work: on the first tick of a month the last month's statement goes
on-chain, and on the first tick after the 20th the reserve is released to the tax address. My accountant gets a
statement in reais at the Central Bank's PTAX rate, with a CSV per month.

**Live statement:** <https://setaside.andrifullstackdev.workers.dev/>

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
    C-->>R: tick on the 1st: closeMonth(last month)  (StatementLine, MonthClosed)
    C-->>R: tick after the 20th: release(month)  (Released to the tax address)
```

## Live on testnet

| Contract | Chain | Address |
|---|---|---|
| `SetAsideReactive` | Reactive Lasna | [`0xceEf48496EaF65C5f650747FEd32CeFA4B981F25`](https://lasna.reactscan.net/address/0xceEf48496EaF65C5f650747FEd32CeFA4B981F25) |
| `Inbox` (pay here) | Base Sepolia | [`0x2CeCf5823dc8B36939c05A34077e99D3CBe5e3dE`](https://sepolia.basescan.org/address/0x2CeCf5823dc8B36939c05A34077e99D3CBe5e3dE) |
| `Reserve` | Base Sepolia | [`0x144082d5aDcd7c2b5956FF0aDD8f4D2c593178d9`](https://sepolia.basescan.org/address/0x144082d5aDcd7c2b5956FF0aDD8f4D2c593178d9) |
| `TestUSDC` (test dollar) | Base Sepolia | [`0x6120808B34f463F8354bfcF5549cA4FAB63eB432`](https://sepolia.basescan.org/address/0x6120808B34f463F8354bfcF5549cA4FAB63eB432) |

### The first payment, end to end

1000 tUSDC paid to the Inbox on 2026-11-12:

| Chain | Block | Step | Transaction |
|---|---|---|---|
| Base Sepolia | 57714700 | payment lands in the Inbox | [`0xe1dfbc10…`](https://sepolia.basescan.org/tx/0xe1dfbc10c3c6bea776cc9eecad9098264dce711ef0c09b75e078cb86bd9a86a6) |
| Reactive Lasna | 8144013 | reactive contract applies the rule: split requested | [`0x82eb6e89…`](https://lasna.reactscan.net/tx/0x82eb6e89178da26715b08498f8b2ca2c320b5b28d1a2040b5aafeeb4f5eb1d21) |
| Base Sepolia | 57714707 | Inbox splits, **7 blocks (1.4 s) after the payment**: 275 locked, 200 saved, 525 to spend | [`0x5a43dc08…`](https://sepolia.basescan.org/tx/0x5a43dc080173969327c133f5b7c7ceba6573d09f7578b4119cafe58709d934dc) |
| Reactive Lasna | 8144014 | reactive contract records that November holds a reserve | [`0x07da2c6f…`](https://lasna.reactscan.net/tx/0x07da2c6fa14c4993852c7cbb479e31a646b0b17053d467dc37a283c39f564f2c) |

ETH works the same way: 0.0015 ETH paid at Base Sepolia block 57717193 left 0.0004125 ETH (27.5%) locked in the
Reserve about three seconds later.

## Why this needs a reactive contract

- **It reacts to money arriving, wherever it comes from.** The reactive contract subscribes to ERC-20 `Transfer`
  events *into the Inbox* (one subscription per token I have a rule for) and to the Inbox's `ReceivedEth`. Payers
  do nothing special: an ordinary transfer is the trigger.
- **It keeps time without a cron job of mine.** It subscribes to Reactive Network's own clock (`Cron10000` from the
  system contract, about every 2.8 hours) and does the monthly work on the first tick after each date. The Reserve
  checks the date again with Base Sepolia's own clock, so a wrong clock can never release money early.
- **It holds the rules, the Inbox holds nothing back.** Rules live on Reactive Lasna (`setRule`), dust is ignored
  before any callback is paid for, and every split, statement and release comes back as an event the reactive
  contract confirms, so a lost callback is retried on the next tick instead of forgotten.

## Safety rules, in the contracts

- Callbacks are accepted only from the Reactive callback proxy **and** only on behalf of this reactive contract.
- The Reserve has no owner; it releases a month only after its due date, and only to the tax address set at
  deployment. Releasing a due month is open to anyone, so the money is never stuck if the network stops.
- The Reserve holds no gas money, so callback fees can never eat into the tax reserve.
- A payment is split once (its id is the chain, transaction and log index); a split for money that never arrived,
  or with a bad rule, is refused and reported, never reverted, so the reactive contract always learns the outcome.
- Gas money for callbacks goes through `Inbox.fund()`, so a top-up is never mistaken for income.
- A payment that cannot be split stays in the Inbox, where the owner can move it; the Reserve is out of reach.

## What it costs

Each payment is one reactive transaction to decide, one callback to split, and one reactive transaction to
confirm; each clock tick is one reactive transaction (about 9 a day). A first split of the month uses under 400k gas
(a test keeps it there). Lessons from the first deployment ([`deployments/base_sepolia-v0.json`](deployments/base_sepolia-v0.json)):
the callback proxy keeps part of the callback's gas limit for itself (of 500k, the split received about 318k and
ran out after its transfers), so the limit is 900k; fees follow the gas used, not the limit.

## The statement

[`services/worker`](services/worker) is a Cloudflare Worker that is **not in the loop**. Every 5 minutes it indexes
the events of both chains into a journal (a Durable Object), follows each payment from its transfer to its split,
and prices it in reais: the token's dollar price at the time, times the Central Bank's PTAX dollar buy rate for the
last business day of the first half of the previous month (the rule for income received in foreign currency). It
shows the reserve's lock and due date per month and serves a CSV per month. It also tops up the reactive contract
and the Inbox when they run low. The rates are for my accountant; SetAside does not compute tax.

## Reproduce

```bash
git clone --recurse-submodules https://github.com/AndriyAmaro/setaside && cd setaside
forge test                                     # 19 tests: the split, the clock, the lock, the guards
(cd services/worker && npm ci && npm test)     # the statement, on the first live payment
script/deploy.sh                               # your own: needs a testnet key file (never printed)
```

[`test/LoopSim.sol`](test/LoopSim.sol) stands in for the network in Foundry: it matches subscriptions with their
topic filters and wildcards, delivers clock ticks, and runs callbacks through the proxy until the loop settles.

## Repository map

| Path | What it is |
|---|---|
| `src/SetAsideReactive.sol` | the reactive contract on Lasna: rules, splits, the clock |
| `src/Inbox.sol` | where income is paid; executes splits, statements and releases |
| `src/Reserve.sol` | the tax reserve: no owner, locked until due, pays only the tax address |
| `src/Calendar.sol` | months and due dates in UTC |
| `src/TestUSDC.sol` | the test dollar used on testnet |
| `test/` | Foundry tests and the loop simulator |
| `services/worker/` | the statement page, the CSV and the funding monitor |
| `deployments/` | public addresses |

## Disclosure

Built by Andri Amaro with the help of an AI coding agent, during the Reactive Omni Buildathon. Testnet only, with a
test dollar. The statement is a record for an accountant, not tax advice.

License: MIT.
