// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";
import { Calendar } from "./Calendar.sol";

/// @title SetAsideReactive
/// @notice Lives on Reactive Lasna and holds the owner's rules. Three kinds of events drive it, with no server:
///         - a payment landing in the Inbox (an ERC-20 Transfer to it, or the Inbox's ReceivedEth): split it by the
///           token's rule, ignoring dust;
///         - the network's own clock (Cron10000, about every 2.8 hours): on a new month, close the last month's
///           statement; once a month's tax is due, release its reserve to the tax address;
///         - the Inbox's own events, which confirm each split, statement and release.
contract SetAsideReactive is AbstractReactive {
    struct Rule {
        bool on;
        uint16 taxBps; // share locked in the Reserve until the tax is due
        uint16 saveBps; // share sent to savings
        uint256 minAmount; // smaller payments are dust and are not split (each split costs a callback)
    }

    // What happened to an input, emitted on Lasna next to the reactive transaction that decided it.
    uint8 public constant SPLIT_REQUESTED = 1;
    uint8 public constant SKIP_NO_RULE = 2;
    uint8 public constant SKIP_DUST = 3;
    uint8 public constant CLOSE_REQUESTED = 4;
    uint8 public constant RELEASE_REQUESTED = 5;
    uint8 public constant HELD = 6;
    uint8 public constant CLOSED = 7;
    uint8 public constant RELEASED = 8;
    uint8 public constant RELEASE_REFUSED = 9;
    uint8 public constant RECONCILE_REQUESTED = 10;

    event Decided(bytes32 indexed id, uint8 indexed what, uint256 detail);
    event Tick(uint256 indexed month, uint256 pendingMonths);
    event RuleSet(address indexed token, bool on, uint16 taxBps, uint16 saveBps, uint256 minAmount);

    error NotOwner();
    error InboxAlreadySet();
    error NoInbox();
    error BadRule();
    error UnexpectedLog();
    error ZeroAddress();

    uint256 public constant TRANSFER_TOPIC = uint256(keccak256("Transfer(address,address,uint256)"));
    uint256 public constant RECEIVED_ETH_TOPIC = uint256(keccak256("ReceivedEth(address,uint256)"));
    uint256 public constant SET_ASIDE_TOPIC =
        uint256(keccak256("SetAside(bytes32,address,uint256,address,uint256,uint256,uint256,uint256)"));
    uint256 public constant MONTH_CLOSED_TOPIC = uint256(keccak256("MonthClosed(uint256,uint256)"));
    uint256 public constant MONTH_RELEASED_TOPIC = uint256(keccak256("MonthReleased(uint256,uint256)"));
    uint256 public constant RELEASE_REFUSED_TOPIC = uint256(keccak256("ReleaseRefused(uint256,uint256)"));

    /// @notice The network's clock: the legacy system contract emits Cron events at fixed block intervals.
    address public constant CRON_SOURCE = 0x0000000000000000000000000000000000fffFfF;
    uint256 public constant CRON10000_TOPIC = 0xd214e1d84db704ed42d37f538ea9bf71e44ba28bc1cc088b2f5deca654677a56;
    uint256 public constant DUE_DAY = 20; // as in the Reserve, which enforces it on its own chain's clock

    /// @dev The callback proxy keeps part of the limit for itself: of 500k, a split received about 318k on Base
    ///      Sepolia and ran out after its transfers. 900k leaves a wide margin; fees follow the gas used, not the limit.
    uint64 public constant CALLBACK_GAS = 900_000;

    address public immutable owner;
    uint256 public immutable chainId;
    address public inbox;

    mapping(address token => Rule) public rules;
    mapping(address token => bool) private _watched;
    address[] private _tokens; // ERC-20 tokens with a rule, in the order their rules were first set
    uint256 public lastClosed; // the last month whose statement the Inbox confirmed
    uint256[] private _pending; // months with a reserve not yet released

    constructor(uint256 chainId_) payable {
        owner = msg.sender;
        chainId = chainId_;
        lastClosed = Calendar.previous(Calendar.monthOf(block.timestamp));
        SYSTEM.subscribe(block.chainid, CRON_SOURCE, CRON10000_TOPIC, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    /// @notice The Inbox needs this contract's address, so it is deployed after and wired in once.
    function setInbox(address inbox_) external onlyOwner {
        if (inbox != address(0) || inbox_ == address(0)) revert InboxAlreadySet();
        inbox = inbox_;
        uint256[5] memory topics =
            [RECEIVED_ETH_TOPIC, SET_ASIDE_TOPIC, MONTH_CLOSED_TOPIC, MONTH_RELEASED_TOPIC, RELEASE_REFUSED_TOPIC];
        for (uint256 i; i < topics.length; ++i) {
            SYSTEM.subscribe(chainId, inbox_, topics[i], REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        }
    }

    /// @notice How to split payments in `token` (address(0) for ETH). The first rule for a token subscribes to its
    ///         transfers into the Inbox; turning a rule off leaves its payments untouched in the Inbox.
    function setRule(address token, bool on, uint16 taxBps, uint16 saveBps, uint256 minAmount) external onlyOwner {
        if (inbox == address(0)) revert NoInbox();
        if (uint256(taxBps) + saveBps > 10_000) revert BadRule();
        rules[token] = Rule(on, taxBps, saveBps, minAmount);
        if (token != address(0) && !_watched[token]) {
            _watched[token] = true;
            _tokens.push(token);
            SYSTEM.subscribe(chainId, token, TRANSFER_TOPIC, REACTIVE_IGNORE, uint256(uint160(inbox)), REACTIVE_IGNORE);
        }
        emit RuleSet(token, on, taxBps, saveBps, minAmount);
    }

    function pendingMonths() external view returns (uint256[] memory) {
        return _pending;
    }

    function dueAt(uint256 month) public pure returns (uint256) {
        return Calendar.at(Calendar.next(month), DUE_DAY);
    }

    function react(LogRecord calldata log_) external onlySystem {
        if (log_.chainId == block.chainid && log_.contractAddress == CRON_SOURCE && log_.topic0 == CRON10000_TOPIC) {
            _onTick();
            return;
        }
        if (log_.chainId != chainId || inbox == address(0)) revert UnexpectedLog();
        if (log_.topic0 == TRANSFER_TOPIC && address(uint160(log_.topic2)) == inbox && log_.data.length == 32) {
            _onIncome(log_, log_.contractAddress, address(uint160(log_.topic1)), abi.decode(log_.data, (uint256)));
        } else if (log_.contractAddress == inbox) {
            _onInbox(log_);
        } else {
            revert UnexpectedLog();
        }
    }

    function _onIncome(LogRecord calldata log_, address token, address payer, uint256 amount) internal {
        bytes32 id = keccak256(abi.encode(log_.chainId, log_.txHash, log_.logIndex));
        Rule memory rule = rules[token];
        if (!rule.on) {
            emit Decided(id, SKIP_NO_RULE, amount);
            return;
        }
        if (amount < rule.minAmount) {
            emit Decided(id, SKIP_DUST, amount);
            return;
        }
        _callback(abi.encodeWithSignature(
            "split(address,address,address,uint256,uint16,uint16,bytes32)",
            address(0), token, payer, amount, rule.taxBps, rule.saveBps, id
        ));
        emit Decided(id, SPLIT_REQUESTED, amount);
    }

    function _onInbox(LogRecord calldata log_) internal {
        uint256 t = log_.topic0;
        if (t == RECEIVED_ETH_TOPIC) {
            _onIncome(log_, address(0), address(uint160(log_.topic1)), abi.decode(log_.data, (uint256)));
        } else if (t == SET_ASIDE_TOPIC) {
            uint256 month = log_.topic3;
            if (!_isPending(month)) _pending.push(month);
            emit Decided(bytes32(log_.topic1), HELD, month);
        } else if (t == MONTH_CLOSED_TOPIC) {
            if (log_.topic1 > lastClosed) lastClosed = log_.topic1;
            emit Decided(bytes32(log_.topic1), CLOSED, log_.topic1);
        } else if (t == MONTH_RELEASED_TOPIC) {
            _drop(log_.topic1);
            emit Decided(bytes32(log_.topic1), RELEASED, log_.topic1);
        } else if (t == RELEASE_REFUSED_TOPIC) {
            emit Decided(bytes32(log_.topic1), RELEASE_REFUSED, log_.topic1); // stays pending: asked again next tick
        } else {
            revert UnexpectedLog();
        }
    }

    /// @dev Asks again on every tick until the Inbox confirms, so a lost callback costs one tick, never a month.
    function _onTick() internal {
        uint256 current = Calendar.monthOf(block.timestamp);
        uint256 last = Calendar.previous(current);
        if (inbox != address(0) && lastClosed < last) {
            _callback(abi.encodeWithSignature("closeMonth(address,uint256)", address(0), last));
            emit Decided(bytes32(last), CLOSE_REQUESTED, last);
        }
        for (uint256 i; i < _pending.length; ++i) {
            uint256 month = _pending[i];
            if (block.timestamp < dueAt(month)) continue;
            _callback(abi.encodeWithSignature("release(address,uint256)", address(0), month));
            emit Decided(bytes32(month), RELEASE_REQUESTED, month);
        }
        _reconcile();
        emit Tick(current, _pending.length);
    }

    /// @dev One callback per tick for every token with a rule on: the Inbox splits what has sat there since the
    ///      last tick, so a payment that landed while this contract was paused is split one or two ticks later.
    function _reconcile() internal {
        uint256 n;
        for (uint256 i; i < _tokens.length; ++i) if (rules[_tokens[i]].on) ++n;
        if (n == 0 || inbox == address(0)) return;
        address[] memory tokens = new address[](n);
        uint16[] memory taxBps = new uint16[](n);
        uint16[] memory saveBps = new uint16[](n);
        uint256[] memory minAmount = new uint256[](n);
        uint256 j;
        for (uint256 i; i < _tokens.length; ++i) {
            Rule memory rule = rules[_tokens[i]];
            if (!rule.on) continue;
            (tokens[j], taxBps[j], saveBps[j], minAmount[j]) = (_tokens[i], rule.taxBps, rule.saveBps, rule.minAmount);
            ++j;
        }
        _callback(abi.encodeWithSignature(
            "reconcile(address,address[],uint16[],uint16[],uint256[])", address(0), tokens, taxBps, saveBps, minAmount
        ));
        emit Decided(bytes32(0), RECONCILE_REQUESTED, n);
    }

    function _isPending(uint256 month) internal view returns (bool) {
        for (uint256 i; i < _pending.length; ++i) if (_pending[i] == month) return true;
        return false;
    }

    function _drop(uint256 month) internal {
        for (uint256 i; i < _pending.length; ++i) {
            if (_pending[i] == month) {
                _pending[i] = _pending[_pending.length - 1];
                _pending.pop();
                return;
            }
        }
    }

    function _callback(bytes memory payload) internal {
        SYSTEM.requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0({
            chainId: chainId,
            recipient: inbox,
            gasLimit: CALLBACK_GAS,
            payload: payload
        }));
    }

    /// @notice Pays any debt to the system contract from this contract's balance; anyone may call it.
    function coverDebt() external {
        _coverDebt();
    }

    /// @notice Returns unspent lREACT to the owner.
    function withdraw(uint256 amount) external onlyOwner {
        _pay(payable(owner), amount);
    }
}
