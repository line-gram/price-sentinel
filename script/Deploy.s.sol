// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console } from "forge-std/Script.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { SentinelToken } from "../src/SentinelToken.sol";
import { PriceSentinelReactive } from "../src/PriceSentinelReactive.sol";
import { PriceSentinelCallback } from "../src/PriceSentinelCallback.sol";
import { IUniswapV3Factory, IUniswapV3Pool } from "../src/interfaces/IUniswapV3Minimal.sol";
import { PoolSetup } from "./PoolSetup.sol";

/// @notice Deploy + demo scripts for the Price Sentinel.
/// @dev Run in order (see README.md). Every script reads its inputs from
///      environment variables so no address is ever hardcoded after the
///      first deploy. TESTNETS ONLY — never point these at mainnet.
///
///      Common env:
///        PRIVATE_KEY  fresh testnet-only deployer key (never a real wallet)
///
/// ── Shared constants ──────────────────────────────────────────────────
contract SentinelBase is Script {
    uint256 internal constant BASE_SEPOLIA_CHAIN_ID = 84532;
    uint256 internal constant LASNA_CHAIN_ID = 5318007;

    address internal constant UNISWAP_V3_FACTORY = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24;
    address internal constant WETH_BASE_SEPOLIA = 0x4200000000000000000000000000000000000006;
    address internal constant BASE_SEPOLIA_CALLBACK_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
    address internal constant LASNA_REACT_FAUCET = 0x2afaFD298b23b62760711756088F75B7409f5967; // on Base Sepolia

    // 1 SENT = 0.001 WETH at launch; stop-loss at 0.0008 (-20%).
    uint160 internal constant INIT_SQRT_PRICE = 2505414483750479311864138015;
    uint160 internal constant THRESHOLD_SQRT_PRICE = 2240910838991445596749277529;
    uint24 internal constant POOL_FEE = 3000;
    int24 internal constant TICK_LOWER = -76020;
    int24 internal constant TICK_UPPER = -61980;
    uint128 internal constant LIQUIDITY = 2e18; // ~19 SENT + ~0.0185 WETH (was 5e18)
    uint256 internal constant POSITION_SENT = 10 ether;
    uint256 internal constant TRIGGER_CHUNK = 2 ether;

    uint160 internal constant MIN_SQRT_RATIO_PLUS_ONE = 4295128740;
    uint160 internal constant MAX_SQRT_RATIO_MINUS_ONE = 1461446703485210103287273052203988822378723970341;

    function deployer() internal view returns (address) {
        return vm.addr(vm.envUint("PRIVATE_KEY"));
    }
}

/// @notice Step 1 — Base Sepolia: deploy SENT, create the pool, seed liquidity.
/// @dev Needs ~0.025 Base Sepolia ETH (0.02 to wrap into WETH + gas).
///      Outputs: SENT, POOL, POOL_SETUP addresses (record them).
contract DeployPool is SentinelBase {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address me = deployer();
        vm.startBroadcast(pk);

        SentinelToken sent = new SentinelToken(me);
        sent.mint(me, 1_000_000 ether);

        IUniswapV3Factory factory = IUniswapV3Factory(UNISWAP_V3_FACTORY);
        address poolAddr = factory.createPool(address(sent), WETH_BASE_SEPOLIA, POOL_FEE);
        IUniswapV3Pool pool = IUniswapV3Pool(poolAddr);
        pool.initialize(INIT_SQRT_PRICE);

        // Wrap 0.02 ETH into WETH for the liquidity seed.
        (bool ok,) = WETH_BASE_SEPOLIA.call{ value: 0.02 ether }(abi.encodeWithSignature("deposit()"));
        require(ok, "WETH deposit failed");

        PoolSetup setup = new PoolSetup();
        sent.transfer(address(setup), 200 ether);
        IERC20(WETH_BASE_SEPOLIA).transfer(address(setup), 0.02 ether);
        (uint256 used0, uint256 used1) = setup.mint(poolAddr, TICK_LOWER, TICK_UPPER, LIQUIDITY);

        vm.stopBroadcast();
        console.log("SENT:", address(sent));
        console.log("POOL:", poolAddr);
        console.log("POOL_SETUP:", address(setup));
        console.log("liquidity used token0:", used0, "token1:", used1);
        (uint160 sqrtPrice,,,,,,) = pool.slot0();
        console.log("init sqrtPriceX96:", sqrtPrice);
    }
}

/// @notice Step 2 — Lasna: deploy the reactive contract.
/// @dev Env: POOL (from step 1). Needs a little lREACT for gas; the
///      contract itself is funded later (step 5) via the faucet.
contract DeployReactive is SentinelBase {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address pool = vm.envAddress("POOL");
        vm.startBroadcast(pk);
        PriceSentinelReactive reactive = new PriceSentinelReactive(
            pool, THRESHOLD_SQRT_PRICE, true, deployer() // stop-loss: fire below threshold
        );
        vm.stopBroadcast();
        console.log("REACTIVE (Lasna):", address(reactive));
    }
}

/// @notice Step 3 — Base Sepolia: deploy the callback contract and fund the position.
/// @dev Env: POOL, SENT, REACTIVE. Sends 0.005 ETH with the deployment
///      (callback gas reserve — the proxy bills the recipient for the
///      executeSale gas, ~250k gas on Base Sepolia, so 0.005 ETH covers
///      it even at ~20 gwei) and 10 SENT as the position.
contract DeployCallback is SentinelBase {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address pool = vm.envAddress("POOL");
        address sent = vm.envAddress("SENT");
        address reactive = vm.envAddress("REACTIVE");
        vm.startBroadcast(pk);
        PriceSentinelCallback callback = new PriceSentinelCallback{ value: 0.005 ether }(
            IPayable(payable(BASE_SEPOLIA_CALLBACK_PROXY)),
            reactive,
            pool,
            sent,
            WETH_BASE_SEPOLIA,
            deployer()
        );
        IERC20(sent).transfer(address(callback), POSITION_SENT);
        callback.notePositionFunded();
        vm.stopBroadcast();
        console.log("CALLBACK (Base Sepolia):", address(callback));
    }
}

/// @notice Step 4 — Lasna: point the reactive contract at its callback.
/// @dev Env: REACTIVE, CALLBACK.
contract LinkSentinel is SentinelBase {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        PriceSentinelReactive reactive = PriceSentinelReactive(payable(vm.envAddress("REACTIVE")));
        vm.startBroadcast(pk);
        reactive.setRecipient(vm.envAddress("CALLBACK"));
        vm.stopBroadcast();
        console.log("linked. recipient:", reactive.callbackRecipient());
    }
}

/// @notice Step 0 — Base Sepolia: buy lREACT for the DEPLOYER.
/// @dev The deployer needs lREACT to pay gas on Lasna at all. Calls the
///      faucet's request(address) with 0.01 ETH; 1 lREACT is credited on
///      Lasna to the deployer. The deployer only makes 2 Lasna txs
///      (deploy reactive + setRecipient), so 1 lREACT is ample — a deploy
///      is ~1.5M gas, i.e. ~0.0015 lREACT even at 1 gwei. Run this BEFORE
///      DeployReactive.
///      (Rate: 1 ETH -> 100 lREACT. Never send > 5 ETH to the faucet.)
contract FundDeployer is SentinelBase {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(pk);
        (bool ok,) = LASNA_REACT_FAUCET.call{ value: 0.01 ether }(
            abi.encodeWithSignature("request(address)", deployer())
        );
        require(ok, "faucet request failed");
        vm.stopBroadcast();
        console.log("requested 1 lREACT for deployer:", deployer());
    }
}

/// @notice Step 5 — Base Sepolia: buy lREACT for the reactive contract.
/// @dev Env: REACTIVE. Calls the Lasna faucet's request(address) with
///      0.02 ETH; 2 lREACT is credited on Lasna to the reactive contract.
///      2 lREACT covers the one demo callback (gas limit 1,000,000; the
///      callback's gas value on Base Sepolia is ~0.0001 ETH at most, and
///      2 lREACT represents 0.02 ETH of faucet value) with a wide margin.
///      (Rate: 1 ETH -> 100 lREACT. Never send > 5 ETH to the faucet.)
contract FundReactive is SentinelBase {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address reactive = vm.envAddress("REACTIVE");
        vm.startBroadcast(pk);
        (bool ok,) = LASNA_REACT_FAUCET.call{ value: 0.02 ether }(
            abi.encodeWithSignature("request(address)", reactive)
        );
        require(ok, "faucet request failed");
        vm.stopBroadcast();
        console.log("requested 2 lREACT for:", reactive);
        console.log("check balance on Lasna: cast balance <reactive> --rpc-url https://lasna-rpc.rnk.dev/");
    }
}

/// @notice Step 6 — Base Sepolia: trigger the demo by selling SENT until
///         the pool price falls below the stop-loss threshold.
/// @dev Env: POOL, POOL_SETUP. Sells 2 SENT per swap, up to 30 swaps,
///      stopping as soon as the price crosses. Each swap emits a Swap
///      event the reactive contract is subscribed to.
contract TriggerDemo is SentinelBase {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address poolAddr = vm.envAddress("POOL");
        address setupAddr = vm.envAddress("POOL_SETUP");
        IUniswapV3Pool pool = IUniswapV3Pool(poolAddr);
        PoolSetup setup = PoolSetup(setupAddr);
        bool sentIsToken0 = vm.envAddress("SENT") == pool.token0();
        uint160 limit = sentIsToken0 ? MIN_SQRT_RATIO_PLUS_ONE : MAX_SQRT_RATIO_MINUS_ONE;
        vm.startBroadcast(pk);
        for (uint256 i = 0; i < 30; i++) {
            setup.swap(poolAddr, sentIsToken0, int256(TRIGGER_CHUNK), limit);
            (uint160 sqrtPrice,,,,,,) = pool.slot0();
            console.log("after chunk", i + 1, "sqrtPriceX96:", sqrtPrice);
            if (sqrtPrice < THRESHOLD_SQRT_PRICE) {
                console.log("THRESHOLD CROSSED after", (i + 1) * 2, "SENT sold");
                break;
            }
        }
        vm.stopBroadcast();
    }
}
