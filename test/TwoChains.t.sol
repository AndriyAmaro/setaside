// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { LoopSim } from "./LoopSim.sol";
import { Inbox } from "../src/Inbox.sol";
import { Reserve } from "../src/Reserve.sol";
import { SetAsideReactive } from "../src/SetAsideReactive.sol";
import { TestUSDC } from "../src/TestUSDC.sol";

/// @notice One reactive contract keeping the books of two Inboxes: one on Base Sepolia (CHAIN) and one on Ethereum
///         Sepolia. Each chain's income is split, closed and released on its own chain, by its own rule.
contract TwoChainsTest is LoopSim {
    uint256 internal constant SEPOLIA = 11155111;
    uint256 internal constant NOV_12 = 1794484800; // 2026-11-12 12:00 UTC
    uint256 internal constant DEC_1 = 1796083200;
    uint256 internal constant DEC_20 = 1797724800; // November's tax is due
    uint256 internal constant USDC = 1e6;

    SetAsideReactive internal reactive;
    Inbox internal base;
    Inbox internal eth;
    TestUSDC internal baseUsdc;
    TestUSDC internal ethUsdc;

    address internal taxTo = makeAddr("taxTo");
    address internal spendTo = makeAddr("spendTo");
    address internal savingsTo = makeAddr("savingsTo");
    address internal payer = makeAddr("organizer");

    function setUp() public {
        vm.warp(NOV_12);
        _installSystem();
        reactive = new SetAsideReactive();
        simReactive = IReactive(payable(address(reactive)));
        base = new Inbox(IPayable(payable(proxy)), address(reactive), taxTo, spendTo, savingsTo);
        baseUsdc = new TestUSDC();

        address ethProxy = makeAddr("sepoliaCallbackProxy");
        proxyOf[SEPOLIA] = ethProxy;
        eth = new Inbox(IPayable(payable(ethProxy)), address(reactive), taxTo, spendTo, savingsTo);
        ethUsdc = new TestUSDC();
        chainOf[address(eth)] = SEPOLIA;
        chainOf[address(eth.reserve())] = SEPOLIA;
        chainOf[address(ethUsdc)] = SEPOLIA;

        reactive.addInbox(CHAIN, address(base), 900_000);
        reactive.addInbox(SEPOLIA, address(eth), 3_000_000);
        reactive.setRule(CHAIN, address(baseUsdc), true, 2750, 2000, 10 * USDC);
        reactive.setRule(SEPOLIA, address(ethUsdc), true, 1500, 0, 10 * USDC); // another chain, another rule
        _settle();
    }

    function _pay(TestUSDC token, Inbox inbox, uint256 amount) internal {
        token.mint(payer, amount);
        vm.prank(payer);
        token.transfer(address(inbox), amount);
        _settle();
    }

    function test_each_chain_splits_its_own_payments_by_its_own_rule() public {
        _pay(baseUsdc, base, 1000 * USDC);
        _pay(ethUsdc, eth, 1000 * USDC);
        assertEq(baseUsdc.balanceOf(address(base.reserve())), 275 * USDC, "Base: 27.5% locked");
        assertEq(baseUsdc.balanceOf(savingsTo), 200 * USDC, "Base: 20% saved");
        assertEq(ethUsdc.balanceOf(address(eth.reserve())), 150 * USDC, "Sepolia: 15% locked");
        assertEq(ethUsdc.balanceOf(savingsTo), 0, "Sepolia saves nothing");
        assertEq(ethUsdc.balanceOf(spendTo), 850 * USDC);
        (uint256 income,,,) = eth.totals(202611, address(ethUsdc));
        assertEq(income, 1000 * USDC, "booked on the chain it landed on");
        (income,,,) = base.totals(202611, address(ethUsdc));
        assertEq(income, 0, "and nowhere else");
        assertEq(reactive.pendingMonths(CHAIN).length, 1);
        assertEq(reactive.pendingMonths(SEPOLIA).length, 1);
        assertEq(callbacksDelivered, 2, "one callback per payment, each to its own chain");
    }

    function test_the_clock_closes_and_releases_every_chain() public {
        _pay(baseUsdc, base, 1000 * USDC);
        _pay(ethUsdc, eth, 400 * USDC);
        _tick(DEC_1 + 1 hours);
        assertTrue(base.closed(202611), "Base statement closed");
        assertTrue(eth.closed(202611), "Sepolia statement closed");
        assertEq(reactive.lastClosed(CHAIN), 202611);
        assertEq(reactive.lastClosed(SEPOLIA), 202611);
        _tick(DEC_20 + 1 hours);
        assertEq(baseUsdc.balanceOf(taxTo), 275 * USDC, "Base reserve released");
        assertEq(ethUsdc.balanceOf(taxTo), 60 * USDC, "Sepolia reserve released");
        assertEq(reactive.pendingMonths(CHAIN).length, 0);
        assertEq(reactive.pendingMonths(SEPOLIA).length, 0);
    }

    function test_a_month_with_income_on_one_chain_only_still_closes_both() public {
        _pay(ethUsdc, eth, 100 * USDC);
        _tick(DEC_1 + 1 hours);
        assertTrue(base.closed(202611), "an empty month is a statement too");
        assertTrue(eth.closed(202611));
        assertEq(base.tokensOf(202611).length, 0);
    }

    function test_a_payment_missed_on_one_chain_is_reconciled_there() public {
        ethUsdc.mint(address(eth), 500 * USDC);
        vm.getRecordedLogs(); // the reactive contract never sees it, as if paused
        _tick(NOV_12 + 3 hours);
        _tick(NOV_12 + 6 hours);
        assertEq(ethUsdc.balanceOf(address(eth)), 0, "split by the second tick");
        assertEq(ethUsdc.balanceOf(address(eth.reserve())), 75 * USDC, "by Sepolia's rule");
        assertEq(baseUsdc.balanceOf(address(base.reserve())), 0, "Base untouched");
    }

    function test_a_transfer_to_one_chains_inbox_seen_on_another_chain_is_refused() public {
        IReactive.LogRecord memory r;
        r.chainId = CHAIN; // a Transfer to the Sepolia Inbox's address, but reported on Base
        r.contractAddress = address(baseUsdc);
        r.topic0 = reactive.TRANSFER_TOPIC();
        r.topic1 = uint256(uint160(payer));
        r.topic2 = uint256(uint160(address(eth)));
        r.data = abi.encode(1000 * USDC);
        vm.prank(SYSTEM);
        vm.expectRevert(SetAsideReactive.UnexpectedLog.selector);
        reactive.react(r);
        r.chainId = 1; // a chain with no Inbox
        r.topic2 = uint256(uint160(address(base)));
        vm.prank(SYSTEM);
        vm.expectRevert(SetAsideReactive.UnexpectedLog.selector);
        reactive.react(r);
        r.topic2 = 0; // a burn there: the "Inbox" of a chain with none is the zero address, which must match nothing
        vm.prank(SYSTEM);
        vm.expectRevert(SetAsideReactive.UnexpectedLog.selector);
        reactive.react(r);
        r.contractAddress = address(0);
        r.topic0 = reactive.MONTH_CLOSED_TOPIC();
        vm.prank(SYSTEM);
        vm.expectRevert(SetAsideReactive.UnexpectedLog.selector);
        reactive.react(r);
    }

    function test_each_chain_gets_callbacks_with_its_own_gas_limit() public {
        _pay(baseUsdc, base, 1000 * USDC);
        _pay(ethUsdc, eth, 1000 * USDC);
        assertEq(_system().lastGasLimit(CHAIN), 900_000);
        assertEq(_system().lastGasLimit(SEPOLIA), 3_000_000, "Sepolia prices new storage about 5x higher");
        reactive.setCallbackGas(SEPOLIA, 4_000_000);
        _tick(NOV_12 + 3 hours);
        assertEq(_system().lastGasLimit(SEPOLIA), 4_000_000, "a repriced chain gets a new limit");
        assertEq(_system().lastGasLimit(CHAIN), 900_000, "the other chain keeps its own");
    }

    function test_callback_gas_stays_within_the_networks_bounds_and_only_the_owner_sets_it() public {
        vm.expectRevert(SetAsideReactive.BadCallbackGas.selector);
        reactive.setCallbackGas(SEPOLIA, 99_999);
        vm.expectRevert(SetAsideReactive.BadCallbackGas.selector);
        reactive.setCallbackGas(SEPOLIA, 5_000_001);
        vm.expectRevert(SetAsideReactive.BadCallbackGas.selector);
        reactive.addInbox(1301, makeAddr("unichain inbox"), 50_000);
        vm.expectRevert(SetAsideReactive.NoInbox.selector);
        reactive.setCallbackGas(1301, 900_000);
        vm.prank(makeAddr("stranger"));
        vm.expectRevert(SetAsideReactive.NotOwner.selector);
        reactive.setCallbackGas(SEPOLIA, 900_000);
        reactive.setCallbackGas(SEPOLIA, 100_000);
        reactive.setCallbackGas(SEPOLIA, 5_000_000);
        assertEq(reactive.callbackGas(SEPOLIA), 5_000_000);
    }

    function test_rules_belong_to_a_chain() public view {
        (bool on,,,) = reactive.rules(CHAIN, address(ethUsdc));
        assertFalse(on, "Sepolia's token has no rule on Base");
        (bool onThere, uint16 tax,,) = reactive.rules(SEPOLIA, address(ethUsdc));
        assertTrue(onThere);
        assertEq(tax, 1500);
    }

    function test_each_chain_is_wired_once_and_the_list_is_bounded() public {
        vm.expectRevert(SetAsideReactive.InboxAlreadySet.selector);
        reactive.addInbox(SEPOLIA, makeAddr("another inbox"), 3_000_000);
        vm.expectRevert(SetAsideReactive.ZeroAddress.selector);
        reactive.addInbox(1301, address(0), 900_000);
        vm.expectRevert(SetAsideReactive.NoInbox.selector);
        reactive.setRule(1301, address(ethUsdc), true, 1000, 0, 0);
        reactive.addInbox(1301, makeAddr("unichain inbox"), 900_000);
        reactive.addInbox(1, makeAddr("mainnet inbox"), 900_000);
        vm.expectRevert(SetAsideReactive.TooManyChains.selector);
        reactive.addInbox(10, makeAddr("one too many"), 900_000);
        uint256[] memory list = reactive.chains();
        assertEq(list.length, 4);
        assertEq(list[0], CHAIN);
        assertEq(list[1], SEPOLIA);
        assertEq(reactive.inboxOf(SEPOLIA), address(eth));
    }

    function test_a_tick_with_four_chains_stays_far_under_the_reactive_gas_cap() public {
        for (uint256 c = 1; c <= 2; ++c) {
            Inbox extra = new Inbox(IPayable(payable(proxy)), address(reactive), taxTo, spendTo, savingsTo);
            TestUSDC token = new TestUSDC();
            uint256 chainId_ = 1000 + c;
            chainOf[address(extra)] = chainId_;
            chainOf[address(extra.reserve())] = chainId_;
            chainOf[address(token)] = chainId_;
            reactive.addInbox(chainId_, address(extra), 900_000);
            reactive.setRule(chainId_, address(token), true, 2750, 2000, 10 * USDC);
        }
        _pay(baseUsdc, base, 1000 * USDC);
        _pay(ethUsdc, eth, 1000 * USDC);
        // the busiest tick: every chain's month to close and both reserves due at once. The test system stub keeps each
        // callback in storage, which the network does not, so the contract's own gas is measured with a stub that only
        // counts them. On Lasna a callback request cost about 30k gas (a tick with one: 0.01527 lREACT, without: 0.01226).
        vm.etch(SYSTEM, address(new CountingSystem()).code);
        vm.warp(DEC_20 + 1 hours);
        IReactive.LogRecord memory r;
        r.chainId = block.chainid;
        r.contractAddress = reactive.CRON_SOURCE();
        r.topic0 = reactive.CRON10000_TOPIC();
        uint256 counted = CountingSystem(payable(SYSTEM)).callbacks(); // the etched code reads the old stub's slot 0
        vm.prank(SYSTEM);
        uint256 before = gasleft();
        reactive.react(r);
        uint256 used = before - gasleft();
        uint256 callbacks = CountingSystem(payable(SYSTEM)).callbacks() - counted;
        assertEq(callbacks, 4 + 2 + 4, "a close and a reconcile per chain, a release per reserve");
        assertLt(used + callbacks * 30_000, 600_000, "with the network's cost per callback, two thirds of the 900k cap");
    }
}

/// @notice A system stub that only counts callback requests, to measure a reactive transaction's own gas.
contract CountingSystem {
    uint256 public callbacks;

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 calldata) external {
        ++callbacks;
    }

    function debt(address) external pure returns (uint256) {
        return 0;
    }
}
