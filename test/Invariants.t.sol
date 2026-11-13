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

/// @notice The whole loop as one contract the fuzzer drives, with an Inbox on two chains (Base Sepolia and Ethereum
///         Sepolia, each with its own test dollar and rule) kept by one reactive contract: payments (seen, missed during
///         a pause, or dust) on either chain, clock ticks hours to days apart, and releases by anyone. Every action
///         settles the loop like the network would.
contract World is LoopSim {
    uint256 public constant START = 1794484800; // 2026-11-12 12:00 UTC
    uint256 public constant USDC = 1e6;
    uint256 public constant MIN = 10 * USDC; // the dust line of both tUSDC rules
    uint256 public constant SEPOLIA = 11155111;

    struct Desk {
        uint256 chainId;
        Inbox inbox;
        Reserve reserve;
        TestUSDC usdc;
        uint16 taxBps;
        uint16 saveBps;
        uint256 ticksSincePayment;
    }

    SetAsideReactive public reactive;
    Desk[2] internal _desks;
    address public taxTo = makeAddr("taxTo");
    address public spendTo = makeAddr("spendTo");
    address public savingsTo = makeAddr("savingsTo");

    uint256 public clock = START;
    uint256 public payments;
    uint256 public missed;
    uint256 public ticks;

    constructor() {
        vm.warp(START);
        _installSystem();
        reactive = new SetAsideReactive();
        simReactive = IReactive(payable(address(reactive)));
        _addDesk(0, CHAIN, proxy, 2750, 2000);
        address sepoliaProxy = makeAddr("sepoliaCallbackProxy");
        proxyOf[SEPOLIA] = sepoliaProxy;
        _addDesk(1, SEPOLIA, sepoliaProxy, 1500, 0);
        _settle();
    }

    function _addDesk(uint256 i, uint256 chainId, address proxy_, uint16 taxBps, uint16 saveBps) private {
        Inbox inbox = new Inbox(IPayable(payable(proxy_)), address(reactive), taxTo, spendTo, savingsTo);
        TestUSDC usdc = new TestUSDC();
        if (chainId != CHAIN) {
            chainOf[address(inbox)] = chainId;
            chainOf[address(inbox.reserve())] = chainId;
            chainOf[address(usdc)] = chainId;
        }
        _desks[i] = Desk(chainId, inbox, inbox.reserve(), usdc, taxBps, saveBps, 0);
        reactive.addInbox(chainId, address(inbox), chainId == SEPOLIA ? 3_000_000 : 900_000);
        reactive.setRule(chainId, address(usdc), true, taxBps, saveBps, MIN);
    }

    function desk(uint256 i) external view returns (Desk memory) {
        return _desks[i];
    }

    function pay(uint256 amount, uint256 who, bool sepolia) external {
        _transfer(_desks[sepolia ? 1 : 0], bound(amount, 1, 1_000_000 * USDC), who);
        _settle();
    }

    function payDust(uint256 amount, uint256 who, bool sepolia) external {
        _transfer(_desks[sepolia ? 1 : 0], bound(amount, 1, MIN - 1), who);
        _settle();
    }

    /// @dev A payment the reactive contract never sees, as if it were paused for debt when it landed.
    function payWhilePaused(uint256 amount, uint256 who, bool sepolia) external {
        _transfer(_desks[sepolia ? 1 : 0], bound(amount, 1, 1_000_000 * USDC), who);
        vm.getRecordedLogs(); // drop the Transfer before the loop can deliver it
        missed++;
    }

    function tick(uint256 hoursLater) external {
        clock += bound(hoursLater, 1, 12 * 24) * 1 hours;
        vm.roll(block.number + 1);
        _tick(clock);
        ticks++;
        _desks[0].ticksSincePayment++;
        _desks[1].ticksSincePayment++;
    }

    /// @dev Anyone may ask a Reserve to release a month, due or not: a stopped network never keeps the tax, and an
    ///      early ask must fail.
    function releaseByAnyone(uint256 monthsBack, uint256 who, bool sepolia) external {
        uint256 month = Calendar.monthOf(clock);
        for (uint256 i = bound(monthsBack, 0, 3); i > 0 && month > Calendar.monthOf(START); --i) {
            month = Calendar.previous(month);
        }
        vm.prank(address(uint160(bound(who, 1, type(uint160).max))));
        try _desks[sepolia ? 1 : 0].reserve.release(month) { } catch { } // before the due date it must refuse
        _settle();
    }

    function _transfer(Desk storage d, uint256 amount, uint256 who) private {
        address payer = address(uint160(0x5e7a51de0000 + bound(who, 1, 20)));
        d.usdc.mint(payer, amount);
        vm.roll(block.number + 1);
        vm.prank(payer);
        d.usdc.transfer(address(d.inbox), amount);
        payments++;
        d.ticksSincePayment = 0;
    }

    // ------------------------------------------------------------ views for the invariants

    function months() public view returns (uint256[] memory list) {
        uint256 n;
        for (uint256 m = Calendar.monthOf(START); m <= Calendar.monthOf(clock); m = Calendar.next(m)) ++n;
        list = new uint256[](n);
        uint256 m2 = Calendar.monthOf(START);
        for (uint256 i; i < n; ++i) (list[i], m2) = (m2, Calendar.next(m2));
    }

    function booked(uint256 i) external view returns (uint256 income, uint256 tax, uint256 dueTax, uint256 held) {
        Desk storage d = _desks[i];
        uint256[] memory list = months();
        for (uint256 j; j < list.length; ++j) {
            (uint128 inc, uint128 t,,) = d.inbox.totals(list[j], address(d.usdc));
            income += inc;
            tax += t;
            if (clock >= d.reserve.dueAt(list[j])) dueTax += t;
            held += d.reserve.held(list[j], address(d.usdc));
        }
    }
}

contract SetAsideInvariants is Test {
    World internal world;

    function setUp() public {
        world = new World();
        bytes4[] memory actions = new bytes4[](5);
        actions[0] = World.pay.selector;
        actions[1] = World.payDust.selector;
        actions[2] = World.payWhilePaused.selector;
        actions[3] = World.tick.selector;
        actions[4] = World.releaseByAnyone.selector;
        targetSelector(FuzzSelector({ addr: address(world), selectors: actions }));
        targetContract(address(world));
    }

    function _bal(World.Desk memory d, address who) internal view returns (uint256) {
        return d.usdc.balanceOf(who);
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 40
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_every_dollar_is_in_one_of_five_places() public view {
        for (uint256 i; i < 2; ++i) {
            World.Desk memory d = world.desk(i);
            uint256 sum = _bal(d, address(d.reserve)) + _bal(d, world.taxTo()) + _bal(d, world.savingsTo())
                + _bal(d, world.spendTo()) + _bal(d, address(d.inbox));
            assertEq(sum, d.usdc.totalSupply(), "no tUSDC ends up anywhere else, on either chain");
        }
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 40
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_the_books_match_the_money() public view {
        for (uint256 i; i < 2; ++i) {
            World.Desk memory d = world.desk(i);
            (uint256 income, uint256 tax,, uint256 held) = world.booked(i);
            assertEq(income, d.usdc.totalSupply() - _bal(d, address(d.inbox)), "every dollar that left an Inbox is booked there");
            assertEq(_bal(d, address(d.reserve)), held, "a Reserve holds exactly what it booked and did not release");
            assertEq(_bal(d, address(d.reserve)) + _bal(d, world.taxTo()), tax, "every tax dollar is locked or paid out");
        }
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 40
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_the_tax_address_is_never_paid_early() public view {
        for (uint256 i; i < 2; ++i) {
            (,, uint256 dueTax,) = world.booked(i);
            World.Desk memory d = world.desk(i);
            assertLe(_bal(d, world.taxTo()), dueTax, "only months past their due date reach the tax address");
        }
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 40
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_each_month_splits_by_its_chains_rule() public view {
        uint256[] memory list = world.months();
        for (uint256 i; i < 2; ++i) {
            World.Desk memory d = world.desk(i);
            for (uint256 j; j < list.length; ++j) {
                (uint128 income, uint128 tax, uint128 saved, uint128 spent) = d.inbox.totals(list[j], address(d.usdc));
                assertEq(uint256(tax) + saved + spent, income, "a month's parts add up to its income");
                assertLe(uint256(tax) * 10_000, uint256(income) * d.taxBps, "never more than the chain's tax share");
                assertLe(uint256(saved) * 10_000, uint256(income) * d.saveBps, "never more than the chain's savings share");
            }
        }
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 40
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_two_ticks_after_a_chains_last_payment_only_dust_is_left_there() public view {
        for (uint256 i; i < 2; ++i) {
            World.Desk memory d = world.desk(i);
            if (d.ticksSincePayment >= 2) {
                assertLt(_bal(d, address(d.inbox)), world.MIN(), "a missed payment or piled-up dust is split by then");
            }
        }
    }
}
