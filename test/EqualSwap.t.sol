// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Test.sol";
import {EqualSwapHarness} from "./shared/EqualSwapHarness.sol";

contract EqualSwapTest is EqualSwapHarness {
    /// @dev Add liquidity at several ranges to make the pool realistic.
    ///      This creates tick crossings that your algorithm needs to handle.
    function _seedLiquidity() internal override {
        // Tight range around current price (high concentration)
        _addLiquidity(-120, 120, 10_000 ether);

        // Medium range
        _addLiquidity(-600, 600, 5_000 ether);

        // Wide range
        _addLiquidity(-6000, 6000, 2_000 ether);
    }

    // ========================================================================
    // TESTS
    // ========================================================================

    function test_binarySearch_equalAmounts() public {
        (uint256 token0BalanceBefore, uint256 token1BalanceBefore) = _walletBalances();
        uint256 startingAmount = token0BalanceBefore;
        assertEq(token1BalanceBefore, 0, "swapper wallet should begin with only token0");

        (uint256 swapAmount, uint256 iterations,) =
            findEqualSwapAmountWithStats(startingAmount);
        (uint256 benchmarkSwapAmount, uint256 benchmarkIterations, uint256 benchmarkGasUsed) =
            findEqualSwapAmountBenchmark(startingAmount);

        assertEq(benchmarkSwapAmount, swapAmount, "quiet benchmark path diverged from verbose search");
        assertEq(benchmarkIterations, iterations, "quiet benchmark path used different iteration count");

        // Model the balances for the equalization problem.
        uint256 remainingA = startingAmount - swapAmount;

        _assertBinarySearchExecution(startingAmount, swapAmount, remainingA, iterations, benchmarkGasUsed);
    }

    /// @dev Once you build the tick-walking + quadratic solver, test it here
    ///      and compare against the binary search ground truth.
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

