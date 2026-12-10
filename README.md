# PriorityFeeTax

PriorityFeeTax is a Uniswap v4 dynamic-fee hook that reads the priority fee a swap transaction pays (gas price minus base fee) and adds a surcharge to the pool's LP fee that rises with it along a saturating curve.

**Unaudited.** No third party has reviewed this code. This repository publishes no deployed address: the deterministic addresses in `hook.json` have no code at them, so you mine a salt and deploy your own copy.

- **Site:** https://priority-fee-tax.pages.dev
- **Catalogue:** https://hookforge.pages.dev
- **Contract:** [`src/hooks/PriorityFeeTaxHook.sol`](src/hooks/PriorityFeeTaxHook.sol)
- **Licence:** Apache-2.0

## What it does

| | |
| --- | --- |
| Callbacks | `afterInitialize`, `beforeSwap` (2 of 14) |
| Address mask | `0x1080` (`AFTER_INITIALIZE` 1<<12, `BEFORE_SWAP` 1<<7) |
| Fee | Dynamic. Each swap pays `baseFee + maxSurcharge * priority / (priority + halfPriorityWei)`, capped at the 100% protocol maximum, where `priority = tx.gasprice - block.basefee` in wei per gas (0 if the gas price is not above the base fee). The pool must be created with `LPFeeLibrary.DYNAMIC_FEE_FLAG`. |
| Where the fee goes | To in-range liquidity providers. It is an LP fee override: the hook takes none and no return-delta flag is set. |
| Funds | None held. The hook has no per-swap state at all, only each pool's three parameters. |
| Pools served | Any number. Each pool key is configured separately. |
| Admin | None. No owner, no pause, no upgrade path. |

## What it does not do

- It does not detect who is searching. It prices the priority fee a transaction attached, nothing else, so a low bid pays little.
- It does not see payment to the block builder that is not part of the gas price, such as a direct transfer to `block.coinbase` inside a bundle. Such a swap pays `baseFee`.
- It does not charge anything extra on a chain where the priority fee is normally zero. There the swap pays `baseFee` only. The contract's notes name Arbitrum One as such a chain and recommend `ArbTaxDecay` there.
- It does not keep any state per swap and does not look at swap size, volatility or price.
- It does not take any of the fee for itself.
- It does not allow the three parameters to change once the pool exists.
- It does not work on a static-fee pool: initialization is rejected with `NotDynamicFee`.

## How it works

Position in a block is worth something only to flow that is racing: an arbitrageur closing a gap against a centralized venue, a liquidator, a sandwicher. A person swapping a hundred dollars of one token for another does not care whether they land at index 3 or index 30, and does not bid for it. So the priority fee a transaction attaches is a revealed measure of how much the trade is worth to the trader beyond the trade itself, and that surplus is value the pool's liquidity providers are the counterparty to.

basefee`, the priority fee per unit of gas actually paid, and adds a surcharge along a saturating curve: surcharge(priority) = maxSurcharge * priority / (priority + halfPriority) At `priority == halfPriority` the swap pays half the cap. The surcharge is an LP fee, so it goes to in-range liquidity; the hook takes nothing and holds nothing. The trader cannot dodge it by bidding low, because bidding low is exactly the concession the hook is asking for: a searcher who drops their priority fee to avoid the surcharge loses the race that made the trade profitable.

That is the point. The hook prices the option to be early rather than trying to detect who is early. Prior art: fee mechanisms keyed on realized volatility, on price movement and on swap size are all well covered.

The idea that priority fees reveal flow toxicity is discussed in the ordering-fee literature and in Uniswap's own research on priority-ordering auctions, but the surcharge itself has been implemented at the sequencer or the router, never inside the pool where the liquidity providers who bear the cost can be paid directly. Chain support, stated plainly. This works where there is a real priority-fee market: Ethereum, Base, Unichain, Optimism, Blast and other OP-stack chains.

On Arbitrum One transactions are ordered first-come-first-served and the priority fee is normally zero, so on that chain the hook charges `baseFee` and nothing more. It is safe there, it is simply inert, and a pool on Arbitrum should use {ArbTaxDecayHook} instead.

## Prior art

Fee mechanisms keyed on realized volatility, on price movement and on swap size are all well covered. That priority fees reveal flow toxicity is discussed in the ordering-fee literature and in Uniswap research on priority-ordering auctions, but the surcharge has only ever been implemented at the sequencer or the router, never inside the pool where the liquidity providers who bear the cost can be paid directly.

## Where it does not help

Needs a real priority-fee market. On Arbitrum One, where ordering is first-come-first-served and the priority fee is normally zero, the hook is safe but inert and a pool there should use ArbTaxDecay instead.

## Using it

The constructor takes one argument, the chain's Uniswap v4 `PoolManager`. The address must carry the `0x1080` permission bits, so it is deployed with a mined CREATE2 salt (`script/Deploy.s.sol` mines it and resolves the `PoolManager` from the chain id).

Uniswap v4 removed `hookData` from `initialize`, so per-pool parameters arrive out of band. Call `configure` for a pool key whose pool does not exist yet, then initialize. Once the pool exists the terms are final. Until then anyone can call `configure` again for the same key and replace them, so configure and initialize in one transaction (or read `configOf` right before you initialize).

```solidity
PriorityFeeTaxHook hook = new PriorityFeeTaxHook{salt: salt}(poolManager);

hook.configure(
    key, // key.fee must be LPFeeLibrary.DYNAMIC_FEE_FLAG and key.hooks the hook
    PriorityFeeTaxHook.Config({
        baseFee: 500,            // 0.05% for a swap that paid no priority fee
        maxSurcharge: 9_500,     // up to 1.00% in total as the priority fee grows
        halfPriorityWei: 1 gwei  // a 1 gwei priority fee pays half the surcharge
    })
);

poolManager.initialize(key, startingSqrtPriceX96);
```

With those terms a swap bidding 1 gwei of priority pays 0.525% (500 + 4,750 hundredths of a bip). Read the schedule with `feeAtPriority(id, priorityWei)`, the fee the current transaction would pay with `quoteFee(id)`, and the live priority fee with `currentPriorityFee()`. Each swap emits `PriorityPriced`.

### Parameters

| Parameter | Type | Units |
| --- | --- | --- |
| `baseFee` | `uint24` | hundredths of a bip (`3000` = 0.30%), the fee at zero priority |
| `maxSurcharge` | `uint24` | hundredths of a bip, approached as the priority fee grows. `baseFee + maxSurcharge` must stay at or below 1,000,000 |
| `halfPriorityWei` | `uint128` | wei per gas at which half of `maxSurcharge` applies. Not zero |

## What it reverts with

| Error | Meaning |
| --- | --- |
| `FeeTooLarge(uint24)` | A fee was configured above the protocol maximum of 100%. |
| `InvalidHalfPriority()` | `halfPriorityWei` was zero, which would make every non-zero priority fee pay the full surcharge. |
| `NotDynamicFee()` | The hook was attempted to be initialized with a non-dynamic fee. |
| `PoolAlreadyInitialized()` | The pool already exists, so its configuration is final. |
| `PoolNotConfigured()` | The pool was initialized without a configuration for this hook. |
| `SurchargeTooLarge()` | `baseFee + maxSurcharge` must leave room under the 100% protocol maximum. |

## The callbacks it claims

Uniswap v4 reads a hook's permissions from the low fourteen bits of its own address, which is why deploying one means mining a CREATE2 salt. This hook claims 2 of the fourteen:

- `afterInitialize`
- `beforeSwap`

Mask: `0x1080`, so every deployment of this hook has an address ending in those bits.

## It says what it is, on-chain

Every hook in this family implements `IHookMetadata`: four view functions that let an indexer, a wallet, a router or an agent identify a hook from its address alone, with no registry in the loop.

```bash
cast call $HOOK "hookName()(string)"    # PriorityFeeTax
cast call $HOOK "hookVersion()(string)" # 1.0.0
cast call $HOOK "specURI()(string)"     # the machine-readable manifest
cast call $HOOK "hookTags()(string[])"  # mev, dynamic-fee, order-flow, oracle-free
```

The manifest this repository ships as [`hook.json`](hook.json) is what `specURI()` points at.

## Build and test

```bash
git clone --recurse-submodules https://github.com/nirholas/priority-fee-tax
cd priority-fee-tax
forge build
forge test
```

Solidity 0.8.26, EVM version `cancun` (Uniswap v4 requires transient storage). The tests were run with Foundry 1.10.1.

## Deploy

```bash
# Dry run: mines the salt and prints the address without sending anything.
forge script script/Deploy.s.sol --rpc-url $RPC_URL

# For real.
forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --verify
```

Needs `PRIVATE_KEY` in the environment and a funded deployer on the target chain. See [`docs/deploying.md`](docs/deploying.md).

## Status

**Unaudited.** The hook extends OpenZeppelin's `BaseHook` from the `uniswap-hooks` library and is tested against a real `PoolManager`. No third party has reviewed it. Read "where it does not help" above before putting money behind it.

Not affiliated with Uniswap Labs.

## FAQ

### What is PriorityFeeTax?

A Uniswap v4 hook (`PriorityFeeTaxHook`) that overrides the pool's LP fee on every swap. The fee depends on the priority fee the swap transaction paid, so flow that pays to be early pays the pool more.

### How is the fee computed?

`fee = baseFee + maxSurcharge * priority / (priority + halfPriorityWei)`, with `priority = tx.gasprice - block.basefee` in wei per gas. A swap that paid no priority fee pays `baseFee`. At `priority == halfPriorityWei` it pays half the surcharge, and the surcharge approaches `maxSurcharge` without exceeding it.

### Why charge by priority fee?

The priority fee is what a transaction pays for its place in the block. Ordinary swaps rarely bid for position, while a trade that is worth more because it is early (arbitrage, liquidation, sandwiching) does. The hook prices that bid instead of trying to detect who is early, and the extra fee goes to the liquidity providers who take the other side.

### Can a searcher avoid the surcharge?

By bidding less priority fee, which costs them position in the block. The hook only reads the gas price, so a payment to the block builder made another way, for example a direct transfer to `block.coinbase`, is not counted and that swap pays `baseFee`.

### Does it work on every chain?

It needs a chain where transactions actually pay a priority fee. Where the priority fee is normally zero the hook charges `baseFee` and nothing more. The contract's notes name Arbitrum One as such a chain and point to the `ArbTaxDecay` hook there. The contract lists Base, Unichain, Ethereum, Optimism and Robinhood Chain as its target chains.

### Does the hook keep any of the fee?

No. The override sets the pool's LP fee, which is paid to in-range liquidity. The hook sets no return-delta flag and holds no tokens.

### Why does the pool have to use a dynamic fee?

Only a pool created with `LPFeeLibrary.DYNAMIC_FEE_FLAG` lets a hook set the fee per swap. The hook rejects other pools at initialization with `NotDynamicFee`.

### Can the parameters change after the pool exists?

No. `configure` reverts with `PoolAlreadyInitialized` once the pool exists. Before that it has no one-shot guard, so anyone can call it again for the same key and overwrite the terms: configure and initialize in one transaction.

### Which permission bits does it need, and is it deployed or audited?

`afterInitialize` and `beforeSwap`: mask `0x1080`. It is unaudited and this repository lists no live deployment. `forge test` runs the hook's tests (including fuzz tests that the fee is monotone and bounded), and `script/Deploy.s.sol` takes only the `PoolManager` for the current chain.

<!-- three.ws:growth -->
## More from the same author

- [All repositories by nirholas](https://github.com/nirholas/nirholas#readme): the full catalog, grouped by topic
- [three.ws](https://three.ws): the platform for 3D AI agents with Solana wallets, a skill marketplace and x402 payments
- Questions or ideas: [open an issue](https://github.com/nirholas/priority-fee-tax/issues) or [start a discussion](https://github.com/nirholas/priority-fee-tax/discussions)

<!-- /three.ws:growth -->

<!-- nirholas:watermark -->

---

<p align="center">
  Built by <a href="https://github.com/nirholas"><b>nirholas</b></a> · <a href="https://x.com/nichxbt">@nichxbt</a> · <a href="https://github.com/nirholas">github.com/nirholas</a>
</p>

<!-- /nirholas:watermark -->
