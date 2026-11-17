// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";
import { Calendar } from "./Calendar.sol";
import { Reserve } from "./Reserve.sol";

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address who) external view returns (uint256);
}

/// @title Inbox
/// @notice The address income is paid to (prizes, invoices, any token or ETH). The reactive contract on Reactive Lasna
///         sees each payment land and calls back `split`: the tax share goes into the Reserve, locked until the
///         month's tax is due; the savings share goes to the savings address; the rest goes to the spending address.
///         Every split is booked in the month it landed in, so the month's statement is on-chain for the accountant.
///         Problems are reported as events instead of reverting, so the reactive contract always learns the outcome.
contract Inbox is AbstractCallback {
    struct Totals { // two storage slots, not four: a first split of the month writes them all
        uint128 income;
        uint128 tax;
        uint128 saved;
        uint128 spent;
    }

    uint8 public constant SKIP_DUPLICATE = 1;
    uint8 public constant SKIP_BAD_RULE = 2;
    uint8 public constant SKIP_NOT_RECEIVED = 3;
    uint8 public constant SKIP_TRANSFER_FAILED = 4;

    event ReceivedEth(address indexed from, uint256 amount);
    event SetAside(
        bytes32 indexed incomeId,
        address indexed token,
        uint256 indexed month,
        address payer,
        uint256 amount,
        uint256 tax,
        uint256 saved,
        uint256 spent
    );
    event SplitSkipped(bytes32 indexed incomeId, address indexed token, uint8 reason);
    event StatementLine(uint256 indexed month, address indexed token, uint256 income, uint256 tax, uint256 saved, uint256 spent);
    event MonthClosed(uint256 indexed month, uint256 tokens);
    event MonthReleased(uint256 indexed month, uint256 tokens);
    event ReleaseRefused(uint256 indexed month, uint256 dueAt);

    error NotOwner();
    error NotSelf();
    error ZeroAddress();

    address public immutable owner;
    Reserve public immutable reserve;
    address public spendTo;
    address public savingsTo;

    mapping(bytes32 incomeId => bool) public done;
    mapping(uint256 month => mapping(address token => Totals)) public totals;
    mapping(uint256 month => address[]) private _tokens;
    mapping(uint256 month => bool) public closed;
    mapping(address token => uint256) public seen; // the token balance at the last reconcile, one clock tick ago

    constructor(IPayable proxy_, address reactive_, address taxTo_, address spendTo_, address savingsTo_)
        payable
        AbstractCallback(proxy_, reactive_)
    {
        if (spendTo_ == address(0) || savingsTo_ == address(0)) revert ZeroAddress();
        owner = msg.sender;
        reserve = _newReserve(taxTo_);
        spendTo = spendTo_;
        savingsTo = savingsTo_;
    }

    /// @dev The month a split is booked in: yyyymm on the civil calendar (a demo calendar overrides it).
    function _monthOf(uint256 timestamp) internal pure virtual returns (uint256) {
        return Calendar.monthOf(timestamp);
    }

    /// @dev The Reserve that holds this Inbox's tax (a demo calendar brings its own).
    function _newReserve(address taxTo_) internal virtual returns (Reserve) {
        return new Reserve(taxTo_);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    /// @notice A plain ETH payment is income. Gas money for callbacks comes in through `fund`.
    receive() external payable override {
        emit ReceivedEth(msg.sender, msg.value);
    }

    function fund() external payable {}

    function tokensOf(uint256 month) external view returns (address[] memory) {
        return _tokens[month];
    }

    // ------------------------------------------------------------------ callbacks from the reactive contract

    function split(
        address reactive_,
        address token,
        address payer,
        uint256 amount,
        uint16 taxBps,
        uint16 saveBps,
        bytes32 incomeId
    ) external onlyServiceProvider onlyCallbackSender(reactive_) {
        uint8 skip = done[incomeId] ? SKIP_DUPLICATE
            : uint256(taxBps) + saveBps > 10_000 ? SKIP_BAD_RULE
            : _available(token) < amount ? SKIP_NOT_RECEIVED
            : 0;
        if (skip == 0) {
            try this.execute(token, amount, taxBps, saveBps) returns (uint256 month, uint256 tax, uint256 saved, uint256 spent) {
                done[incomeId] = true;
                emit SetAside(incomeId, token, month, payer, amount, tax, saved, spent);
                return;
            } catch {
                skip = SKIP_TRANSFER_FAILED; // nothing moved: the payment stays here, and the owner can sweep it
            }
        }
        emit SplitSkipped(incomeId, token, skip);
    }

    /// @dev The transfers of one split, all or nothing; external so `split` can catch a failure.
    function execute(address token, uint256 amount, uint16 taxBps, uint16 saveBps)
        external
        returns (uint256 month, uint256 tax, uint256 saved, uint256 spent)
    {
        if (msg.sender != address(this)) revert NotSelf();
        month = _monthOf(block.timestamp);
        tax = amount * taxBps / 10_000;
        saved = amount * saveBps / 10_000;
        spent = amount - tax - saved;
        if (tax > 0) {
            if (token == address(0)) {
                reserve.hold{ value: tax }(month, token, tax);
            } else {
                _send(token, address(reserve), tax);
                reserve.hold(month, token, tax);
            }
        }
        _send(token, savingsTo, saved);
        _send(token, spendTo, spent);
        Totals storage t = totals[month][token];
        if (t.income == 0) _tokens[month].push(token);
        t.income += uint128(amount);
        t.tax += uint128(tax);
        t.saved += uint128(saved);
        t.spent += uint128(spent);
    }

    /// @notice On every clock tick: splits the token balance that was already here at the previous tick. A split
    ///         payment never stays in the Inbox, so such a balance is a payment the reactive contract did not see
    ///         (it was paused for lack of lREACT, or its split callback was lost). Only money older than one tick is
    ///         taken, so a fresh payment whose split is on its way is never split twice. Booked like any split, with
    ///         no payer (the Inbox cannot tell who paid it) and an id made from the token and the block.
    function reconcile(
        address reactive_,
        address[] calldata tokens,
        uint16[] calldata taxBps,
        uint16[] calldata saveBps,
        uint256[] calldata minAmount
    ) external onlyServiceProvider onlyCallbackSender(reactive_) {
        for (uint256 i; i < tokens.length; ++i) {
            address token = tokens[i];
            if (token == address(0)) continue; // the ETH balance is also gas money: ETH is never reconciled
            uint256 balance = IERC20(token).balanceOf(address(this));
            uint256 stale = balance < seen[token] ? balance : seen[token];
            if (stale > 0 && stale >= minAmount[i] && uint256(taxBps[i]) + saveBps[i] <= 10_000) {
                bytes32 id = keccak256(abi.encode("reconcile", token, block.number));
                try this.execute(token, stale, taxBps[i], saveBps[i]) returns (uint256 month, uint256 tax, uint256 saved, uint256 spent) {
                    done[id] = true;
                    balance -= stale;
                    emit SetAside(id, token, month, address(0), stale, tax, saved, spent);
                } catch {
                    emit SplitSkipped(id, token, SKIP_TRANSFER_FAILED);
                }
            }
            seen[token] = balance;
        }
    }

    /// @notice Puts the month's statement on-chain once (one line per token); confirms every time it is asked.
    function closeMonth(address reactive_, uint256 month) external onlyServiceProvider onlyCallbackSender(reactive_) {
        address[] storage tokens = _tokens[month];
        if (!closed[month]) {
            closed[month] = true;
            for (uint256 i; i < tokens.length; ++i) {
                Totals storage t = totals[month][tokens[i]];
                emit StatementLine(month, tokens[i], t.income, t.tax, t.saved, t.spent);
            }
        }
        emit MonthClosed(month, tokens.length);
    }

    /// @notice Sends the month's reserve to the tax address when it is due by this chain's clock; early asks are
    ///         refused and reported (the Reserve would refuse them too).
    function release(address reactive_, uint256 month) external onlyServiceProvider onlyCallbackSender(reactive_) {
        uint256 due = reserve.dueAt(month);
        if (block.timestamp < due) {
            emit ReleaseRefused(month, due);
            return;
        }
        emit MonthReleased(month, reserve.release(month));
    }

    // ------------------------------------------------------------------ owner

    function setRoutes(address spendTo_, address savingsTo_) external onlyOwner {
        if (spendTo_ == address(0) || savingsTo_ == address(0)) revert ZeroAddress();
        if (spendTo_ == address(this) || savingsTo_ == address(this)) revert ZeroAddress(); // a split would loop
        spendTo = spendTo_;
        savingsTo = savingsTo_;
    }

    /// @notice Moves a payment that could not be split. The Reserve's locked money is out of reach from here.
    function sweep(address token, uint256 amount, address to) external onlyOwner {
        _send(token, to, amount);
    }

    function withdraw(uint256 amount) external onlyOwner {
        _pay(payable(owner), amount);
    }

    /// @notice Pays any debt to the callback proxy from this contract's balance; anyone may call it.
    function coverDebt() external {
        _coverDebt();
    }

    function _available(address token) private view returns (uint256) {
        return token == address(0) ? address(this).balance : IERC20(token).balanceOf(address(this));
    }

    function _send(address token, address to, uint256 amount) private {
        if (amount == 0) return;
        bool ok;
        if (token == address(0)) {
            (ok,) = to.call{ value: amount }("");
        } else {
            bytes memory ret;
            (ok, ret) = token.call(abi.encodeCall(IERC20.transfer, (to, amount)));
            ok = ok && (ret.length == 0 || abi.decode(ret, (bool)));
        }
        if (!ok) revert TransferFailed();
    }
}
