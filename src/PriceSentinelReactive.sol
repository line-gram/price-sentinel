// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";

/// @title PriceSentinelReactive
/// @notice Reactive contract (deployed on Reactive Lasna testnet) that
///         watches a Uniswap V3 pool on Base Sepolia for Swap events.
///         When a swap moves the pool price across the configured
///         threshold, it asks the system contract to deliver a callback
///         to the PriceSentinelCallback on Base Sepolia, which sells the
///         position. Set it and forget it: the contract watches 24/7.
///
///         - Stop-loss mode (`triggerBelow == true`): fires when the
///           price falls BELOW the threshold.
///         - Take-profit mode (`triggerBelow == false`): fires when the
///           price rises ABOVE the threshold.
///
///         The threshold is stored as a sqrtPriceX96 value (computed
///         off-chain at setup), so `react()` only does one integer
///         comparison — no sqrt math on-chain.
///
/// @dev Written from the Reactive Omni docs (dev.reactive.network).
///      Pattern: inherit AbstractReactive, subscribe in the constructor,
///      implement react() with onlySystem, request callbacks through
///      SYSTEM.requestCallbackV_1_0(). The contract must stay funded in
///      lREACT: reactive transactions are billed to it.
contract PriceSentinelReactive is AbstractReactive {
    /// @notice Base Sepolia chain id (origin + destination chain).
    uint256 public constant BASE_SEPOLIA_CHAIN_ID = 84532;

    /// @notice keccak256("Swap(address,address,int256,int256,uint160,uint128,int24)")
    uint256 public constant SWAP_TOPIC_0 = 0xc42079f94a6350d7e6235f29174924f928cc2ac818eb64fed8004e115fbcca67;

    /// @notice Gas limit requested for the destination callback.
    uint64 public constant CALLBACK_GAS_LIMIT = 1_000_000;

    address public owner;
    address public pool;
    uint160 public thresholdSqrtPriceX96;
    bool public triggerBelow;
    address public callbackRecipient;
    bool public triggered;

    event ThresholdSet(uint160 indexed thresholdSqrtPriceX96, bool triggerBelow);
    event RecipientSet(address indexed recipient);
    event PoolSet(address indexed pool);
    event SentinelTriggered(uint160 observedSqrtPriceX96, uint256 indexed originTxHash);
    event CallbackRequested(address indexed recipient, uint160 observedSqrtPriceX96);

    modifier onlyOwner() {
        require(msg.sender == owner, "PriceSentinelReactive: not owner");
        _;
    }

    /// @param pool_ Uniswap V3 pool to watch on Base Sepolia.
    /// @param thresholdSqrtPriceX96_ Price threshold as sqrtPriceX96.
    /// @param triggerBelow_ True for stop-loss, false for take-profit.
    /// @param owner_ Admin (sets recipient/threshold, re-arms).
    constructor(address pool_, uint160 thresholdSqrtPriceX96_, bool triggerBelow_, address owner_) payable {
        owner = owner_;
        pool = pool_;
        thresholdSqrtPriceX96 = thresholdSqrtPriceX96_;
        triggerBelow = triggerBelow_;
        SYSTEM.subscribe(
            BASE_SEPOLIA_CHAIN_ID, pool_, SWAP_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        emit ThresholdSet(thresholdSqrtPriceX96_, triggerBelow_);
    }

    /// @inheritdoc IReactive
    /// @dev Swap is a LOG3 (topics: signature, sender, recipient), so
    ///      opCode is 3 and data holds (amount0, amount1, sqrtPriceX96,
    ///      liquidity, tick). A non-matching log is ignored, never
    ///      reverted (reverting still bills us).
    function react(LogRecord memory log_) external onlySystem {
        if (log_.topic0 != SWAP_TOPIC_0 || log_.opCode != 3) return;
        if (triggered || callbackRecipient == address(0)) return;

        (, , uint160 sqrtPriceX96, , ) =
            abi.decode(log_.data, (int256, int256, uint160, uint128, int24));

        bool crossed = triggerBelow
            ? sqrtPriceX96 < thresholdSqrtPriceX96
            : sqrtPriceX96 > thresholdSqrtPriceX96;
        if (!crossed) return;

        triggered = true;
        emit SentinelTriggered(sqrtPriceX96, log_.txHash);

        // First payload argument is a placeholder: the proxy overwrites
        // its first 160 bits with this reactive contract's address.
        bytes memory payload = abi.encodeWithSignature(
            "executeSale(address,uint256)", address(0), uint256(sqrtPriceX96)
        );
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: BASE_SEPOLIA_CHAIN_ID,
                recipient: callbackRecipient,
                gasLimit: CALLBACK_GAS_LIMIT,
                payload: payload
            })
        );
        emit CallbackRequested(callbackRecipient, sqrtPriceX96);
    }

    /// @notice Point the sentinel at its callback contract. Set after
    ///         the callback is deployed (it needs this contract's address).
    function setRecipient(address recipient_) external onlyOwner {
        callbackRecipient = recipient_;
        emit RecipientSet(recipient_);
    }

    /// @notice Change the watched pool (re-subscribes). Kept for demo
    ///         flexibility; not used in the standard flow.
    function setPool(address pool_) external onlyOwner {
        SYSTEM.unsubscribe(
            BASE_SEPOLIA_CHAIN_ID, pool, SWAP_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        pool = pool_;
        SYSTEM.subscribe(
            BASE_SEPOLIA_CHAIN_ID, pool_, SWAP_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        emit PoolSet(pool_);
    }

    /// @notice Move the threshold or flip stop-loss / take-profit.
    function setThreshold(uint160 thresholdSqrtPriceX96_, bool triggerBelow_) external onlyOwner {
        thresholdSqrtPriceX96 = thresholdSqrtPriceX96_;
        triggerBelow = triggerBelow_;
        emit ThresholdSet(thresholdSqrtPriceX96_, triggerBelow_);
    }

    /// @notice Re-arm after a trigger (demo re-runs only).
    function rearm() external onlyOwner {
        triggered = false;
    }

    /// @notice Settles outstanding debt from this contract's own balance.
    function coverDebt() external {
        _coverDebt();
    }
}
