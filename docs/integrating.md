# Integrating PriorityFeeTax

## From Solidity

The hook is constructed with the chain's `PoolManager` (`new PriorityFeeTaxHook{salt: salt}(poolManager)`), at an address carrying the `0x1080` bits, and the pool key's `fee` must be `LPFeeLibrary.DYNAMIC_FEE_FLAG`.

```solidity
import {PriorityFeeTaxHook} from "priority-fee-tax/src/hooks/PriorityFeeTaxHook.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

PoolKey memory key = PoolKey({
    currency0: currencyA,          // must sort below currency1
    currency1: currencyB,
    fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
    tickSpacing: 60,
    hooks: IHooks(address(hook))
});

hook.configure(key, PriorityFeeTaxHook.Config({baseFee: 500, maxSurcharge: 9_500, halfPriorityWei: 1 gwei}));
poolManager.initialize(key, startingSqrtPriceX96);
```

## From TypeScript

`@hookforge/sdk` is not published to npm. Build it from a clone of [HookForge](https://github.com/nirholas/hookforge) (`npm run build -w @hookforge/registry -w @hookforge/sdk`).

```ts
import {getHook, hookAddress, poolKeyFor, poolId} from "@hookforge/sdk";

const hook = getHook("priority-fee-tax");
const address = hookAddress("priority-fee-tax", 8453);              // Base
const key = poolKeyFor({
  hook: address,
  currencyA: USDC,
  currencyB: WETH,
  tickSpacing: 60,
  dynamicFee: true,
});
console.log(poolId(key));
```

## Identifying the hook from an address

Any caller holding only a hook address can find out what it is, without a registry:

```solidity
IHookMetadata(hookAddress).hookName();   // "PriorityFeeTax"
IHookMetadata(hookAddress).specURI();    // points at hook.json
```

The permission bits are in the address itself, so a caller can also decode what the hook participates in with no call at all:

```ts
import {permissionsOf} from "@hookforge/sdk";
permissionsOf(address);
```

## Things that will bite you

- **The pool must be initialized with the dynamic-fee flag.** The hook reverts at `afterInitialize` otherwise. This is the single most common integration failure.
- **Configure before you initialize.** The parameters are fixed for the pool's lifetime, and a pool the hook was never configured for cannot be created at all.
- **Configure and initialize in one transaction.** Until the pool exists, anyone can call `configure` again for the same key and replace the terms.
- **Anyone can configure a key that has no pool yet.** If someone front-runs your configuration with terms you did not want, pick a different `tickSpacing` and configure that instead. It is a different pool id and it costs them their gas.
- **Deterministic addresses are not deployments.** An address published before a deploy is where the hook *will* be. There is no code at it until the deploy runs.

More at https://priority-fee-tax.pages.dev.
