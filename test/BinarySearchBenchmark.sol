// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface ISwapSimulator {
    function simulateSwapExactIn(uint256 amountIn, bool zeroForOne)
        external
        returns (uint256 amountOut, uint160 sqrtPriceAfter, int24 tickAfter);
}

/// @notice Brute-force equal-swap search used as a correctness oracle in tests.
/// @dev This is intentionally expensive in many-tick scenarios because every midpoint
///      evaluation simulates a full swap path through the pool. It is useful for
///      validation and illustrative comparison, but not meant to represent the
///      production algorithmic target for EqualSwap.
library BinarySearchBenchmark {
    struct Result {
        uint256 amountIn;
        uint256 iterations;
        uint256 gasUsed;
    }

    function findSwapAmount(ISwapSimulator simulator, uint256 amountA) internal returns (Result memory result) {
        if (amountA == 0) return result;

        uint256 gasAtStart = gasleft();
        uint256 lo = 0;
        uint256 hi = amountA;
        uint256 bestAmount;

        for (uint256 i = 0; i < 128; i++) {
            uint256 mid = (lo + hi) / 2;
            if (mid == lo) break;
            result.iterations++;

            (uint256 amountOut,,) = simulator.simulateSwapExactIn(mid, true);
            uint256 remainingA = amountA - mid;

            if (amountOut > remainingA) {
                hi = mid;
            } else {
                lo = mid;
            }

            bestAmount = mid;
        }

        result.amountIn = bestAmount;
        result.gasUsed = gasAtStart - gasleft();
    }
}
