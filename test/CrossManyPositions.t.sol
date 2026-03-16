// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Test.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "v4-core/src/libraries/SqrtPriceMath.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";

import {EqualSwapHarness} from "./shared/EqualSwapHarness.sol";

contract CrossManyPositionsTest is EqualSwapHarness {
    int24 internal constant LOWER_TICK = -46080; // about price 0.009974
    int24 internal constant UPPER_TICK = 46080; // about price 100.260281
    int24 internal constant START_TICK = 45960; // about price 99.064407
    int24 internal constant LOWER_STEP = 900; // about a 9.42% price change per lower bound

    uint256 internal constant LIQUIDITY_SCALE = 1e18;
    uint256 internal constant EXTRA_WEIGHT_DIVISOR = 1000;

    function _startingPriceX96() internal pure override returns (uint160) {
        return TickMath.getSqrtPriceAtTick(START_TICK);
    }

    /// @dev Seed 100 positions with the same upper bound and staggered lower bounds
    ///      so the swap travels from the same start tick to nearly the same lower tick
    ///      while crossing many initialized lower ticks.
    function _seedLiquidity() internal override {
        uint256 baseLiquidity = _baseLiquidityForTarget();

        for (uint256 i = 0; i < 100; i++) {
            int24 lower = LOWER_TICK + int24(int256(i) * int256(LOWER_STEP));
            uint256 liquidityAmount = i == 0 ? baseLiquidity : baseLiquidity / EXTRA_WEIGHT_DIVISOR;
            _addLiquidity(lower, UPPER_TICK, liquidityAmount);
        }
    }

    function _baseLiquidityForTarget() internal pure returns (uint256 baseLiquidity) {
        uint256 baseContributionPerScale = _contributionToLowerBound(LOWER_TICK, LIQUIDITY_SCALE);
        uint256 extrasContributionPerScale;

        for (uint256 i = 1; i < 100; i++) {
            int24 lower = LOWER_TICK + int24(int256(i) * int256(LOWER_STEP));
            extrasContributionPerScale += _contributionToLowerBound(lower, LIQUIDITY_SCALE);
        }

        uint256 totalContributionPerScale =
            baseContributionPerScale + (extrasContributionPerScale / EXTRA_WEIGHT_DIVISOR);
        baseLiquidity = FullMath.mulDiv(_swapperInitialToken0Amount(), LIQUIDITY_SCALE, totalContributionPerScale);
        // Bias slightly upward to keep the equal point just inside the last active segment.
        baseLiquidity = FullMath.mulDivRoundingUp(baseLiquidity, 1001, 1000);
    }

    function _contributionToLowerBound(int24 lowerTick, uint256 liquidityAmount) internal pure returns (uint256) {
        uint160 sqrtLowerX96 = TickMath.getSqrtPriceAtTick(lowerTick);
        uint160 sqrtStartX96 = TickMath.getSqrtPriceAtTick(START_TICK);

        uint256 netInput = SqrtPriceMath.getAmount0Delta(sqrtLowerX96, sqrtStartX96, uint128(liquidityAmount), true);
        uint256 grossInput = FullMath.mulDivRoundingUp(netInput, 1e6, 1e6 - FEE);
        uint256 amountOut = SqrtPriceMath.getAmount1Delta(sqrtLowerX96, sqrtStartX96, uint128(liquidityAmount), false);
        return grossInput + amountOut;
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

            assertLe(
                analyticResidual, binaryResidual + 2, "analytic solver should stay within 2 wei of binary residual"
            );
            assertLt(analyticGasUsed, binaryGasUsed, "analytic solver should beat binary-search gas");
            assertLe(analyticTickAfter, LOWER_TICK + TICK_SPACING, "equal-swap should land near the target lower tick");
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
