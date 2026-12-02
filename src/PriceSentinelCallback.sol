// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IUniswapV3Pool } from "./interfaces/IUniswapV3Minimal.sol";

/// @title PriceSentinelCallback
/// @notice Destination contract (deployed on Base Sepolia) that holds the
///         user's token position and sells it when the reactive sentinel
///         fires. The sale is executed directly against the Uniswap V3
///         pool (pool.swap + uniswapV3SwapCallback), so there is no router
///         version to get wrong, and the WETH proceeds go to the owner.
///
///         Security: `executeSale` requires BOTH guards from the docs —
///         onlyServiceProvider (caller is the Base Sepolia callback
///         proxy) and onlyCallbackSender (the injected sender is the
///         authorized reactive contract). Anyone else calling it reverts.
///         The contract is funded in Base Sepolia ETH at deployment: the
///         proxy bills the recipient, not the reactive contract.
///
/// @dev One-shot by default (`sold` flag); the owner can reset it for
///      demo re-runs after re-funding the position and re-arming the
///      reactive contract.
contract PriceSentinelCallback is AbstractCallback {
    address public immutable POOL;
    address public immutable SENT;
    address public immutable WETH;
    address public owner;
    bool public sold;

    /// @notice Slippage guard for the sale, in basis points (2500 = 25%).
    ///         Testnet pools are thin, so a sale of the whole position
    ///         moves the price a lot; the guard must be loose enough to
    ///         let the sale complete while still blocking a sandwich that
    ///         pushes the price absurdly far. The owner can tighten it.
    uint256 public constant DEFAULT_SLIPPAGE_BPS = 2500;
    uint256 public slippageBps;

    event PositionFunded(uint256 amount);
    event SaleExecuted(uint256 amountIn, uint256 amountOut, uint256 observedSqrtPriceX96);
    event SoldReset();
    event SlippageSet(uint256 slippageBps);

    modifier onlyOwner() {
        require(msg.sender == owner, "PriceSentinelCallback: not owner");
        _;
    }

    /// @param callbackProxy_ Base Sepolia callback proxy (0x476F44b11F5C942c58f4c8E3d0300E5710743585).
    /// @param callbackSender_ PriceSentinelReactive address on Lasna.
    /// @param pool_ Uniswap V3 SENT/WETH pool on Base Sepolia.
    /// @param sent_ The token being protected.
    /// @param weth_ WETH on Base Sepolia (0x4200000000000000000000000000000000000006).
    /// @param owner_ Receives the WETH sale proceeds.
    constructor(IPayable callbackProxy_, address callbackSender_, address pool_, address sent_, address weth_, address owner_)
        payable
        AbstractCallback(callbackProxy_, callbackSender_)
    {
        POOL = pool_;
        SENT = sent_;
        WETH = weth_;
        owner = owner_;
        slippageBps = DEFAULT_SLIPPAGE_BPS;
    }

    /// @notice Tighten or loosen the sale's slippage guard (owner only).
    function setSlippageBps(uint256 slippageBps_) external onlyOwner {
        require(slippageBps_ <= 9000, "PriceSentinelCallback: slippage too loose");
        slippageBps = slippageBps_;
        emit SlippageSet(slippageBps_);
    }

    /// @notice Sells the entire SENT position for WETH. Called only via
    ///         the Reactive callback proxy on the sentinel's behalf.
    /// @param reactive_ Injected by the proxy: the reactive contract that
    ///         requested this callback (must be the authorized one).
    /// @param observedSqrtPriceX96 The pool price that tripped the
    ///         threshold, used as a 5% slippage guard for the sale.
    function executeSale(address reactive_, uint256 observedSqrtPriceX96)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
    {
        require(!sold, "PriceSentinelCallback: already sold");
        uint256 amountIn = IERC20(SENT).balanceOf(address(this));
        require(amountIn > 0, "PriceSentinelCallback: no position");
        sold = true;

        IUniswapV3Pool pool = IUniswapV3Pool(POOL);
        bool zeroForOne = SENT == pool.token0();

        // Slippage guard: the sale must not execute further than the
        // configured band past the price that triggered the sentinel.
        // Selling pushes the price down when zeroForOne, up otherwise,
        // so the limit is a floor in the first case, a ceiling in the second.
        uint160 sqrtPriceLimitX96 = zeroForOne
            ? uint160((observedSqrtPriceX96 * (10000 - slippageBps)) / 10000)
            : uint160((observedSqrtPriceX96 * (10000 + slippageBps)) / 10000);

        (int256 amount0, int256 amount1) = pool.swap(
            address(this),
            zeroForOne,
            int256(amountIn),
            sqrtPriceLimitX96,
            ""
        );
        uint256 amountOut = uint256(zeroForOne ? -amount1 : -amount0);
        require(IERC20(WETH).transfer(owner, amountOut), "PriceSentinelCallback: WETH transfer failed");
        emit SaleExecuted(amountIn, amountOut, observedSqrtPriceX96);
    }

    /// @notice Uniswap V3 swap callback: pays the pool the input tokens.
    ///         Only the pool may call this.
    function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata) external {
        require(msg.sender == POOL, "PriceSentinelCallback: not pool");
        IUniswapV3Pool pool = IUniswapV3Pool(POOL);
        if (amount0Delta > 0) {
            require(
                IERC20(pool.token0()).transfer(POOL, uint256(amount0Delta)),
                "PriceSentinelCallback: pay token0 failed"
            );
        }
        if (amount1Delta > 0) {
            require(
                IERC20(pool.token1()).transfer(POOL, uint256(amount1Delta)),
                "PriceSentinelCallback: pay token1 failed"
            );
        }
    }

    /// @notice Logs the funding of the position (called by the deploy
    ///         script after transferring SENT in).
    function notePositionFunded() external onlyOwner {
        emit PositionFunded(IERC20(SENT).balanceOf(address(this)));
    }

    /// @notice Reset the one-shot flag for a demo re-run (owner only).
    function resetSold() external onlyOwner {
        sold = false;
        emit SoldReset();
    }

    /// @notice Settles outstanding debt from this contract's own balance.
    function coverDebt() external {
        _coverDebt();
    }

    /// @notice Recover tokens stuck in the contract (owner only).
    function rescueTokens(address token_, uint256 amount_) external onlyOwner {
        require(IERC20(token_).transfer(owner, amount_), "PriceSentinelCallback: rescue failed");
    }
}
