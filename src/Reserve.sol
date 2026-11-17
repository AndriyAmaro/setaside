// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Calendar } from "./Calendar.sol";

interface IERC20Min {
    function transfer(address to, uint256 amount) external returns (bool);
}

/// @title Reserve
/// @notice Holds the tax set aside from each month's income, locked until that month's tax is due. It has no owner
///         and one rule: nothing leaves before the due date, and when it leaves it goes to the tax address fixed at
///         deployment. Because of that, releasing a due month is open to anyone (the reactive contract does it on
///         time; anyone can do it if the network ever stops). It holds no gas money, so fees can never eat into it.
contract Reserve {
    /// @notice A month's tax (Brazilian carne-leao) is due by the last business day of the next month; the reserve
    ///         opens on the 20th, which leaves days to pay.
    uint256 public constant DUE_DAY = 20;

    event Held(uint256 indexed month, address indexed token, uint256 amount);
    event Released(uint256 indexed month, address indexed token, uint256 amount, address to);

    error NotInbox();
    error NotDue(uint256 dueAt);
    error ZeroAddress();
    error TransferFailed();

    address public immutable inbox;
    address public immutable taxTo;

    mapping(uint256 month => mapping(address token => uint256 amount)) public held;
    mapping(uint256 month => address[]) private _tokens;

    constructor(address taxTo_) {
        if (taxTo_ == address(0)) revert ZeroAddress();
        inbox = msg.sender;
        taxTo = taxTo_;
    }

    /// @notice When `month`'s tax may leave: 00:00 UTC on the 20th of the next month (a demo calendar overrides it).
    function dueAt(uint256 month) public pure virtual returns (uint256) {
        return Calendar.at(Calendar.next(month), DUE_DAY);
    }

    function tokensOf(uint256 month) external view returns (address[] memory) {
        return _tokens[month];
    }

    /// @notice Books `amount` of `token` (address(0) for ETH, sent along) that the inbox has just moved here.
    function hold(uint256 month, address token, uint256 amount) external payable {
        if (msg.sender != inbox) revert NotInbox();
        if (held[month][token] == 0) _tokens[month].push(token);
        held[month][token] += amount;
        emit Held(month, token, amount);
    }

    /// @notice Sends everything held for `month` to the tax address, once the month is due. Returns the token count.
    function release(uint256 month) external returns (uint256 count) {
        uint256 due = dueAt(month);
        if (block.timestamp < due) revert NotDue(due);
        address[] storage tokens = _tokens[month];
        for (uint256 i; i < tokens.length; ++i) {
            address token = tokens[i];
            uint256 amount = held[month][token];
            if (amount == 0) continue;
            held[month][token] = 0;
            _send(token, amount);
            emit Released(month, token, amount, taxTo);
            ++count;
        }
    }

    function _send(address token, uint256 amount) private {
        bool ok;
        if (token == address(0)) {
            (ok,) = taxTo.call{ value: amount }("");
        } else {
            bytes memory ret;
            (ok, ret) = token.call(abi.encodeCall(IERC20Min.transfer, (taxTo, amount)));
            ok = ok && (ret.length == 0 || abi.decode(ret, (bool)));
        }
        if (!ok) revert TransferFailed();
    }
}
