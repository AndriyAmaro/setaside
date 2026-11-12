// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { LoopSim } from "./LoopSim.sol";
import { Calendar } from "../src/Calendar.sol";
import { Inbox } from "../src/Inbox.sol";
import { Reserve } from "../src/Reserve.sol";
import { SetAsideReactive } from "../src/SetAsideReactive.sol";
import { TestUSDC } from "../src/TestUSDC.sol";

/// @notice The whole loop as one contract the fuzzer drives: payments (seen, missed during a pause, or dust), clock
///         ticks hours to days apart, and releases by anyone. Every action settles the loop like the network would.
contract World is LoopSim {
    uint256 public constant START = 1794484800; // 2026-11-12 12:00 UTC
    uint256 public constant USDC = 1e6;
    uint256 public constant MIN = 10 * USDC; // the dust line of the tUSDC rule

    SetAsideReactive public reactive;
    Inbox public inbox;
    Reserve public reserve;
    TestUSDC public usdc;
    address public taxTo = makeAddr("taxTo");
    address public spendTo = makeAddr("spendTo");
    address public savingsTo = makeAddr("savingsTo");

    uint256 public clock = START;
    uint256 public ticksSincePayment;
    uint256 public payments;
    uint256 public missed;
    uint256 public ticks;

    constructor() {
        vm.warp(START);
        _installSystem();
        reactive = new SetAsideReactive(CHAIN);
        simReactive = IReactive(payable(address(reactive)));
        inbox = new Inbox(IPayable(payable(proxy)), address(reactive), taxTo, spendTo, savingsTo);
        reserve = inbox.reserve();
        reactive.setInbox(address(inbox));
        usdc = new TestUSDC();
        reactive.setRule(address(usdc), true, 2750, 2000, MIN);
        _settle();
    }

    function pay(uint256 amount, uint256 who) external {
        _transfer(bound(amount, 1, 1_000_000 * USDC), who);
        _settle();
    }

    function payDust(uint256 amount, uint256 who) external {
        _transfer(bound(amount, 1, MIN - 1), who);
        _settle();
    }

    /// @dev A payment the reactive contract never sees, as if it were paused for debt when it landed.
    function payWhilePaused(uint256 amount, uint256 who) external {
        _transfer(bound(amount, 1, 1_000_000 * USDC), who);
        vm.getRecordedLogs(); // drop the Transfer before the loop can deliver it
        missed++;
    }

    function tick(uint256 hoursLater) external {
        clock += bound(hoursLater, 1, 12 * 24) * 1 hours;
        vm.roll(block.number + 1);
        _tick(clock);
        ticks++;
        ticksSincePayment++;
    }

    /// @dev Anyone may ask the Reserve to release a month, due or not: a stopped network never keeps the tax, and an
    ///      early ask must fail.
    function releaseByAnyone(uint256 monthsBack, uint256 who) external {
        uint256 month = Calendar.monthOf(clock);
        for (uint256 i = bound(monthsBack, 0, 3); i > 0 && month > Calendar.monthOf(START); --i) {
            month = Calendar.previous(month);
        }
        vm.prank(address(uint160(bound(who, 1, type(uint160).max))));
        try reserve.release(month) { } catch { } // before the due date it must refuse, and the invariants check it did
        _settle();
    }

    function _transfer(uint256 amount, uint256 who) private {
        address payer = address(uint160(0x5e7a51de0000 + bound(who, 1, 20)));
        usdc.mint(payer, amount);
        vm.roll(block.number + 1);
        vm.prank(payer);
        usdc.transfer(address(inbox), amount);
        payments++;
        ticksSincePayment = 0;
    }

    // ------------------------------------------------------------ views for the invariants

    function months() public view returns (uint256[] memory list) {
        uint256 n;
        for (uint256 m = Calendar.monthOf(START); m <= Calendar.monthOf(clock); m = Calendar.next(m)) ++n;
        list = new uint256[](n);
        uint256 m2 = Calendar.monthOf(START);
        for (uint256 i; i < n; ++i) (list[i], m2) = (m2, Calendar.next(m2));
    }

    function booked() external view returns (uint256 income, uint256 tax, uint256 dueTax, uint256 held) {
        uint256[] memory list = months();
        for (uint256 i; i < list.length; ++i) {
            (uint128 inc, uint128 t,,) = inbox.totals(list[i], address(usdc));
            income += inc;
            tax += t;
            if (clock >= reserve.dueAt(list[i])) dueTax += t;
            held += reserve.held(list[i], address(usdc));
        }
    }
}

contract SetAsideInvariants is Test {
    World internal world;
    TestUSDC internal usdc;

    function setUp() public {
        world = new World();
        usdc = world.usdc();
        bytes4[] memory actions = new bytes4[](5);
        actions[0] = World.pay.selector;
        actions[1] = World.payDust.selector;
        actions[2] = World.payWhilePaused.selector;
        actions[3] = World.tick.selector;
        actions[4] = World.releaseByAnyone.selector;
        targetSelector(FuzzSelector({ addr: address(world), selectors: actions }));
        targetContract(address(world));
    }

    function _bal(address who) internal view returns (uint256) {
        return usdc.balanceOf(who);
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 40
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_every_dollar_is_in_one_of_five_places() public view {
        uint256 sum = _bal(address(world.reserve())) + _bal(world.taxTo()) + _bal(world.savingsTo())
            + _bal(world.spendTo()) + _bal(address(world.inbox()));
        assertEq(sum, usdc.totalSupply(), "no tUSDC ends up anywhere else");
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 40
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_the_books_match_the_money() public view {
        (uint256 income, uint256 tax,, uint256 held) = world.booked();
        assertEq(income, usdc.totalSupply() - _bal(address(world.inbox())), "every dollar that left the Inbox is booked");
        assertEq(_bal(address(world.reserve())), held, "the Reserve holds exactly what it booked and did not release");
        assertEq(_bal(address(world.reserve())) + _bal(world.taxTo()), tax, "every tax dollar is locked or paid out");
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 40
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_the_tax_address_is_never_paid_early() public view {
        (,, uint256 dueTax,) = world.booked();
        assertLe(_bal(world.taxTo()), dueTax, "only months past their due date reach the tax address");
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 40
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_each_month_splits_by_its_rule() public view {
        uint256[] memory list = world.months();
        for (uint256 i; i < list.length; ++i) {
            (uint128 income, uint128 tax, uint128 saved, uint128 spent) = world.inbox().totals(list[i], address(usdc));
            assertEq(uint256(tax) + saved + spent, income, "a month's parts add up to its income");
            assertLe(uint256(tax) * 10_000, uint256(income) * 2750, "never more than 27.5% to tax");
            assertLe(uint256(saved) * 10_000, uint256(income) * 2000, "never more than 20% to savings");
        }
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 40
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_two_ticks_after_the_last_payment_only_dust_is_left() public view {
        if (world.ticksSincePayment() >= 2) {
            assertLt(_bal(address(world.inbox())), world.MIN(), "a missed payment or piled-up dust is split by then");
        }
    }
}
