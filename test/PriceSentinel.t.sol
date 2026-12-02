// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test, console } from "forge-std/Test.sol";
import { Vm } from "forge-std/Vm.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { SentinelToken } from "../src/SentinelToken.sol";
import { PriceSentinelReactive } from "../src/PriceSentinelReactive.sol";
import { PriceSentinelCallback } from "../src/PriceSentinelCallback.sol";
import { IUniswapV3Factory, IUniswapV3Pool } from "../src/interfaces/IUniswapV3Minimal.sol";
import { MockSystem } from "./MockSystem.sol";

/// @notice End-to-end test of the stop-loss sentinel against a REAL
///         Uniswap V3 pool (v3-core factory/pool artifacts, compiled with
///         solc 0.7.6), on a local chain:
///         deploy pool -> add liquidity -> deploy reactive + callback ->
///         fund position -> sell the price below the threshold -> feed
///         every Swap log to react() as the network would -> check a
///         callback was requested exactly once -> deliver the callback
///         as the proxy would -> check the position was sold for WETH.
contract PriceSentinelTest is Test {
    // Real network constants (used as plain addresses in the test).
    address internal constant SYSTEM_ADDR = 0x8888888888888888888888888888888888888888;
    address internal constant BASE_SEPOLIA_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
    // keccak256("Swap(address,address,int256,int256,uint160,uint128,int24)")
    uint256 internal constant SWAP_TOPIC_0 = 0xc42079f94a6350d7e6235f29174924f928cc2ac818eb64fed8004e115fbcca67;

    uint256 internal constant BASE_SEPOLIA_CHAIN_ID = 84532;
    uint160 internal constant INIT_SQRT_PRICE = 2505414483750479311864138015; // 0.001 WETH per SENT
    uint160 internal constant THRESHOLD_SQRT_PRICE = 2240910838991445596749277529; // 0.0008 (-20% stop-loss)
    uint24 internal constant FEE = 3000;
    // Wide range so the price can fall 20%+ inside the position:
    // tick -76020 -> price ~0.0005, tick -61980 -> price ~0.002.
    int24 internal constant TICK_LOWER = -76020;
    int24 internal constant TICK_UPPER = -61980;
    // No-limit sqrt prices for pool.swap (0 / type(uint160).max are invalid).
    uint160 internal constant MIN_SQRT_RATIO_PLUS_ONE = 4295128740;
    uint160 internal constant MAX_SQRT_RATIO_MINUS_ONE = 1461446703485210103287273052203988822378723970341;

    IUniswapV3Factory internal factory;
    SentinelToken internal sent;
    SentinelToken internal weth; // mock WETH for local tests
    IUniswapV3Pool internal pool;
    PriceSentinelReactive internal reactive;
    PriceSentinelCallback internal callback;
    MockSystem internal mockSystem;

    address internal owner = address(this);

    // --- Uniswap callbacks (this test contract is the mint/swap caller) ---
    function uniswapV3MintCallback(uint256 amount0Owed, uint256 amount1Owed, bytes calldata) external {
        address t0 = pool.token0();
        address t1 = pool.token1();
        if (amount0Owed > 0) SentinelToken(t0).transfer(msg.sender, amount0Owed);
        if (amount1Owed > 0) SentinelToken(t1).transfer(msg.sender, amount1Owed);
    }

    function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata) external {
        address t0 = pool.token0();
        address t1 = pool.token1();
        if (amount0Delta > 0) SentinelToken(t0).transfer(msg.sender, uint256(amount0Delta));
        if (amount1Delta > 0) SentinelToken(t1).transfer(msg.sender, uint256(amount1Delta));
    }

    function setUp() public {
        vm.deal(address(this), 100 ether);
        // Etch the mock system contract at the real SYSTEM address.
        mockSystem = new MockSystem();
        vm.etch(SYSTEM_ADDR, address(mockSystem).code);

        // Tokens + real V3 factory (artifact compiled with solc 0.7.6 in
        // a side project; deployed here from its artifact) + pool.
        sent = new SentinelToken(owner);
        weth = new SentinelToken(owner);
        factory = IUniswapV3Factory(deployCode("UniswapV3Factory.sol:UniswapV3Factory"));
        address poolAddr = factory.createPool(address(sent), address(weth), FEE);
        pool = IUniswapV3Pool(poolAddr);
        pool.initialize(INIT_SQRT_PRICE);

        // Liquidity: mint a position straddling the init price.
        // L=2e18 holds ~19 SENT + ~0.0185 WETH: sized to what a testnet
        // faucet budget can actually seed (see build-note.md). Matches
        // the LIQUIDITY constant in script/Deploy.s.sol.
        sent.mint(address(this), 1_000_000 ether);
        weth.mint(address(this), 1_000_000 ether);
        (uint256 used0, uint256 used1) = pool.mint(address(this), TICK_LOWER, TICK_UPPER, 2e18, "");
        console.log("liquidity mint consumed token0:", used0, "token1:", used1);

        // Reactive contract on "Lasna" (here: the same local chain).
        vm.recordLogs();
        reactive = new PriceSentinelReactive{ value: 0 }(
            address(pool), THRESHOLD_SQRT_PRICE, true, owner
        );
        // The constructor must have subscribed to the pool's Swap events.
        Vm.Log[] memory deployLogs = vm.getRecordedLogs();
        bool subscribed;
        for (uint256 i = 0; i < deployLogs.length; i++) {
            if (
                deployLogs[i].emitter == SYSTEM_ADDR && deployLogs[i].topics.length == 4
                    && deployLogs[i].topics[0] == keccak256("Subscribed(uint256,address,uint256)")
                    && uint256(deployLogs[i].topics[1]) == BASE_SEPOLIA_CHAIN_ID
                    && address(uint160(uint256(deployLogs[i].topics[2]))) == address(pool)
            ) subscribed = true;
        }
        assertTrue(subscribed, "reactive must subscribe to pool Swap events");

        // Callback contract on "Base Sepolia" (here: the same local chain).
        // Funded with 0.005 ETH, matching the deploy script's reserve.
        callback = new PriceSentinelCallback{ value: 0.005 ether }(
            IPayable(payable(BASE_SEPOLIA_PROXY)), address(reactive), address(pool), address(sent), address(weth), owner
        );

        // Link them and fund the position (10 SENT).
        reactive.setRecipient(address(callback));
        sent.mint(address(callback), 10 ether);
        callback.notePositionFunded();
    }

    function testFullLoop_StopLossFiresAndSells() public {
        // Sanity: price starts at the init level, above the threshold.
        (uint160 sqrtPriceBefore, , , , , , ) = pool.slot0();
        assertGt(sqrtPriceBefore, THRESHOLD_SQRT_PRICE, "init price must be above threshold");

        // --- Trigger: sell SENT into the pool in chunks until the price
        //     falls below the threshold (a realistic market sell-off). ---
        bool sentIsToken0 = address(sent) == pool.token0();
        uint160 triggerLimit = sentIsToken0 ? MIN_SQRT_RATIO_PLUS_ONE : MAX_SQRT_RATIO_MINUS_ONE;
        uint256 totalSold;
        uint160 sqrtPriceAfter;
        vm.recordLogs();
        for (uint256 i = 0; i < 30; i++) {
            pool.swap(address(this), sentIsToken0, int256(2 ether), triggerLimit, "");
            totalSold += 2 ether;
            (sqrtPriceAfter, , , , , , ) = pool.slot0();
            if (sqrtPriceAfter < THRESHOLD_SQRT_PRICE) break;
        }
        console.log("trigger sold total SENT:", totalSold);
        console.log("sqrtPrice before:", sqrtPriceBefore);
        console.log("sqrtPrice after trigger swaps:", sqrtPriceAfter);
        assertLt(sqrtPriceAfter, THRESHOLD_SQRT_PRICE, "trigger swaps must cross the threshold");
        Vm.Log[] memory swapLogs = vm.getRecordedLogs();

        // --- Feed EVERY Swap log to react() in order, as the network
        //     would. Only the crossing one may fire the sentinel. ---
        uint256 swapCount;
        uint256 lastObservedPrice;
        vm.recordLogs();
        for (uint256 i = 0; i < swapLogs.length; i++) {
            if (swapLogs[i].topics.length == 3 && swapLogs[i].topics[0] == bytes32(SWAP_TOPIC_0)) {
                swapCount++;
                IReactive.LogRecord memory logRecord = IReactive.LogRecord({
                    chainId: BASE_SEPOLIA_CHAIN_ID,
                    contractAddress: swapLogs[i].emitter,
                    topic0: uint256(swapLogs[i].topics[0]),
                    topic1: uint256(swapLogs[i].topics[1]),
                    topic2: uint256(swapLogs[i].topics[2]),
                    topic3: 0,
                    data: swapLogs[i].data,
                    blockNumber: block.number,
                    opCode: 3,
                    blockHash: uint256(blockhash(block.number - 1)),
                    txHash: 0,
                    logIndex: i
                });
                assertEq(logRecord.contractAddress, address(pool), "log must come from the pool");
                (, , uint160 px, , ) = abi.decode(swapLogs[i].data, (int256, int256, uint160, uint128, int24));
                lastObservedPrice = px;
                vm.prank(SYSTEM_ADDR);
                reactive.react(logRecord);
            }
        }
        assertGt(swapCount, 0, "at least one Swap log expected");
        assertTrue(reactive.triggered(), "sentinel must be triggered after crossing");
        assertEq(lastObservedPrice, uint256(sqrtPriceAfter), "last log carries final price");

        // --- The reactive contract must have requested a callback. ---
        // The mock system reports via event (its storage lives at SYSTEM_ADDR).
        Vm.Log[] memory reactLogs = vm.getRecordedLogs();
        uint256 callbackEvents;
        uint256 cbChainId;
        address cbRecipient;
        uint64 cbGas;
        bytes memory cbPayload;
        for (uint256 i = 0; i < reactLogs.length; i++) {
            if (
                reactLogs[i].emitter == SYSTEM_ADDR && reactLogs[i].topics.length == 1
                    && reactLogs[i].topics[0] == keccak256("CallbackRequestedLogged(uint256,address,uint64,bytes)")
            ) {
                callbackEvents++;
                (cbChainId, cbRecipient, cbGas, cbPayload) =
                    abi.decode(reactLogs[i].data, (uint256, address, uint64, bytes));
            }
        }
        assertEq(callbackEvents, 1, "exactly one callback must be requested");
        assertEq(cbChainId, BASE_SEPOLIA_CHAIN_ID, "callback chain");
        assertEq(cbRecipient, address(callback), "callback recipient");
        assertGt(cbGas, 0, "callback gas");
        // Payload must be executeSale(address,uint256) with the observed price.
        bytes4 selector = bytes4(cbPayload);
        assertEq(selector, bytes4(keccak256("executeSale(address,uint256)")), "payload selector");
        (, uint256 observedPrice) = abi.decode(_slicePayload(cbPayload), (address, uint256));
        assertEq(observedPrice, uint256(sqrtPriceAfter), "payload carries observed price");

        // --- Deliver the callback as the proxy would. ---
        uint256 ownerWethBefore = weth.balanceOf(owner);
        assertEq(sent.balanceOf(address(callback)), 10 ether, "position must be 10 SENT before sale");

        vm.prank(BASE_SEPOLIA_PROXY);
        callback.executeSale(address(reactive), observedPrice);

        // --- Verify the sale actually happened on-chain. ---
        assertEq(sent.balanceOf(address(callback)), 0, "position must be fully sold");
        assertGt(weth.balanceOf(owner), ownerWethBefore, "owner must receive WETH proceeds");
        assertTrue(callback.sold(), "sold flag must be set");
        console.log("WETH proceeds to owner:", weth.balanceOf(owner) - ownerWethBefore);
    }

    function testNoTrigger_AboveThresholdDoesNothing() public {
        // A small swap that does NOT cross the threshold must not fire.
        bool sentIsToken0 = address(sent) == pool.token0();
        uint160 triggerLimit = sentIsToken0 ? MIN_SQRT_RATIO_PLUS_ONE : MAX_SQRT_RATIO_MINUS_ONE;
        vm.recordLogs();
        pool.swap(address(this), sentIsToken0, int256(1 ether), triggerLimit, "");
        (uint160 sqrtPriceAfter, , , , , , ) = pool.slot0();
        assertGt(sqrtPriceAfter, THRESHOLD_SQRT_PRICE, "small swap must stay above threshold");

        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length == 3 && logs[i].topics[0] == bytes32(SWAP_TOPIC_0)) {
                IReactive.LogRecord memory logRecord = IReactive.LogRecord({
                    chainId: BASE_SEPOLIA_CHAIN_ID,
                    contractAddress: logs[i].emitter,
                    topic0: uint256(logs[i].topics[0]),
                    topic1: uint256(logs[i].topics[1]),
                    topic2: uint256(logs[i].topics[2]),
                    topic3: 0,
                    data: logs[i].data,
                    blockNumber: block.number,
                    opCode: 3,
                    blockHash: uint256(blockhash(block.number - 1)),
                    txHash: 0,
                    logIndex: i
                });
                vm.prank(SYSTEM_ADDR);
                reactive.react(logRecord);
            }
        }
        assertFalse(reactive.triggered(), "not triggered");
        // No CallbackRequestedLogged event must have been emitted.
        Vm.Log[] memory afterLogs = vm.getRecordedLogs();
        for (uint256 i = 0; i < afterLogs.length; i++) {
            assertFalse(
                afterLogs[i].emitter == SYSTEM_ADDR && afterLogs[i].topics.length == 1
                    && afterLogs[i].topics[0] == keccak256("CallbackRequestedLogged(uint256,address,uint64,bytes)"),
                "no callback when price stays above threshold"
            );
        }
    }

    function testCallbackRejectsForgedCalls() public {
        // Anyone but the proxy must fail.
        vm.expectRevert();
        callback.executeSale(address(reactive), uint256(THRESHOLD_SQRT_PRICE));
        // The proxy itself but with a wrong reactive sender must fail.
        vm.prank(BASE_SEPOLIA_PROXY);
        vm.expectRevert();
        callback.executeSale(address(0xdead), uint256(THRESHOLD_SQRT_PRICE));
    }

    function testReactRejectsNonSystemCallers() public {
        IReactive.LogRecord memory logRecord = IReactive.LogRecord({
            chainId: BASE_SEPOLIA_CHAIN_ID,
            contractAddress: address(pool),
            topic0: SWAP_TOPIC_0,
            topic1: 0,
            topic2: 0,
            topic3: 0,
            data: "",
            blockNumber: block.number,
            opCode: 3,
            blockHash: 0,
            txHash: 0,
            logIndex: 0
        });
        vm.expectRevert();
        reactive.react(logRecord);
    }

    function _slicePayload(bytes memory payload) internal pure returns (bytes memory) {
        bytes memory args = new bytes(payload.length - 4);
        for (uint256 i = 0; i < args.length; i++) args[i] = payload[i + 4];
        return args;
    }
}
