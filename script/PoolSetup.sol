// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IUniswapV3Pool } from "../src/interfaces/IUniswapV3Minimal.sol";

/// @notice Deploy/demo helper (NOT part of the sentinel product).
/// @dev Pool.mint / pool.swap pay the input tokens via a callback to the
///      caller, which an EOA (or a forge script) cannot implement. This
///      helper holds the tokens and implements both callbacks, so the
///      deploy script can seed liquidity and run the trigger swaps.
contract PoolSetup {
    address public owner;

    constructor() {
        owner = msg.sender;
    }

    modifier onlyOwner() {
        require(msg.sender == owner, "PoolSetup: not owner");
        _;
    }

    function uniswapV3MintCallback(uint256 amount0Owed, uint256 amount1Owed, bytes calldata) external {
        address t0 = IUniswapV3Pool(msg.sender).token0();
        address t1 = IUniswapV3Pool(msg.sender).token1();
        if (amount0Owed > 0) IERC20(t0).transfer(msg.sender, amount0Owed);
        if (amount1Owed > 0) IERC20(t1).transfer(msg.sender, amount1Owed);
    }

    function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata) external {
        address t0 = IUniswapV3Pool(msg.sender).token0();
        address t1 = IUniswapV3Pool(msg.sender).token1();
        if (amount0Delta > 0) IERC20(t0).transfer(msg.sender, uint256(amount0Delta));
        if (amount1Delta > 0) IERC20(t1).transfer(msg.sender, uint256(amount1Delta));
    }

    function mint(address pool, int24 tickLower, int24 tickUpper, uint128 liquidity)
        external
        onlyOwner
        returns (uint256 amount0, uint256 amount1)
    {
        return IUniswapV3Pool(pool).mint(address(this), tickLower, tickUpper, liquidity, "");
    }

    function swap(address pool, bool zeroForOne, int256 amountIn, uint160 sqrtPriceLimitX96)
        external
        onlyOwner
        returns (int256 amount0, int256 amount1)
    {
        return IUniswapV3Pool(pool).swap(address(this), zeroForOne, amountIn, sqrtPriceLimitX96, "");
    }

    function sweep(address token, address to, uint256 amount) external onlyOwner {
        IERC20(token).transfer(to, amount);
    }
}
