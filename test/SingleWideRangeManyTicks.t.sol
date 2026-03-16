// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Test.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "v4-core/src/libraries/SqrtPriceMath.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";

import {EqualSwapHarness} from "./shared/EqualSwapHarness.sol";

contract SingleWideRangeManyTicksTest is EqualSwapHarness {
    int24 internal constant LOWER_TICK = -46080; // about price 0.009974
    int24 internal constant UPPER_TICK = 46080; // about price 100.260281
    int24 internal constant START_TICK = 45960; // about price 99.064407
    uint256 internal constant LIQUIDITY_SCALE = 1e18;

    function _startingPriceX96() internal pure override returns (uint160) {
        return TickMath.getSqrtPriceAtTick(START_TICK);
    }

    /// @dev Add a single wide position and size its liquidity so the equal-swap solution
    ///      lands at the lower boundary, forcing the swap through essentially the full range.
    function _seedLiquidity() internal override {
        _addLiquidity(LOWER_TICK, UPPER_TICK, _liquidityToReachLowerBound());
    }

    function _liquidityToReachLowerBound() internal pure returns (uint256 liquidityAmount) {
        uint160 sqrtLowerX96 = TickMath.getSqrtPriceAtTick(LOWER_TICK);
        uint160 sqrtStartX96 = TickMath.getSqrtPriceAtTick(START_TICK);

        uint256 netInputPerScale =
            SqrtPriceMath.getAmount0Delta(sqrtLowerX96, sqrtStartX96, uint128(LIQUIDITY_SCALE), true);
        uint256 grossInputPerScale = FullMath.mulDivRoundingUp(netInputPerScale, 1e6, 1e6 - FEE);
        uint256 amountOutPerScale =
            SqrtPriceMath.getAmount1Delta(sqrtLowerX96, sqrtStartX96, uint128(LIQUIDITY_SCALE), false);

        liquidityAmount =
            FullMath.mulDiv(_swapperInitialToken0Amount(), LIQUIDITY_SCALE, grossInputPerScale + amountOutPerScale);
        // Bias slightly upward so the equal point sits just inside the final segment instead of
        // exhausting the only position and dropping to the absolute price floor.
        liquidityAmount = FullMath.mulDivRoundingUp(liquidityAmount, 1001, 1000);
    }

    function test_binarySearch_equalAmounts() public {
        (uint256 token0BalanceBefore, uint256 token1BalanceBefore) = _walletBalances();
        uint256 startingAmount = token0BalanceBefore;
        assertEq(token1BalanceBefore, 0, "swapper wallet should begin with only token0");

        (uint256 swapAmount, uint256 iterations,) = findEqualSwapAmountWithStats(startingAmount);
        (uint256 benchmarkSwapAmount, uint256 benchmarkIterations, uint256 benchmarkGasUsed) =
            findEqualSwapAmountBenchmark(startingAmount);

        assertEq(benchmarkSwapAmount, swapAmount, "quiet benchmark path diverged from verbose search");
        assertEq(benchmarkIterations, iterations, "quiet benchmark path used different iteration count");

        uint256 remainingA = startingAmount - swapAmount;
        _assertBinarySearchExecution(startingAmount, swapAmount, remainingA, iterations, benchmarkGasUsed);
    }

    function test_analyticSolver_equalAmounts() public {
        (uint256 token0BalanceBefore, uint256 token1BalanceBefore) = _walletBalances();
        uint256 startingAmount = token0BalanceBefore;
        assertEq(token1BalanceBefore, 0, "swapper wallet should begin with only token0");

        (uint256 swapAmountBinary,, uint256 binaryGasUsed) = findEqualSwapAmountBenchmark(startingAmount);
        (uint256 swapAmountAnalytic, uint256 ticksCrossed, uint256 analyticGasUsed) =
            findEqualSwapAmountAnalyticWithStats(startingAmount);

        {
            (uint256 binaryOut,,) = _simulateSwap(swapAmountBinary, true);
            (uint256 analyticOut, uint160 analyticSqrtPriceAfter, int24 analyticTickAfter) =
                _simulateSwap(swapAmountAnalytic, true);

            uint256 binaryResidual = _absDiff(startingAmount - swapAmountBinary, binaryOut);
            uint256 analyticResidual = _absDiff(startingAmount - swapAmountAnalytic, analyticOut);

            console2.log("--- Analytic Solver Result ---");
            console2.log("Binary swap amount:", swapAmountBinary);
            console2.log("Binary residual:", binaryResidual);
            console2.log("Binary gas used:", binaryGasUsed);
            console2.log("Analytic swap amount:", swapAmountAnalytic);
            console2.log("Analytic residual:", analyticResidual);
            console2.log("Analytic ticks crossed:", ticksCrossed);
            console2.log("Analytic gas used:", analyticGasUsed);
            console2.log("Analytic sqrtPriceX96 after:", analyticSqrtPriceAfter);
            console2.log("Analytic tick after:", analyticTickAfter);

            assertLe(analyticResidual, binaryResidual + 1, "analytic solver should match or beat binary residual");
            assertLt(analyticGasUsed, binaryGasUsed, "analytic solver should beat binary-search gas");
            assertLe(analyticTickAfter, LOWER_TICK + TICK_SPACING, "equal-swap should land near the lower bound tick");
        }

        {
            uint256 expectedRemaining = startingAmount - swapAmountAnalytic;
            _assertWalletEqualAfterSwap(swapAmountAnalytic, expectedRemaining);
        }
    }

    function _logBinarySearchExecution(
        uint256 startingAmount,
        uint256 swapAmount,
        uint256 remainingA,
        uint256 amountOut,
        uint160 sqrtPriceAfter,
        int24 tickAfter,
        uint256 iterations,
        uint256 benchmarkGasUsed
    ) internal pure override {
        console2.log("--- Binary Search Result ---");
        console2.log("Starting token0:", startingAmount);
        console2.log("Swap amount:", swapAmount);
        console2.log("Modeled remaining token0:", remainingA);
        console2.log("Modeled received token1:", amountOut);
        console2.log("Modeled difference:", _absDiff(remainingA, amountOut));
        console2.log("sqrtPriceX96 after:", sqrtPriceAfter);
        console2.log("Tick after:", tickAfter);
        console2.log("Binary search iterations:", iterations);
        console2.log("Binary search gas used (quiet benchmark):", benchmarkGasUsed);
    }
}
