// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";
import { Calendar } from "./Calendar.sol";

/// @title SetAsideReactive
/// @notice Lives on Reactive Lasna and holds the owner's rules for one Inbox on each chain income is paid on (a prize
///         lands on whichever chain the organizer pays from). Three kinds of events drive it, with no server:
///         - a payment landing in an Inbox (an ERC-20 Transfer to it, or the Inbox's ReceivedEth): split it by that
///           chain's rule for the token, ignoring dust, with a callback to that chain;
///         - the network's own clock (Cron10000, about every 3 hours): on a new month, close the last month's
///           statement on every chain; once a month's tax is due, release its reserve to the tax address;
///         - each Inbox's own events, which confirm its splits, statements and releases.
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

    /// @notice One Inbox on one chain. Its months are its own: income is booked, closed and released on the chain
    ///         it landed on, so each chain's statement and reserve stand alone.
    struct Desk {
        address inbox;
        uint64 callbackGas; // the gas limit of every callback to this chain
        uint256 lastClosed; // the last month whose statement this Inbox confirmed
        address[] tokens; // ERC-20 tokens with a rule here, in the order their rules were first set
        uint256[] pending; // months with a reserve here not yet released
    }

    event Decided(uint256 indexed chainId, bytes32 indexed id, uint8 indexed what, uint256 detail);
    event Tick(uint256 indexed month, uint256 pendingMonths);
    event InboxAdded(uint256 indexed chainId, address inbox, uint64 callbackGas);
    event CallbackGasSet(uint256 indexed chainId, uint64 callbackGas);
    event RuleSet(uint256 indexed chainId, address indexed token, bool on, uint16 taxBps, uint16 saveBps, uint256 minAmount);

    error NotOwner();
    error InboxAlreadySet();
    error NoInbox();
    error BadRule();
    error UnexpectedLog();
    error ZeroAddress();
    error TooManyChains();
    error BadCallbackGas();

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

    /// @dev A callback's gas limit is set per chain, because chains price state differently: on Base Sepolia a split
    ///      uses about 200k and 900k leaves a wide margin (the callback proxy keeps part of the limit: of 500k, a split
    ///      received about 318k and ran out after its transfers); on Ethereum Sepolia, which prices new storage at
    ///      about 117k gas a slot, a month's first split used 1.28M. Fees follow the gas used, not the limit.
    uint64 public constant MIN_CALLBACK_GAS = 100_000; // the network's minimum
    uint64 public constant MAX_CALLBACK_GAS = 5_000_000;

    /// @dev Every tick sends each chain at least one callback; a bound keeps a tick far under the 900k reactive gas cap.
    uint256 public constant MAX_CHAINS = 4;

    address public immutable owner;
    uint256[] private _chains; // chain ids with an Inbox, in the order they were added
    mapping(uint256 chainId => Desk) private _desks;
    mapping(uint256 chainId => mapping(address token => Rule)) public rules;
    mapping(uint256 chainId => mapping(address token => bool)) private _watched;

    constructor() payable {
        owner = msg.sender;
        SYSTEM.subscribe(block.chainid, CRON_SOURCE, CRON10000_TOPIC, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    /// @notice Wires in the Inbox of one chain, once, with the gas limit of its callbacks. An Inbox needs this
    ///         contract's address, so it is deployed after; its first month to close is the one before it was added.
    function addInbox(uint256 chainId_, address inbox_, uint64 callbackGas_) external onlyOwner {
        if (inbox_ == address(0)) revert ZeroAddress();
        Desk storage desk = _desks[chainId_];
        if (desk.inbox != address(0)) revert InboxAlreadySet();
        if (_chains.length == MAX_CHAINS) revert TooManyChains();
        _checkGas(callbackGas_);
        desk.inbox = inbox_;
        desk.callbackGas = callbackGas_;
        desk.lastClosed = _previous(_monthOf(block.timestamp));
        _chains.push(chainId_);
        uint256[5] memory topics =
            [RECEIVED_ETH_TOPIC, SET_ASIDE_TOPIC, MONTH_CLOSED_TOPIC, MONTH_RELEASED_TOPIC, RELEASE_REFUSED_TOPIC];
        for (uint256 i; i < topics.length; ++i) {
            SYSTEM.subscribe(chainId_, inbox_, topics[i], REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        }
        emit InboxAdded(chainId_, inbox_, callbackGas_);
    }

    /// @notice A new gas limit for one chain's callbacks, for when that chain reprices its gas.
    function setCallbackGas(uint256 chainId_, uint64 callbackGas_) external onlyOwner {
        Desk storage desk = _desks[chainId_];
        if (desk.inbox == address(0)) revert NoInbox();
        _checkGas(callbackGas_);
        desk.callbackGas = callbackGas_;
        emit CallbackGasSet(chainId_, callbackGas_);
    }

    function _checkGas(uint64 gas) internal pure {
        if (gas < MIN_CALLBACK_GAS || gas > MAX_CALLBACK_GAS) revert BadCallbackGas();
    }

    /// @notice How to split payments in `token` (address(0) for ETH) on one chain; a token address means nothing on
    ///         another chain. The first rule for a token subscribes to its transfers into that chain's Inbox; turning a
    ///         rule off leaves its payments untouched in the Inbox.
    function setRule(uint256 chainId_, address token, bool on, uint16 taxBps, uint16 saveBps, uint256 minAmount)
        external
        onlyOwner
    {
        Desk storage desk = _desks[chainId_];
        if (desk.inbox == address(0)) revert NoInbox();
        if (uint256(taxBps) + saveBps > 10_000) revert BadRule();
        rules[chainId_][token] = Rule(on, taxBps, saveBps, minAmount);
        if (token != address(0) && !_watched[chainId_][token]) {
            _watched[chainId_][token] = true;
            desk.tokens.push(token);
            SYSTEM.subscribe(chainId_, token, TRANSFER_TOPIC, REACTIVE_IGNORE, uint256(uint160(desk.inbox)), REACTIVE_IGNORE);
        }
        emit RuleSet(chainId_, token, on, taxBps, saveBps, minAmount);
    }

    function chains() external view returns (uint256[] memory) {
        return _chains;
    }

    function inboxOf(uint256 chainId_) external view returns (address) {
        return _desks[chainId_].inbox;
    }

    function callbackGas(uint256 chainId_) external view returns (uint64) {
        return _desks[chainId_].callbackGas;
    }

    function lastClosed(uint256 chainId_) external view returns (uint256) {
        return _desks[chainId_].lastClosed;
    }

    function pendingMonths(uint256 chainId_) external view returns (uint256[] memory) {
        return _desks[chainId_].pending;
    }

    function dueAt(uint256 month) public pure virtual returns (uint256) {
        return Calendar.at(Calendar.next(month), DUE_DAY);
    }

    /// @dev Months on the civil calendar, as yyyymm; a demo calendar overrides these two and `dueAt`.
    function _monthOf(uint256 timestamp) internal pure virtual returns (uint256) {
        return Calendar.monthOf(timestamp);
    }

    function _previous(uint256 month) internal pure virtual returns (uint256) {
        return Calendar.previous(month);
    }

    function react(LogRecord calldata log_) external onlySystem {
        if (log_.chainId == block.chainid && log_.contractAddress == CRON_SOURCE && log_.topic0 == CRON10000_TOPIC) {
            _onTick();
            return;
        }
        Desk storage desk = _desks[log_.chainId];
        address inbox = desk.inbox;
        if (inbox == address(0)) revert UnexpectedLog();
        if (log_.topic0 == TRANSFER_TOPIC && address(uint160(log_.topic2)) == inbox && log_.data.length == 32) {
            _onIncome(log_, log_.contractAddress, address(uint160(log_.topic1)), abi.decode(log_.data, (uint256)));
        } else if (log_.contractAddress == inbox) {
            _onInbox(log_, desk);
        } else {
            revert UnexpectedLog();
        }
    }

    function _onIncome(LogRecord calldata log_, address token, address payer, uint256 amount) internal {
        uint256 chainId_ = log_.chainId;
        bytes32 id = keccak256(abi.encode(chainId_, log_.txHash, log_.logIndex));
        Rule memory rule = rules[chainId_][token];
        if (!rule.on) {
            emit Decided(chainId_, id, SKIP_NO_RULE, amount);
            return;
        }
        if (amount < rule.minAmount) {
            emit Decided(chainId_, id, SKIP_DUST, amount);
            return;
        }
        _callback(chainId_, abi.encodeWithSignature(
            "split(address,address,address,uint256,uint16,uint16,bytes32)",
            address(0), token, payer, amount, rule.taxBps, rule.saveBps, id
        ));
        emit Decided(chainId_, id, SPLIT_REQUESTED, amount);
    }

    function _onInbox(LogRecord calldata log_, Desk storage desk) internal {
        uint256 t = log_.topic0;
        uint256 chainId_ = log_.chainId;
        if (t == RECEIVED_ETH_TOPIC) {
            _onIncome(log_, address(0), address(uint160(log_.topic1)), abi.decode(log_.data, (uint256)));
        } else if (t == SET_ASIDE_TOPIC) {
            uint256 month = log_.topic3;
            if (!_isPending(desk, month)) desk.pending.push(month);
            emit Decided(chainId_, bytes32(log_.topic1), HELD, month);
        } else if (t == MONTH_CLOSED_TOPIC) {
            if (log_.topic1 > desk.lastClosed) desk.lastClosed = log_.topic1;
            emit Decided(chainId_, bytes32(log_.topic1), CLOSED, log_.topic1);
        } else if (t == MONTH_RELEASED_TOPIC) {
            _drop(desk, log_.topic1);
            emit Decided(chainId_, bytes32(log_.topic1), RELEASED, log_.topic1);
        } else if (t == RELEASE_REFUSED_TOPIC) {
            emit Decided(chainId_, bytes32(log_.topic1), RELEASE_REFUSED, log_.topic1); // stays pending: asked again next tick
        } else {
            revert UnexpectedLog();
        }
    }

    /// @dev Asks again on every tick until the Inbox confirms, so a lost callback costs one tick, never a month.
    function _onTick() internal {
        uint256 current = _monthOf(block.timestamp);
        uint256 last = _previous(current);
        uint256 pending;
        for (uint256 c; c < _chains.length; ++c) {
            uint256 chainId_ = _chains[c];
            Desk storage desk = _desks[chainId_];
            if (desk.lastClosed < last) {
                _callback(chainId_, abi.encodeWithSignature("closeMonth(address,uint256)", address(0), last));
                emit Decided(chainId_, bytes32(last), CLOSE_REQUESTED, last);
            }
            for (uint256 i; i < desk.pending.length; ++i) {
                uint256 month = desk.pending[i];
                if (block.timestamp < dueAt(month)) continue;
                _callback(chainId_, abi.encodeWithSignature("release(address,uint256)", address(0), month));
                emit Decided(chainId_, bytes32(month), RELEASE_REQUESTED, month);
            }
            _reconcile(chainId_, desk);
            pending += desk.pending.length;
        }
        emit Tick(current, pending);
    }

    /// @dev One callback per tick and chain for the tokens with a rule on there: the Inbox splits what has sat there
    ///      since the last tick, so a payment that landed while this contract was paused is split one or two ticks later.
    function _reconcile(uint256 chainId_, Desk storage desk) internal {
        address[] storage watched = desk.tokens;
        uint256 n;
        for (uint256 i; i < watched.length; ++i) if (rules[chainId_][watched[i]].on) ++n;
        if (n == 0) return;
        address[] memory tokens = new address[](n);
        uint16[] memory taxBps = new uint16[](n);
        uint16[] memory saveBps = new uint16[](n);
        uint256[] memory minAmount = new uint256[](n);
        uint256 j;
        for (uint256 i; i < watched.length; ++i) {
            Rule memory rule = rules[chainId_][watched[i]];
            if (!rule.on) continue;
            (tokens[j], taxBps[j], saveBps[j], minAmount[j]) = (watched[i], rule.taxBps, rule.saveBps, rule.minAmount);
            ++j;
        }
        _callback(chainId_, abi.encodeWithSignature(
            "reconcile(address,address[],uint16[],uint16[],uint256[])", address(0), tokens, taxBps, saveBps, minAmount
        ));
        emit Decided(chainId_, bytes32(0), RECONCILE_REQUESTED, n);
    }

    function _isPending(Desk storage desk, uint256 month) internal view returns (bool) {
        for (uint256 i; i < desk.pending.length; ++i) if (desk.pending[i] == month) return true;
        return false;
    }

    function _drop(Desk storage desk, uint256 month) internal {
        uint256[] storage list = desk.pending;
        for (uint256 i; i < list.length; ++i) {
            if (list[i] == month) {
                list[i] = list[list.length - 1];
                list.pop();
                return;
            }
        }
    }

    /// @dev Every callback goes back to the chain whose event or desk asked for it, never to another chain's Inbox.
    function _callback(uint256 chainId_, bytes memory payload) internal {
        Desk storage desk = _desks[chainId_];
        SYSTEM.requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0({
            chainId: chainId_,
            recipient: desk.inbox,
            gasLimit: desk.callbackGas,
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
