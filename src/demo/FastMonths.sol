// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { Inbox } from "../Inbox.sol";
import { Reserve } from "../Reserve.sol";
import { SetAsideReactive } from "../SetAsideReactive.sol";

/// @title FastMonths
/// @notice The demo calendar: a month lasts 4 hours, so the whole cycle a real month takes 50 days to show (split,
///         month close with its statement, tax release on the "20th" of the next month) happens on-chain within a
///         day. A month is a counter (timestamp / 4 h), not yyyymm, and its tax is due 19/30 of a month after the next
///         one starts, the place of the 20th in a 30-day month. Everything else is the production code: these three
///         contracts override only the calendar. 4 hours is longer than the clock's ~3-hour tick, so every month gets
///         a tick of its own.
library FastMonths {
    uint256 internal constant PERIOD = 4 hours;
    uint256 internal constant DUE_OFFSET = PERIOD * 19 / 30; // the 20th's place in a 30-day month: 2 h 32 min

    function monthOf(uint256 timestamp) internal pure returns (uint256) {
        return timestamp / PERIOD;
    }

    function dueAt(uint256 month) internal pure returns (uint256) {
        return (month + 1) * PERIOD + DUE_OFFSET;
    }
}

contract FastReserve is Reserve {
    constructor(address taxTo_) Reserve(taxTo_) { }

    function dueAt(uint256 month) public pure override returns (uint256) {
        return FastMonths.dueAt(month);
    }
}

contract FastInbox is Inbox {
    constructor(IPayable proxy_, address reactive_, address taxTo_, address spendTo_, address savingsTo_)
        payable
        Inbox(proxy_, reactive_, taxTo_, spendTo_, savingsTo_)
    { }

    function _monthOf(uint256 timestamp) internal pure override returns (uint256) {
        return FastMonths.monthOf(timestamp);
    }

    function _newReserve(address taxTo_) internal override returns (Reserve) {
        return new FastReserve(taxTo_);
    }
}

contract FastSetAsideReactive is SetAsideReactive {
    constructor() payable { }

    function dueAt(uint256 month) public pure override returns (uint256) {
        return FastMonths.dueAt(month);
    }

    function _monthOf(uint256 timestamp) internal pure override returns (uint256) {
        return FastMonths.monthOf(timestamp);
    }

    function _previous(uint256 month) internal pure override returns (uint256) {
        return month - 1;
    }
}
