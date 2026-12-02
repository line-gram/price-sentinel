// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";

/// @notice Test-only stand-in for the Reactive system contract.
/// @dev Etched at 0x8888... in tests. Because the etched copy runs
///      against its own storage, results are reported via EVENTS (visible
///      in recorded logs) rather than storage reads on this contract.
contract MockSystem {
    event Subscribed(uint256 indexed chainId, address indexed contract_, uint256 indexed topic0);
    event CallbackRequestedLogged(uint256 chainId, address recipient, uint64 gasLimit, bytes payload);

    function subscribe(uint256 chainId_, address contract_, uint256 topic0_, uint256, uint256, uint256) external {
        emit Subscribed(chainId_, contract_, topic0_);
    }

    function unsubscribe(uint256, address, uint256, uint256, uint256, uint256) external {}

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory config_) external {
        emit CallbackRequestedLogged(config_.chainId, config_.recipient, config_.gasLimit, config_.payload);
    }

    function requestCallback(ISystemContract.CallbackVersion, bytes memory) external {}
}
