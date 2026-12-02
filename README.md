# Price Sentinel — a reactive stop-loss / take-profit sentinel

**Reactive Omni Buildathon — "Set It and Forget It" track**

Set a token, a threshold price and an amount once. A reactive contract
watches a Uniswap V3 pool on Base Sepolia for `Swap` events; when a swap
moves the price across your threshold, Reactive Network triggers a
callback on the destination contract, which sells the position for WETH
on-chain. No bots, no polling, no watching charts — the contract watches
24/7.

## The loop (origin event → Reactive → callback)

```
Base Sepolia:  Swap on SENT/WETH pool ──Swap event──▶
Lasna:         PriceSentinelReactive.react() — price crossed threshold?
               └─▶ SYSTEM.requestCallbackV_1_0() ──▶
Base Sepolia:  PriceSentinelCallback.executeSale() — sells SENT for WETH
               via pool.swap(), sends WETH to the owner
```

## Contracts

| Contract | Chain | Role |
| --- | --- | --- |
| `PriceSentinelReactive` | Reactive Lasna (5318007) | Subscribes to the pool's `Swap` events; compares `sqrtPriceX96` to the threshold; requests the callback. |
| `PriceSentinelCallback` | Base Sepolia (84532) | Holds the SENT position; on callback, sells it all for WETH through the pool and pays the owner. |
| `SentinelToken` (SENT) | Base Sepolia | Mintable test ERC20 — the asset being protected. No value; exists so the demo has a real pool. |
| `PoolSetup` | Base Sepolia | Deploy/demo helper only (seeds liquidity, runs trigger swaps). Not part of the product. |

### Deployed addresses

Live on Base Sepolia + Reactive Lasna (2026-12-02).

| Contract | Address |
| --- | --- |
| SENT | `0x0b19128D399124dE29a188127fabe3DE2D21AdDf` |
| Uniswap V3 pool (SENT/WETH, 0.3%) | `0x256115941aDEfF7BdD708dbCfF51b13A0D7Aee63` |
| PriceSentinelReactive (Lasna) | `0x9C70747bcC8bfcaDa3Cab660E0563Cc6a9b82dCa` |
| PriceSentinelCallback (Base Sepolia) | `0x7CD4e76203DFd2c24AFd58DDFf4340f8416dACE0` |
| PoolSetup (demo helper) | `0x1BA920dCAaF71F48690F5503516F35C0bBe69464` |

Deployed 2026-12-02 — full records (all tx hashes, verification) in `DEPLOYMENT.md`.

### Demo parameters (this deployment)

- Initial price: **1 SENT = 0.001 WETH** (`sqrtPriceX96 = 2505414483750479311864138015`)
- Stop-loss threshold: **0.0008 WETH per SENT** (−20%, `sqrtPriceX96 = 2240910838991445596749277529`)
- Position: **10 SENT** → sold for WETH when the price falls below the threshold
- Pool liquidity: ~19 SENT + ~0.0185 WETH (range ticks −76020…−61980, fee 0.3%)
- Sale slippage guard: 25% (owner-settable)

## How it works

1. **Watch.** `PriceSentinelReactive` subscribes (via the Reactive system
   contract `0x8888…8888`) to `Swap` events from the SENT/WETH pool on
   Base Sepolia. Every swap delivers its `sqrtPriceX96` to `react()`.
2. **Decide.** `react()` compares the observed price to the threshold
   (stored as a `sqrtPriceX96`, so the check is one integer comparison —
   no sqrt math on-chain). Below-threshold in stop-loss mode (or
   above-threshold in take-profit mode) fires exactly once.
3. **Act.** The reactive contract requests a callback to
   `PriceSentinelCallback.executeSale()` on Base Sepolia, passing the
   observed price. The callback contract authenticates the call with
   both guards from the Reactive docs — `onlyServiceProvider` (caller
   is the Base Sepolia callback proxy) and `onlyCallbackSender`
   (injected sender is the authorized reactive contract) — then sells
   the whole SENT position directly against the pool (`pool.swap` +
   `uniswapV3SwapCallback`, no router) and transfers the WETH proceeds
   to the owner. A 25% slippage band around the trigger price guards
   the sale.

## Reproduce the demo

Prerequisites: [Foundry](https://getfoundry.sh/) (`forge`, `cast`),
~0.3 Base Sepolia ETH on a **fresh testnet-only wallet** (see
"Funding"), and the deployer key as `PRIVATE_KEY`. Testnets only —
nothing here touches mainnet.

```bash
git clone <this repo> && cd <this repo>
forge build
forge test            # full local end-to-end test against a real V3 pool

export PRIVATE_KEY=0x...            # fresh testnet-only key, never a real wallet
export BASE_SEPOLIA_RPC=https://sepolia.base.org
export LASNA_RPC=https://lasna-rpc.rnk.dev/

# 0. lREACT for the deployer (needed to pay gas on Lasna at all)
forge script script/Deploy.s.sol:FundDeployer \
  --rpc-url $BASE_SEPOLIA_RPC --broadcast

# 1. Pool + liquidity (prints SENT, POOL, POOL_SETUP)
forge script script/Deploy.s.sol:DeployPool \
  --rpc-url $BASE_SEPOLIA_RPC --broadcast
export SENT=0x... POOL=0x... POOL_SETUP=0x...

# 2. Reactive contract on Lasna (prints REACTIVE)
forge script script/Deploy.s.sol:DeployReactive \
  --rpc-url $LASNA_RPC --broadcast
export REACTIVE=0x...

# 3. Callback contract + 10 SENT position on Base Sepolia (prints CALLBACK)
forge script script/Deploy.s.sol:DeployCallback \
  --rpc-url $BASE_SEPOLIA_RPC --broadcast
export CALLBACK=0x...

# 4. Link them (Lasna)
forge script script/Deploy.s.sol:LinkSentinel \
  --rpc-url $LASNA_RPC --broadcast

# 5. Fund the reactive contract with 10 lREACT (via the faucet)
forge script script/Deploy.s.sol:FundReactive \
  --rpc-url $BASE_SEPOLIA_RPC --broadcast

# 6. Trigger: sell SENT in 2-SENT chunks until the price crosses -20%
forge script script/Deploy.s.sol:TriggerDemo \
  --rpc-url $BASE_SEPOLIA_RPC --broadcast
```

Then watch the loop complete on the explorers:

- Origin event: the trigger `Swap` on the pool —
  https://sepolia.basescan.org/address/`$POOL`
- Reactive transaction: `PriceSentinelReactive` on Lasna —
  https://lasna.reactscan.net/address/`$REACTIVE`
- Callback: `SaleExecuted` on the callback contract —
  https://sepolia.basescan.org/address/`$CALLBACK`

The owner's WETH balance rises by the sale proceeds and the callback's
SENT balance goes to zero.

## Funding (testnet only)

| Need | Amount | Source |
| --- | --- | --- |
| Base Sepolia ETH (deployer) | ~0.06 ETH total | Coinbase CDP faucet, 0.0001 ETH per request, 0.1 ETH / 24 h cap (portal.cdp.coinbase.com) — see breakdown below |
| Base Sepolia ETH (pool WETH seed) | 0.02 ETH | Wrapped into WETH in step 1 (mint needs ~0.0185 WETH) |
| lREACT (deployer gas on Lasna) | 1 lREACT | Send 0.01 Base Sepolia ETH to the Lasna faucet `0x2afaFD298b23b62760711756088F75B7409f5967` (`request(address)`, step 0) |
| lREACT (reactive contract) | 2 lREACT | Same faucet, step 5 (1 ETH → 100 lREACT; never send > 5 ETH) |
| Base Sepolia ETH (callback gas reserve) | 0.005 ETH | Sent with the callback deployment (step 3) |
| Base Sepolia ETH (gas for all 7 scripts) | ~0.005 ETH | Gas margin; Base Sepolia gas is very low, ~4M gas total even at 1 gwei is 0.004 ETH |

## Tests

`forge test` runs the full loop locally against the **real** Uniswap V3
factory/pool (v3-core artifacts, compiled with solc 0.7.6 — see
`test-artifacts/`; the test itself is 0.8.29 and deploys the factory
from its artifact because the two solc versions can't mix in one file):

> On a clean checkout run **`./setup-test.sh`** first (it builds, then
> stages `test-artifacts/*` into `out/`). `deployCode(...)` resolves from
> `out/`, so a bare `forge test` fails with
> `vm.getCode: no matching artifact found`.

- `testFullLoop_StopLossFiresAndSells` — pool → liquidity → deploy →
  fund → sell price below threshold → feed every Swap log to `react()`
  → exactly one callback requested → deliver it as the proxy → position
  sold, WETH paid to owner. (Local run: 8 SENT of trigger sells move
  the price below threshold; the 10 SENT position sells for ~0.0069 WETH.)
- `testNoTrigger_AboveThresholdDoesNothing` — a small swap above the
  threshold fires nothing.
- `testCallbackRejectsForgedCalls` — direct calls and wrong-sender
  callbacks revert.
- `testReactRejectsNonSystemCallers` — anyone but the system contract
  calling `react()` reverts.

## Design notes & limits

- **Why a self-created pool.** Base Sepolia has no liquid pool for an
  asset we can hold a position in, so the demo deploys its own SENT
  token and a real Uniswap V3 SENT/WETH pool. The reactive pattern is
  identical to watching any pool — same event, same decoding, same
  callback — and the sale is a real swap against real pool liquidity.
- **Why the sale uses `pool.swap` directly.** The Base Sepolia router
  deployment is the older V3 router whose `exactInputSingle` layout
  differs from SwapRouter02; calling the pool directly removes that
  ambiguity and the sale still settles against the same pool.
- **Slippage guard.** Testnet pools are thin, so selling a whole
  position moves the price a lot. The 25% band (owner-settable via
  `setSlippageBps`, max 90%) lets the demo sale complete while still
  blocking absurd fills. On a deep mainnet pool it would be tightened.
- **One-shot.** The sentinel fires once per arming (`triggered` flag);
  the owner can `rearm()` the reactive contract and `resetSold()` the
  callback for a re-run after re-funding the position.
- **No oracle.** The price comes straight from the pool's `Swap`
  events — the point of the exercise is that Reactive replaces the
  off-chain bot that would normally watch the pool.

## Links

- Reactive docs: https://dev.reactive.network/ (pattern followed:
  `AbstractReactive` + `SYSTEM.subscribe` + `react() onlySystem` +
  `requestCallbackV_1_0`; `AbstractCallback` + `onlyServiceProvider` +
  `onlyCallbackSender`)
- Reactive Omni Buildathon: https://dorahacks.io/hackathon/reactive-omni-buildathon
- Uniswap V3 Base Sepolia addresses: https://developers.uniswap.org/docs/protocols/v3/deployments/v3-base-deployments
