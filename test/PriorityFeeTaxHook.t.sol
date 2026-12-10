// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";

import {ForgeTest} from "./utils/ForgeTest.sol";
import {PriorityFeeTaxHook} from "src/hooks/PriorityFeeTaxHook.sol";
import {PoolConfigurable} from "src/base/PoolConfigurable.sol";

contract PriorityFeeTaxHookTest is ForgeTest {
    PriorityFeeTaxHook internal hook;
    PoolKey internal poolKey;
    PoolId internal poolId;

    uint24 internal constant BASE_FEE = 500; // 0.05%
    uint24 internal constant MAX_SURCHARGE = 9500; // up to 1.00% in total
    uint128 internal constant HALF_PRIORITY = 1 gwei;

    uint256 internal constant BASE_FEE_WEI = 1 gwei;

    function setUp() public {
        setUpForge();

        hook = PriorityFeeTaxHook(
            deployHookTo(
                "src/hooks/PriorityFeeTaxHook.sol:PriorityFeeTaxHook",
                uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG),
                abi.encode(address(manager))
            )
        );

        poolKey = PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 60, IHooks(address(hook)));
        poolId = poolKey.toId();

        hook.configure(poolKey, PriorityFeeTaxHook.Config(BASE_FEE, MAX_SURCHARGE, HALF_PRIORITY));
        manager.initialize(poolKey, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(poolKey, LIQUIDITY_PARAMS, ZERO_BYTES);

        vm.fee(BASE_FEE_WEI);
    }

    function test_metadata() public view {
        assertMetadata(address(hook), "PriorityFeeTax");
    }

    function test_initialize_withoutConfiguration_reverts() public {
        PoolKey memory unconfigured =
            PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 120, IHooks(address(hook)));

        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(hook),
                IHooks.afterInitialize.selector,
                abi.encodeWithSelector(PoolConfigurable.PoolNotConfigured.selector),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        manager.initialize(unconfigured, SQRT_PRICE_1_1);
    }

    function test_configure_zeroHalfPriority_reverts() public {
        PoolKey memory other = PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 120, IHooks(address(hook)));
        vm.expectRevert(PriorityFeeTaxHook.InvalidHalfPriority.selector);
        hook.configure(other, PriorityFeeTaxHook.Config(BASE_FEE, MAX_SURCHARGE, 0));
    }

    function test_noPriorityFee_paysBaseFee() public {
        vm.txGasPrice(BASE_FEE_WEI);
        assertEq(hook.currentPriorityFee(), 0);
        assertEq(hook.quoteFee(poolId), BASE_FEE);

        vm.expectEmit(true, false, false, true, address(hook));
        emit PriorityFeeTaxHook.PriorityPriced(poolId, 0, BASE_FEE);
        swap(poolKey, true, -1e15, ZERO_BYTES);
    }

    function test_halfPriority_paysHalfTheSurcharge() public {
        vm.txGasPrice(BASE_FEE_WEI + HALF_PRIORITY);
        assertEq(hook.currentPriorityFee(), HALF_PRIORITY);
        assertEq(hook.quoteFee(poolId), BASE_FEE + MAX_SURCHARGE / 2);

        vm.expectEmit(true, false, false, true, address(hook));
        emit PriorityFeeTaxHook.PriorityPriced(poolId, HALF_PRIORITY, BASE_FEE + MAX_SURCHARGE / 2);
        swap(poolKey, true, -1e15, ZERO_BYTES);
    }

    function test_racingCostsMoreThanWaiting() public {
        uint256 patient = _amountOutAtPriority(0);
        uint256 racing = _amountOutAtPriority(5 gwei);
        assertLt(racing, patient, "bidding for position must cost the trader more");
    }

    function test_surchargeIsCapped() public {
        vm.txGasPrice(BASE_FEE_WEI + 10_000 gwei);
        uint24 fee = hook.quoteFee(poolId);
        assertLt(fee, BASE_FEE + MAX_SURCHARGE);
        assertGt(fee, BASE_FEE + MAX_SURCHARGE - 20);
    }

    function testFuzz_feeIsMonotoneAndBounded(uint56 priority) public {
        vm.txGasPrice(BASE_FEE_WEI + priority);
        uint24 fee = hook.quoteFee(poolId);
        assertGe(fee, BASE_FEE);
        assertLe(fee, BASE_FEE + MAX_SURCHARGE);
    }

    function testFuzz_higherBidNeverPaysLess(uint56 a, uint56 b) public {
        vm.assume(a < b);

        vm.txGasPrice(BASE_FEE_WEI + a);
        uint24 feeA = hook.quoteFee(poolId);
        vm.txGasPrice(BASE_FEE_WEI + b);
        uint24 feeB = hook.quoteFee(poolId);

        assertGe(feeB, feeA);
    }

    /// @dev Configures a fresh pool with any parameters `configure` accepts and returns its id.
    function _anyConfig(uint24 baseFee, uint24 maxSurcharge, uint128 halfPriority, int24 spacing)
        internal
        returns (PoolId id, PriorityFeeTaxHook.Config memory cfg)
    {
        baseFee = uint24(bound(baseFee, 0, 1_000_000));
        maxSurcharge = uint24(bound(maxSurcharge, 0, 1_000_000 - baseFee));
        halfPriority = uint128(bound(halfPriority, 1, type(uint128).max));
        cfg = PriorityFeeTaxHook.Config(baseFee, maxSurcharge, halfPriority);
        PoolKey memory key = PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, spacing, IHooks(address(hook)));
        hook.configure(key, cfg);
        id = key.toId();
    }

    /// @dev `feeAtPriority` is a public quote that takes any `uint256` bid, so the curve has to hold over the whole
    /// domain, not only over bids a block producer would see: bounded by `[baseFee, baseFee + maxSurcharge]` and
    /// never lower for a higher bid, under every configuration `configure` accepts.
    function testFuzz_anyConfigAnyBidStaysInsideTheCurveAndIsMonotone(
        uint24 baseFee,
        uint24 maxSurcharge,
        uint128 halfPriority,
        uint256 a,
        uint256 b
    ) public {
        (PoolId id, PriorityFeeTaxHook.Config memory cfg) = _anyConfig(baseFee, maxSurcharge, halfPriority, 61);
        if (a > b) (a, b) = (b, a);

        uint24 feeA = hook.feeAtPriority(id, a);
        uint24 feeB = hook.feeAtPriority(id, b);
        assertGe(feeA, cfg.baseFee, "below the base fee");
        assertLe(feeB, uint256(cfg.baseFee) + cfg.maxSurcharge, "above base + surcharge");
        assertGe(feeB, feeA, "a higher bid paid less");
        if (a == 0) assertEq(feeA, cfg.baseFee, "a zero bid must pay exactly the base fee");
    }

    function test_anAstronomicalBidPaysTheCapNotLess() public view {
        uint24 atHalf = hook.feeAtPriority(poolId, HALF_PRIORITY);
        assertGe(hook.feeAtPriority(poolId, type(uint256).max), atHalf, "an overflowing bid paid less than half");
        assertGe(hook.feeAtPriority(poolId, 2 ** 250), atHalf, "an overflowing bid paid less than half");
    }

    /// @dev The preview and the live swap fee are one function under every configuration, not just the default.
    function testFuzz_anyConfigPreviewMatchesTheLiveQuote(
        uint24 baseFee,
        uint24 maxSurcharge,
        uint128 halfPriority,
        uint56 bid
    ) public {
        (PoolId id,) = _anyConfig(baseFee, maxSurcharge, halfPriority, 62);
        vm.txGasPrice(BASE_FEE_WEI + bid);
        assertEq(hook.feeAtPriority(id, bid), hook.quoteFee(id), "preview must match the live quote");
    }

    function _amountOutAtPriority(uint256 priority) internal returns (uint256 out) {
        uint256 snapshot = vm.snapshotState();
        vm.txGasPrice(BASE_FEE_WEI + priority);
        out = uint256(uint128(swap(poolKey, true, -1e15, ZERO_BYTES).amount1()));
        vm.revertToState(snapshot);
    }

    function test_theParameterisedPreviewAgreesWithTheLiveQuote() public {
        for (uint256 bid = 0; bid <= 40 gwei; bid += 5 gwei) {
            vm.txGasPrice(BASE_FEE_WEI + bid);
            assertEq(hook.feeAtPriority(poolId, bid), hook.quoteFee(poolId), "preview must match the live quote");
        }
    }
}
