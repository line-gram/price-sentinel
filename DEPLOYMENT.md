# Price Sentinel — live deployment record

Deployed 2026-12-02 from macOS (Foundry 1.10.1). Testnets only:
Base Sepolia (84532) + Reactive Lasna (5318007).
Deployer: `0xDa0C0c30343dD14DA1274c83f1a072f62FD98C83`

## Contract addresses (for the DoraHacks submission)

| Contract | Chain | Address |
| --- | --- | --- |
| SENT (`SentinelToken`) | Base Sepolia | `0x0b19128D399124dE29a188127fabe3DE2D21AdDf` |
| Uniswap V3 pool SENT/WETH 0.3% | Base Sepolia | `0x256115941aDEfF7BdD708dbCfF51b13A0D7Aee63` |
| `PoolSetup` (demo helper) | Base Sepolia | `0x1BA920dCAaF71F48690F5503516F35C0bBe69464` |
| `PriceSentinelReactive` | Reactive Lasna | `0x9C70747bcC8bfcaDa3Cab660E0563Cc6a9b82dCa` |
| `PriceSentinelCallback` | Base Sepolia | `0x7CD4e76203DFd2c24AFd58DDFf4340f8416dACE0` |

**Token ordering confirmed:** pool `token0()` = SENT (`0x0b19…` < WETH `0x4200…`),
`token1()` = WETH. This is what makes the stop-loss fire — selling SENT pushes
the price down toward the threshold.

## Transaction hashes

### Nonce burn (3 throwaway self-transfers, to land SENT at nonce 3)

| nonce | tx |
| --- | --- |
| 0 | `0xed18e212cb2cec4132f0cde389d170235769f2dd6a0a081c34fbecd9a9b3468d` |
| 1 | `0x858527dc1c0cc8ded7e7c01e2158fc2f7eadf5c991f9cc1a00826a963c46deec` |
| 2 | `0xcac9b6c354e12ca0484dbd478a37d8f46c369e38c8b22133529d735850500700` |

### Step 1 — DeployPool (SENT + pool + liquidity), nonces 3–11

| nonce | action | tx |
| --- | --- | --- |
| 3 | deploy `SentinelToken` | `0x5b51682ca48fd87cfe1df9cc582e59d284012f922d146a6563d8463225a81614` |
| 4 | `mint(1_000_000 SENT)` | `0x5b0d7685f678995eeec912eef86a2799a09a95085bf866047a6193f4fc4294bb` |
| 5 | `createPool(SENT, WETH, 3000)` | `0x67f9655dd4950f72111378272e26376561b7839beb87a9bb88e82e57c78e832f` |
| 6 | `initialize(sqrtPriceX96)` | `0x0a0ec157f4d77c71f1886ebbc0fe8bae7f6f37ae83bad9bf3f27dd998b523e1c` |
| 7 | WETH `deposit()` 0.02 ETH | `0xf16c0247af65e00630037edd1cff7e6d14dce9aa1b3ce78cc1bf356d4314474e` |
| 8 | deploy `PoolSetup` | `0xbf4e0298f88c3087b38d8073e02648d84d8820c296bbad41269e86044c43fb4c` |
| 9 | transfer 200 SENT → setup | `0x7d4e8dd601c814f4dbc6ac7f64b7e6d26c6558ded0b17441c812175483be23f6` |
| 10 | transfer 0.02 WETH → setup | `0xafcacff453d0e9684bc3e64216b0bc157cd72e143e8900d34090417ddbe626a0` |
| 11 | `mint(L=2e18, ticks −76020…−61980)` | `0xb678136fa8f201627851a9d513c65a52aea5625a779203999008f9f85b63e6dd` |

Liquidity mint consumed **18.900895631441302655 SENT + 0.01854023379905 WETH**
(matches the local test exactly).

### Step 0 — FundDeployer (lREACT for the deployer)

| nonce | action | tx |
| --- | --- | --- |
| 12 | Lasna faucet `request(deployer)` 0.01 ETH | `0x24cbdceef542e5e0300b92bf6cf421320f52d453af35aea3c013f4f2aae58a6c` |

Credited **1.0 lREACT** on Lasna.

### Step 2 — DeployReactive (Lasna)

`0x30acbdc80a0670ea6a034482269aad0a9652db5851bd1e0fd95f6eadaf15b62b`
Block 9758498 · emits `ThresholdSet(2240910838991445596749277529, true)`

### Step 3 — DeployCallback + position, nonces 13–15

| nonce | action | tx |
| --- | --- | --- |
| 13 | deploy `PriceSentinelCallback` (0.005 ETH value) | `0x2759f9543605bd7f31844fad0c7b8f1721331eb0762652d291410fcb5aff642d` |
| 14 | transfer 10 SENT position | `0xde3cf988bd3b94ca1c4def638183d286398d38a1d1f0148e31cacb984dace4f4` |
| 15 | `notePositionFunded()` | `0x5436a85b396f93d0dde60b6a9de1e19c16ae7ccd246ee40e4e71beefb336175d` |

### Step 4 — LinkSentinel (Lasna)

`0x9baacc505f7f632c85704ed0269a7d747cc268f27b7d6dd442ac20dc26b47c7d`
Block 9758540 · emits `RecipientSet(0x7CD4…ACE0)`

### Step 5 — FundReactive (2 lREACT for the reactive contract)

| nonce | action | tx |
| --- | --- | --- |
| 16 | Lasna faucet `request(reactive)` 0.02 ETH | `0x8f6404a65540f3bc2f6cebe5851ac8c933e6c27c572d3eebe8509a525473241b` |

Credited **2.0 lREACT** on Lasna.

### Step 6 — TriggerDemo (sells 2 SENT per swap until the price crosses)

| nonce | block | tx | sqrtPriceX96 after |
| --- | --- | --- | --- |
| 17 | 66377022 | `0x18a63cfa37d52e185297cd512e39c19f1cd86963fd54ee25aef495cf4131b567` | 2428838292846391716266869412 |
| 18 | 66377022 | `0x32657db01c1e8d934bbdad8c0c3c8e33dbc366c3c3ce1313836aa00ca1ca2b23` | 2356804266304817765110128795 |
| 19 | 66377023 | `0xd0199a7b71b5acabc8a0014f2a024bbffdd23c04731192541bc6c0d9506b349f` | 2288919912611046017287226994 |
| **20** | **66377023** | **`0x77ff391a8e2c92205c434c1d63bcc5b48e91314ecd38df532942b2dbb9dee9ea`** | **2224836694814405491756368846 ← crossed** |

Threshold `2240910838991445596749277529`. Crossed after **8 SENT sold (4 × 2 SENT)**.

## The reactive loop — verified end to end

| Link | Evidence |
| --- | --- |
| Origin `Swap` | pool `0x2561…` tx `0x77ff39…` (block 66377023) |
| Reactive `react()` | Lasna tx **`0xfdd7dac39d90e2af050284f5d3eeab520621ba1870a8071c6c8f0a19d491ac68`** (block 9758586) |
| → `SentinelTriggered` | `observedSqrtPriceX96 = 2224836694814405491756368846`, `indexed originTxHash = 0x77ff39…` ✅ **matches the origin swap** |
| → `CallbackRequested` | `recipient = 0x7CD4…ACE0`, same observed price |
| Callback executed | Base Sepolia tx **`0xd47e7b6f9326d1f9a776092649209218a92a8de7f291adb7c84b7570f6c2a85c`** (block 66377029) |
| → `SaleExecuted` | `amountIn = 10 SENT`, `amountOut = 0.006896565408335675 WETH`, sqrtPrice `2224836694814405491756368846` |

### Final on-chain state

| Check | Value |
| --- | --- |
| `PriceSentinelReactive.triggered()` | `true` |
| `PriceSentinelCallback.sold()` | `true` |
| Callback contract SENT balance | `0` (position fully sold) |
| Owner WETH balance | `0.006896565408335675 WETH` |
| Deployer Base Sepolia ETH | `0.010965584987570629` (started `0.0660974232884778`) |
| Deployer Lasna lREACT | `1.0` (2 Lasna txs cost `0.1718312` lREACT) |
| Reactive contract lREACT | `1.9390523` of 2.0 |

Explorer links:

- Origin swap / pool: https://sepolia.basescan.org/address/0x256115941aDEfF7BdD708dbCfF51b13A0D7Aee63
- Reactive contract: https://lasna.reactscan.net/address/0x9C70747bcC8bfcaDa3Cab660E0563Cc6a9b82dCa
- Callback (SaleExecuted): https://sepolia.basescan.org/address/0x7CD4e76203DFd2c24AFd58DDFf4340f8416dACE0

## Deployment notes (what actually differed from the plan)

1. **`forge test` needed one fix.** `vm.getCode` / `deployCode("UniswapV3Factory.sol:UniswapV3Factory")`
   looks in `out/`, but the package shipped the pre-compiled solc-0.7.6 artifacts in
   `test-artifacts/`. Copied them into `out/` → 4/4 tests passed. No contract change.
2. **Nonce 3 was mandatory, as documented.** A dry-run at nonce 0 reverted: SENT landed at
   `0x9C70…` (token1), so the mint tried to pull **18.9 WETH** instead of 18.9 SENT.
   After burning to nonce 3, SENT = `0x0b19…` → token0. The deploy works only in that order.
3. **`sepolia.base.org` is flaky.** It intermittently fails with
   `received fatal alert: UnrecognisedName` (TLS). `FundDeployer` failed once on this;
   switched to `https://base-sepolia-rpc.publicnode.com` and resumed.
4. **Lasna RPC rate-limits.** `lasna-rpc.rnk.dev` returns sporadic `403` on
   `eth_feeHistory` / `eth_getBalance`. One `DeployReactive` fork came up incomplete
   (a `failed to get account` error mid-fork) and the constructor's `SYSTEM.subscribe()`
   reverted — a plain retry succeeded and the same call later returned `0x` from `eth_call`.
   Not a contract bug.
5. **The full 7-step script is not re-runnable.** `deploy.sh` assumes a fresh pass; after
   DeployPool any re-run would deploy a second SENT at a higher nonce and break token0.
   Recovery was done with a state-aware `resume.sh` that skips completed steps.
   Steps 2/4/5 are safe to repeat on their own.

## Still to do before submission

- [ ] Fill the address table in `README.md` (done in this repo copy).
- [ ] Push the repo to GitHub (public).
- [ ] Record the demo video (< 3 min): show the swap → Lasna react tx → `SaleExecuted`.
- [ ] Submit on DoraHacks with repo + addresses + the 3 loop tx hashes above.
