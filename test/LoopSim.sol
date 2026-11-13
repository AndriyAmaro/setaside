// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test, Vm } from "forge-std/Test.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";

/// @title SystemStub
/// @notice Etched at the Reactive system address in tests. Records subscriptions (with their topic filters and
///         wildcards) and queues callback requests, the two things a reactive contract asks of the network.
contract SystemStub {
    uint256 internal constant IGNORE = 0xa65f96fc951c35ead38878e0f0b7a3c744a6f5ccc1476b313353ce31712313ad;

    struct Subscription {
        uint256 chainId;
        address origin;
        uint256[4] topics;
    }

    Subscription[] internal _subs;
    ISystemContract.CallbackConfiguration_V_1_0[] internal _queue;
    mapping(uint256 chainId => uint64) public lastGasLimit; // of the last callback requested to each chain

    receive() external payable {}

    function debt(address) external pure returns (uint256) {
        return 0;
    }

    function subscribe(uint256 chainId_, address contract_, uint256 t0, uint256 t1, uint256 t2, uint256 t3) external {
        _subs.push(Subscription(chainId_, contract_, [t0, t1, t2, t3]));
    }

    function unsubscribe(uint256, address, uint256, uint256, uint256, uint256) external {}

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory config_) external {
        _queue.push(config_);
        lastGasLimit[config_.chainId] = config_.gasLimit;
    }

    function subscriptionCount() external view returns (uint256) {
        return _subs.length;
    }

    /// @notice Whether a log with these topics (missing ones as 0) matches a subscription, as the network matches.
    function matches(uint256 chainId_, address origin_, uint256[4] memory topics) public view returns (bool) {
        for (uint256 i; i < _subs.length; ++i) {
            Subscription storage s = _subs[i];
            if (s.chainId != 0 && s.chainId != chainId_) continue;
            if (s.origin != address(0) && s.origin != origin_) continue;
            bool ok = true;
            for (uint256 j; j < 4; ++j) ok = ok && (s.topics[j] == IGNORE || s.topics[j] == topics[j]);
            if (ok) return true;
        }
        return false;
    }

    function drain() external returns (ISystemContract.CallbackConfiguration_V_1_0[] memory out) {
        out = _queue;
        delete _queue;
    }
}

/// @title LoopSim
/// @notice A small stand-in for the Reactive network inside Foundry (adapted from the Tally Reactive loop
///         simulator, with topic filters): events matching a subscription are delivered to react(), and requested
///         callbacks are delivered through the proxy with the first payload argument set to the reactive contract,
///         the way the network does it, until nothing moves. `_tick` delivers a network clock event. Contracts live
///         on CHAIN unless `chainOf` puts them on another chain; a callback must name its recipient's chain.
abstract contract LoopSim is Test {
    address internal constant SYSTEM = 0x8888888888888888888888888888888888888888;
    address internal constant CRON_SOURCE = 0x0000000000000000000000000000000000fffFfF;
    uint256 internal constant CRON10000 = 0xd214e1d84db704ed42d37f538ea9bf71e44ba28bc1cc088b2f5deca654677a56;
    uint256 internal constant CHAIN = 84532; // Base Sepolia

    address internal proxy = makeAddr("callbackProxy");
    mapping(address => uint256) internal chainOf; // contracts on a chain other than CHAIN
    mapping(uint256 => address) internal proxyOf; // the callback proxy of a chain other than CHAIN
    IReactive internal simReactive;
    uint256 internal reactsDelivered;
    uint256 internal callbacksDelivered;
    uint256 private _logCounter;

    struct Seen {
        address emitter;
        bytes32[4] topics;
    }

    Seen[] internal seen;

    function _installSystem() internal {
        vm.etch(SYSTEM, address(new SystemStub()).code);
        vm.recordLogs();
    }

    function _system() internal pure returns (SystemStub) {
        return SystemStub(payable(SYSTEM));
    }

    /// @notice Delivers one tick of the network clock at `timestamp`, then runs the loop.
    function _tick(uint256 timestamp) internal {
        vm.warp(timestamp);
        IReactive.LogRecord memory r;
        r.chainId = block.chainid;
        r.contractAddress = CRON_SOURCE;
        r.topic0 = CRON10000;
        r.data = abi.encode(block.number);
        r.blockNumber = block.number;
        vm.prank(SYSTEM);
        simReactive.react(r);
        reactsDelivered++;
        _settle();
    }

    /// @notice Runs the loop until no subscribed event and no queued callback is left.
    function _settle() internal {
        for (uint256 round; round < 16; ++round) {
            Vm.Log[] memory logs = vm.getRecordedLogs();
            uint256 reacted;
            for (uint256 i; i < logs.length; ++i) {
                if (logs[i].topics.length == 0) continue;
                _remember(logs[i]);
                IReactive.LogRecord memory r = _record(logs[i]);
                if (!_system().matches(r.chainId, logs[i].emitter, [r.topic0, r.topic1, r.topic2, r.topic3])) continue;
                vm.prank(SYSTEM);
                simReactive.react(r);
                reacted++;
            }
            ISystemContract.CallbackConfiguration_V_1_0[] memory calls = _system().drain();
            for (uint256 i; i < calls.length; ++i) {
                bytes memory payload = calls[i].payload;
                bytes32 sender = bytes32(uint256(uint160(address(simReactive))));
                assembly { mstore(add(payload, 36), sender) } // first argument: 32 (length) + 4 (selector)
                require(_chain(calls[i].recipient) == calls[i].chainId, "callback sent to another chain");
                vm.prank(_proxy(calls[i].chainId));
                (bool ok, bytes memory err) = calls[i].recipient.call{ gas: calls[i].gasLimit }(payload);
                if (!ok) assembly { revert(add(err, 32), mload(err)) }
            }
            reactsDelivered += reacted;
            callbacksDelivered += calls.length;
            if (reacted == 0 && calls.length == 0) return;
        }
        revert("loop did not settle in 16 rounds");
    }

    function _chain(address a) internal view returns (uint256) {
        uint256 c = chainOf[a];
        return c == 0 ? CHAIN : c;
    }

    function _proxy(uint256 chainId) internal view returns (address) {
        address p = proxyOf[chainId];
        return p == address(0) ? proxy : p;
    }

    function _remember(Vm.Log memory l) internal {
        Seen storage s = seen.push();
        s.emitter = l.emitter;
        for (uint256 j; j < l.topics.length && j < 4; ++j) s.topics[j] = l.topics[j];
    }

    function _saw(address emitter, bytes32 topic0, bytes32 topic1) internal view returns (bool) {
        for (uint256 i; i < seen.length; ++i) {
            if (seen[i].emitter == emitter && seen[i].topics[0] == topic0 && seen[i].topics[1] == topic1) return true;
        }
        return false;
    }

    function _record(Vm.Log memory l) internal returns (IReactive.LogRecord memory r) {
        r.chainId = _chain(l.emitter);
        r.contractAddress = l.emitter;
        r.topic0 = uint256(l.topics[0]);
        if (l.topics.length > 1) r.topic1 = uint256(l.topics[1]);
        if (l.topics.length > 2) r.topic2 = uint256(l.topics[2]);
        if (l.topics.length > 3) r.topic3 = uint256(l.topics[3]);
        r.data = l.data;
        r.blockNumber = block.number;
        r.opCode = l.topics.length;
        r.txHash = uint256(keccak256(abi.encode("tx", ++_logCounter)));
        r.logIndex = _logCounter;
    }
}
