// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { LoopSim } from "./LoopSim.sol";
import { Calendar } from "../src/Calendar.sol";
import { Inbox } from "../src/Inbox.sol";
import { Reserve } from "../src/Reserve.sol";
import { SetAsideReactive } from "../src/SetAsideReactive.sol";
import { TestUSDC } from "../src/TestUSDC.sol";

contract CalendarTest is LoopSim {
    function test_months_and_days_in_utc() public pure {
        assertEq(Calendar.monthOf(1794484800), 202611); // 2026-11-12 12:00
        assertEq(Calendar.monthOf(1796083199), 202611); // 2026-11-30 23:59:59
        assertEq(Calendar.monthOf(1796083200), 202612); // 2026-12-01 00:00
        assertEq(Calendar.monthOf(1798761600), 202701); // 2027-01-01
        assertEq(Calendar.monthOf(1835438400), 202802); // 2028-02-29, a leap day
        assertEq(Calendar.monthOf(1835481600), 202803);
        assertEq(Calendar.monthOf(0), 197001);
        assertEq(Calendar.at(202612, 20), 1797724800);
        assertEq(Calendar.at(202612, 1), 1796083200);
        assertEq(Calendar.at(202803, 1), 1835481600);
        assertEq(Calendar.next(202612), 202701);
        assertEq(Calendar.previous(202701), 202612);
        assertEq(Calendar.next(202611), 202612);
    }

    function testFuzz_month_start_round_trips(uint256 day) public pure {
        day = bound(day, 0, 200 * 366); // 1970 to about 2170
        uint256 month = Calendar.monthOf(day * 1 days);
        uint256 start = Calendar.at(month, 1);
        assertLe(start, day * 1 days);
        assertEq(Calendar.monthOf(start), month);
        if (start > 0) assertEq(Calendar.monthOf(start - 1), Calendar.previous(month));
        assertEq(Calendar.monthOf(Calendar.at(Calendar.next(month), 1)), Calendar.next(month));
    }
}

contract SetAsideTest is LoopSim {
    uint256 internal constant NOV_12 = 1794484800; // 2026-11-12 12:00 UTC
    uint256 internal constant DEC_1 = 1796083200;
    uint256 internal constant DEC_20 = 1797724800; // November's tax is due
    uint256 internal constant USDC = 1e6;

    SetAsideReactive internal reactive;
    Inbox internal inbox;
    Reserve internal reserve;
    TestUSDC internal usdc;

    address internal taxTo = makeAddr("taxTo");
    address internal spendTo = makeAddr("spendTo");
    address internal savingsTo = makeAddr("savingsTo");
    address internal payer = makeAddr("dorahacks");

    function setUp() public {
        vm.warp(NOV_12);
        _installSystem();
        reactive = new SetAsideReactive(CHAIN);
        simReactive = IReactive(payable(address(reactive)));
        inbox = new Inbox(IPayable(payable(proxy)), address(reactive), taxTo, spendTo, savingsTo);
        reserve = inbox.reserve();
        reactive.setInbox(address(inbox));
        usdc = new TestUSDC();
        reactive.setRule(address(usdc), true, 2750, 2000, 10 * USDC); // 27.5% tax, 20% savings, under 10 is dust
        reactive.setRule(address(0), true, 2750, 0, 0.001 ether);
        _settle();
    }

    function _pay(uint256 amount) internal {
        usdc.mint(payer, amount);
        vm.prank(payer);
        usdc.transfer(address(inbox), amount);
        _settle();
    }

    // ---------------------------------------------------------------- the split

    function test_a_prize_is_split_the_moment_it_lands() public {
        _pay(1000 * USDC);
        assertEq(usdc.balanceOf(address(reserve)), 275 * USDC, "27.5% locked for tax");
        assertEq(usdc.balanceOf(savingsTo), 200 * USDC);
        assertEq(usdc.balanceOf(spendTo), 525 * USDC);
        assertEq(usdc.balanceOf(address(inbox)), 0);
        assertEq(reserve.held(202611, address(usdc)), 275 * USDC);
        (uint256 income, uint256 tax, uint256 saved, uint256 spent) = inbox.totals(202611, address(usdc));
        assertEq(income, 1000 * USDC);
        assertEq(tax + saved + spent, income);
        uint256[] memory pending = reactive.pendingMonths();
        assertEq(pending.length, 1);
        assertEq(pending[0], 202611);
        assertEq(callbacksDelivered, 1, "one callback per payment");
    }

    function test_a_first_split_of_the_month_fits_well_inside_the_callback_gas() public {
        usdc.mint(address(inbox), 1000 * USDC); // recorded, but split by hand below to measure it
        vm.prank(proxy);
        uint256 before = gasleft();
        inbox.split(address(reactive), address(usdc), payer, 1000 * USDC, 2750, 2000, bytes32("first"));
        uint256 used = before - gasleft();
        // the proxy forwarded about 318k of a 500k limit on Base Sepolia; the limit is now 900k
        assertLt(used, 400_000, "first split of a month");
        assertGt(reactive.CALLBACK_GAS(), 2 * used);
    }

    function test_eth_paid_to_the_inbox_is_split_too() public {
        vm.deal(payer, 1 ether);
        vm.prank(payer);
        (bool ok,) = address(inbox).call{ value: 1 ether }("");
        assertTrue(ok);
        _settle();
        assertEq(address(reserve).balance, 0.275 ether);
        assertEq(spendTo.balance, 0.725 ether);
        assertEq(reserve.held(202611, address(0)), 0.275 ether);
    }

    function test_gas_money_sent_through_fund_is_not_income() public {
        vm.deal(address(this), 1 ether);
        inbox.fund{ value: 0.01 ether }();
        _settle();
        assertEq(callbacksDelivered, 0);
        assertEq(address(inbox).balance, 0.01 ether);
    }

    function test_dust_is_left_alone_without_a_callback() public {
        _pay(5 * USDC);
        assertEq(callbacksDelivered, 0);
        assertEq(usdc.balanceOf(address(inbox)), 5 * USDC);
    }

    function test_a_token_without_a_rule_is_not_even_watched() public {
        TestUSDC other = new TestUSDC();
        other.mint(address(inbox), 1000 * USDC);
        _settle();
        assertEq(reactsDelivered, 0, "no subscription, no reactive transaction, no cost");
    }

    function test_a_rule_switched_off_leaves_payments_in_the_inbox() public {
        reactive.setRule(address(usdc), false, 2750, 2000, 10 * USDC);
        _pay(1000 * USDC);
        assertEq(callbacksDelivered, 0);
        assertEq(usdc.balanceOf(address(inbox)), 1000 * USDC);
        inbox.sweep(address(usdc), 1000 * USDC, spendTo); // the owner can still move it
        assertEq(usdc.balanceOf(spendTo), 1000 * USDC);
    }

    function test_the_same_payment_is_never_split_twice() public {
        _pay(1000 * USDC);
        deal(address(usdc), address(inbox), 1000 * USDC); // balance for a second split (no Transfer), so only the id can stop it
        bytes32 id = _lastIncomeId();
        vm.prank(proxy);
        inbox.split(address(reactive), address(usdc), payer, 1000 * USDC, 2750, 2000, id);
        _settle();
        assertTrue(_saw(address(inbox), keccak256("SplitSkipped(bytes32,address,uint8)"), id));
        assertEq(usdc.balanceOf(address(reserve)), 275 * USDC);
    }

    function test_a_split_for_money_that_never_arrived_is_refused() public {
        vm.prank(proxy);
        inbox.split(address(reactive), address(usdc), payer, 1000 * USDC, 2750, 2000, bytes32("ghost"));
        _settle();
        assertTrue(_saw(address(inbox), keccak256("SplitSkipped(bytes32,address,uint8)"), bytes32("ghost")));
        assertEq(usdc.balanceOf(address(reserve)), 0);
    }

    // ---------------------------------------------------------------- the clock

    function test_anyone_can_take_100_tusdc_a_day_from_the_faucet_and_pay_the_inbox() public {
        address judge = makeAddr("judge");
        vm.startPrank(judge);
        usdc.faucet();
        vm.expectRevert(abi.encodeWithSelector(TestUSDC.FaucetCooldown.selector, NOV_12 + 1 days));
        usdc.faucet();
        usdc.transfer(address(inbox), 100 * USDC);
        vm.stopPrank();
        _settle();
        assertEq(usdc.balanceOf(address(reserve)), 27.5e6, "split like any payment");
        vm.warp(NOV_12 + 1 days);
        vm.prank(judge);
        usdc.faucet();
        assertEq(usdc.balanceOf(judge), 100 * USDC);
    }

    // ---------------------------------------------------------------- payments the reactive contract missed

    function test_a_payment_missed_while_the_reactive_contract_was_paused_is_split_on_a_later_tick() public {
        deal(address(usdc), address(inbox), 1000 * USDC); // the Transfer landed while no event reached the contract
        _tick(NOV_12 + 3 hours);
        assertEq(usdc.balanceOf(address(inbox)), 1000 * USDC, "the first tick only notes the balance");
        _tick(NOV_12 + 6 hours);
        assertEq(usdc.balanceOf(address(inbox)), 0);
        assertEq(usdc.balanceOf(address(reserve)), 275 * USDC);
        assertEq(usdc.balanceOf(savingsTo), 200 * USDC);
        assertEq(usdc.balanceOf(spendTo), 525 * USDC);
        (uint128 income,,,) = inbox.totals(202611, address(usdc));
        assertEq(income, 1000 * USDC, "booked in the month like any split");
        assertEq(reactive.pendingMonths().length, 1, "and its reserve is released when due");
    }

    function test_a_fresh_payment_is_never_reconciled_so_its_own_split_still_lands() public {
        deal(address(usdc), address(inbox), 1000 * USDC); // landed; its split callback is still on its way
        address[] memory tokens = new address[](1);
        tokens[0] = address(usdc);
        uint16[] memory tax = new uint16[](1);
        tax[0] = 2750;
        uint16[] memory save = new uint16[](1);
        save[0] = 2000;
        uint256[] memory min = new uint256[](1);
        min[0] = 10 * USDC;
        vm.prank(proxy);
        inbox.reconcile(address(reactive), tokens, tax, save, min); // a tick in between: the money is not a tick old
        assertEq(usdc.balanceOf(address(inbox)), 1000 * USDC);
        vm.prank(proxy);
        inbox.split(address(reactive), address(usdc), payer, 1000 * USDC, 2750, 2000, keccak256("the payment"));
        assertEq(usdc.balanceOf(address(reserve)), 275 * USDC, "split once, by its own callback");
        vm.prank(proxy);
        inbox.reconcile(address(reactive), tokens, tax, save, min);
        assertEq(usdc.balanceOf(address(reserve)), 275 * USDC, "and not again by the next tick");
    }

    function test_dust_and_tokens_with_the_rule_off_are_left_for_the_owner() public {
        deal(address(usdc), address(inbox), 5 * USDC); // under the 10 USDC dust limit
        _tick(NOV_12 + 3 hours);
        _tick(NOV_12 + 6 hours);
        assertEq(usdc.balanceOf(address(inbox)), 5 * USDC);
        reactive.setRule(address(usdc), false, 2750, 2000, 10 * USDC);
        deal(address(usdc), address(inbox), 1000 * USDC);
        _tick(NOV_12 + 9 hours);
        _tick(NOV_12 + 12 hours);
        assertEq(usdc.balanceOf(address(inbox)), 1000 * USDC);
    }

    function test_on_the_first_tick_of_a_month_the_last_month_statement_goes_on_chain() public {
        _pay(1000 * USDC);
        _pay(500 * USDC);
        _tick(NOV_12 + 3 hours);
        assertFalse(inbox.closed(202611), "the month is not over");
        _tick(DEC_1 + 2 hours);
        assertTrue(inbox.closed(202611));
        assertEq(reactive.lastClosed(), 202611);
        assertTrue(_saw(address(inbox), keccak256("StatementLine(uint256,address,uint256,uint256,uint256,uint256)"), bytes32(uint256(202611))));
        uint256 callbacks = callbacksDelivered;
        _tick(DEC_1 + 5 hours);
        assertEq(callbacksDelivered, callbacks + 1, "closed once: the next tick sends only its reconcile");
    }

    function test_the_reserve_is_released_to_the_tax_address_when_due_and_not_before() public {
        _pay(1000 * USDC);
        _tick(DEC_1 + 2 hours);
        _tick(DEC_20 - 1 hours);
        assertEq(usdc.balanceOf(taxTo), 0, "locked until the 20th");
        _tick(DEC_20 + 2 hours);
        assertEq(usdc.balanceOf(taxTo), 275 * USDC);
        assertEq(usdc.balanceOf(address(reserve)), 0);
        assertEq(reactive.pendingMonths().length, 0);
        uint256 callbacks = callbacksDelivered;
        _tick(DEC_20 + 5 hours);
        assertEq(callbacksDelivered, callbacks + 1, "nothing left to release: the next tick sends only its reconcile");
    }

    function test_if_the_clocks_disagree_the_inbox_refuses_and_the_month_stays_pending() public {
        _pay(1000 * USDC);
        vm.prank(proxy);
        inbox.release(address(reactive), 202611);
        _settle();
        assertEq(usdc.balanceOf(taxTo), 0);
        assertTrue(_saw(address(inbox), keccak256("ReleaseRefused(uint256,uint256)"), bytes32(uint256(202611))));
        assertEq(reactive.pendingMonths().length, 1);
    }

    function test_the_reserve_has_no_owner_and_pays_only_the_tax_address() public {
        _pay(1000 * USDC);
        vm.expectRevert(abi.encodeWithSelector(Reserve.NotDue.selector, DEC_20));
        reserve.release(202611);
        vm.expectRevert(Reserve.NotInbox.selector);
        reserve.hold(202611, address(usdc), 1);
        vm.warp(DEC_20);
        vm.prank(makeAddr("anyone")); // if the network ever stopped, anyone can release a due month, to taxTo only
        reserve.release(202611);
        assertEq(usdc.balanceOf(taxTo), 275 * USDC);
    }

    // ---------------------------------------------------------------- guards

    function test_callbacks_come_only_from_the_proxy_for_this_reactive_contract() public {
        vm.expectRevert();
        inbox.split(address(reactive), address(usdc), payer, 1, 0, 0, bytes32("x"));
        vm.prank(proxy);
        vm.expectRevert();
        inbox.release(makeAddr("impostor"), 202611);
    }

    function test_react_is_for_the_system_contract_only_and_unknown_logs_are_refused() public {
        IReactive.LogRecord memory r;
        r.chainId = CHAIN;
        r.contractAddress = makeAddr("stranger");
        vm.expectRevert();
        reactive.react(r);
        vm.prank(SYSTEM);
        vm.expectRevert(SetAsideReactive.UnexpectedLog.selector);
        reactive.react(r);
    }

    function test_rules_and_wiring_are_the_owner_s() public {
        vm.startPrank(makeAddr("stranger"));
        vm.expectRevert(SetAsideReactive.NotOwner.selector);
        reactive.setRule(address(usdc), true, 10_000, 0, 0);
        vm.expectRevert(Inbox.NotOwner.selector);
        inbox.sweep(address(usdc), 1, makeAddr("stranger"));
        vm.stopPrank();
        vm.expectRevert(SetAsideReactive.BadRule.selector);
        reactive.setRule(address(usdc), true, 9000, 2000, 0);
        vm.expectRevert(SetAsideReactive.InboxAlreadySet.selector);
        reactive.setInbox(makeAddr("other"));
    }

    function test_subscriptions_cover_the_clock_the_inbox_and_each_ruled_token() public view {
        // cron + 5 inbox events + one Transfer subscription for tUSDC (ETH comes through the inbox's own event)
        assertEq(_system().subscriptionCount(), 7);
        uint256 transfer = reactive.TRANSFER_TOPIC();
        uint256 toInbox = uint256(uint160(address(inbox)));
        assertTrue(_system().matches(CHAIN, address(usdc), [transfer, uint256(uint160(payer)), toInbox, 0]));
        assertFalse(_system().matches(CHAIN, address(usdc), [transfer, toInbox, uint256(uint160(spendTo)), 0]), "outgoing");
    }

    function _lastIncomeId() internal view returns (bytes32 id) {
        bytes32 topic = keccak256("SetAside(bytes32,address,uint256,address,uint256,uint256,uint256,uint256)");
        for (uint256 i = seen.length; i > 0; --i) {
            if (seen[i - 1].emitter == address(inbox) && seen[i - 1].topics[0] == topic) return seen[i - 1].topics[1];
        }
    }
}
