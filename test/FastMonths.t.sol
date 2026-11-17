// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { LoopSim } from "./LoopSim.sol";
import { Reserve } from "../src/Reserve.sol";
import { TestUSDC } from "../src/TestUSDC.sol";
import { FastInbox, FastMonths, FastReserve, FastSetAsideReactive } from "../src/demo/FastMonths.sol";

/// @notice The demo calendar runs the production cycle in hours: split, month close with its statement, tax release.
contract FastMonthsTest is LoopSim {
    uint256 internal constant H = 1 hours;
    uint256 internal constant USDC = 1e6;
    uint256 internal constant T0 = 1794484800 + H; // 2026-11-12 13:00 UTC, one hour into a 4-hour month

    FastSetAsideReactive internal reactive;
    FastInbox internal inbox;
    Reserve internal reserve;
    TestUSDC internal usdc;
    uint256 internal m0;
    address internal taxTo = makeAddr("taxTo");
    address internal payer = makeAddr("payer");

    function setUp() public {
        vm.warp(T0);
        _installSystem();
        reactive = new FastSetAsideReactive();
        simReactive = IReactive(payable(address(reactive)));
        inbox = new FastInbox(IPayable(payable(proxy)), address(reactive), taxTo, makeAddr("spendTo"), makeAddr("savingsTo"));
        reserve = inbox.reserve();
        reactive.addInbox(CHAIN, address(inbox), 900_000);
        usdc = new TestUSDC();
        reactive.setRule(CHAIN, address(usdc), true, 2750, 2000, 10 * USDC);
        _settle();
        m0 = T0 / FastMonths.PERIOD;
    }

    function _pay(uint256 amount) internal {
        usdc.mint(payer, amount);
        vm.prank(payer);
        usdc.transfer(address(inbox), amount);
        _settle();
    }

    function test_a_whole_month_closes_and_its_tax_is_released_within_hours() public {
        _pay(1000 * USDC);
        assertEq(reserve.held(m0, address(usdc)), 275 * USDC, "booked in the 4-hour month it landed in");

        _tick(T0 + 2 * H); // still the same month
        assertFalse(inbox.closed(m0));

        uint256 nextStart = (m0 + 1) * FastMonths.PERIOD;
        _tick(nextStart + 30 minutes); // the first tick of the next month closes this one
        assertTrue(inbox.closed(m0));
        assertEq(reactive.lastClosed(CHAIN), m0);
        assertTrue(_saw(address(inbox), keccak256("StatementLine(uint256,address,uint256,uint256,uint256,uint256)"), bytes32(m0)));

        uint256 due = nextStart + FastMonths.DUE_OFFSET; // 2 h 32 min into the next month
        _tick(due - 10 minutes);
        assertEq(usdc.balanceOf(taxTo), 0, "locked until it is due");
        _tick(due + 10 minutes);
        assertEq(usdc.balanceOf(taxTo), 275 * USDC, "released to the tax address, by the clock alone");
        assertEq(usdc.balanceOf(address(reserve)), 0);
        assertEq(reactive.pendingMonths(CHAIN).length, 0);
    }

    function test_every_part_uses_the_fast_calendar() public view {
        uint256 due = (m0 + 1) * FastMonths.PERIOD + FastMonths.DUE_OFFSET;
        assertEq(reserve.dueAt(m0), due, "the Inbox created a FastReserve");
        assertEq(reactive.dueAt(m0), due);
        assertEq(FastMonths.DUE_OFFSET, 152 minutes);
        assertEq(reactive.lastClosed(CHAIN), m0 - 1, "the first month to close is the one the Inbox joined in");
        assertEq(FastReserve(payable(address(reserve))).taxTo(), taxTo);
    }

    function test_the_reserve_still_refuses_an_early_release() public {
        _pay(1000 * USDC);
        uint256 due = reserve.dueAt(m0);
        vm.expectRevert(abi.encodeWithSelector(Reserve.NotDue.selector, due));
        reserve.release(m0);
        vm.warp(due);
        reserve.release(m0); // anyone, once due, and only to the tax address
        assertEq(usdc.balanceOf(taxTo), 275 * USDC);
    }
}
