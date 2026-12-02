// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

/// @title Sentinel Test Token (SENT)
/// @notice A plain mintable ERC20 used ONLY as the test asset for the
///         stop-loss sentinel demo on Base Sepolia. It has no value:
///         it exists so the demo has a real Uniswap V3 pool to watch.
/// @dev The deployer mints the initial supply and uses it to seed the
///      pool's liquidity and to fund the sentinel's position.
contract SentinelToken is ERC20, Ownable {
    constructor(address owner_) ERC20("Sentinel Test Token", "SENT") Ownable(owner_) {}

    function mint(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);
    }
}
