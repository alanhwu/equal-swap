// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Test.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "v4-core/src/libraries/SqrtPriceMath.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";

import {EqualSwapHarness} from "./shared/EqualSwapHarness.sol";

contract Cross2000PositionsAnalyticOnlyTest is EqualSwapHarness {
    int24 internal constant LOWER_TICK = -46080; // about price 0.009974
    int24 internal constant UPPER_TICK = 46080; // about price 100.260281
    int24 internal constant START_TICK = 45960; // about price 99.064407
    int24 internal constant LOWER_STEP = 30; // about a 0.30% price change per lower bound

    uint256 internal constant POSITION_COUNT = 2000;
    uint256 internal constant LIQUIDITY_SCALE = 1e18;
    uint256 internal constant EXTRA_WEIGHT_DIVISOR = 1000;

    function _startingPriceX96() internal pure override returns (uint160) {
        return TickMath.getSqrtPriceAtTick(START_TICK);
    }

    function _poolTickSpacing() internal pure override returns (int24) {
        return LOWER_STEP;
    }

    /// @dev One-off stress shape: 2000 positions with the same upper bound and 2000 distinct
    ///      lower bounds at 30-tick spacing, so this scenario can truly target 2000
    ///      lower-tick crossings within roughly the same price region.
    function _seedLiquidity() internal override {
        uint256 baseLiquidity = _baseLiquidityForTarget();

        for (uint256 i = 0; i < POSITION_COUNT; i++) {
            int24 lower = _lowerTickForIndex(i);
            uint256 liquidityAmount = i == 0 ? baseLiquidity : baseLiquidity / EXTRA_WEIGHT_DIVISOR;
            _addLiquidity(lower, UPPER_TICK, liquidityAmount);
        }
    }

    function _baseLiquidityForTarget() internal pure returns (uint256 baseLiquidity) {
        uint256 baseContributionPerScale = _contributionToLowerBound(LOWER_TICK, LIQUIDITY_SCALE);
        uint256 extrasContributionPerScale;

        for (uint256 i = 1; i < POSITION_COUNT; i++) {
            int24 lower = _lowerTickForIndex(i);
            extrasContributionPerScale += _contributionToLowerBound(lower, LIQUIDITY_SCALE);
        }

        uint256 totalContributionPerScale = baseContributionPerScale + (extrasContributionPerScale / EXTRA_WEIGHT_DIVISOR);
        baseLiquidity = FullMath.mulDiv(_swapperInitialToken0Amount(), LIQUIDITY_SCALE, totalContributionPerScale);
        // Apply a tiny upward bias to stay in the stable region while probing the maximum depth.
        baseLiquidity = FullMath.mulDivRoundingUp(baseLiquidity, 1000005, 1000000);
    }

    function _lowerTickForIndex(uint256 lowerIndex) internal pure returns (int24) {
        return LOWER_TICK + int24(int256(lowerIndex) * int256(LOWER_STEP));
    }

    function _contributionToLowerBound(int24 lowerTick, uint256 liquidityAmount) internal pure returns (uint256) {
        uint160 sqrtLowerX96 = TickMath.getSqrtPriceAtTick(lowerTick);
        uint160 sqrtStartX96 = TickMath.getSqrtPriceAtTick(START_TICK);

        uint256 netInput = SqrtPriceMath.getAmount0Delta(sqrtLowerX96, sqrtStartX96, uint128(liquidityAmount), true);
        uint256 grossInput = FullMath.mulDivRoundingUp(netInput, 1e6, 1e6 - FEE);
        uint256 amountOut = SqrtPriceMath.getAmount1Delta(sqrtLowerX96, sqrtStartX96, uint128(liquidityAmount), false);
        return grossInput + amountOut;
    }

    function test_analyticSolver_equalAmounts() public {
        (uint256 token0BalanceBefore, uint256 token1BalanceBefore) = _walletBalances();
        uint256 startingAmount = token0BalanceBefore;
        assertEq(token1BalanceBefore, 0, "swapper wallet should begin with only token0");

        (uint256 swapAmountAnalytic, uint256 ticksCrossed, uint256 analyticGasUsed) =
            findEqualSwapAmountAnalyticWithStats(startingAmount);

        {
            (uint256 analyticOut, uint160 analyticSqrtPriceAfter, int24 analyticTickAfter) =
                _simulateSwap(swapAmountAnalytic, true);

            uint256 analyticResidual = _absDiff(startingAmount - swapAmountAnalytic, analyticOut);

            console2.log("--- Analytic Solver Stress Result ---");
            console2.log("Analytic swap amount:", swapAmountAnalytic);
            console2.log("Analytic residual:", analyticResidual);
            console2.log("Analytic ticks crossed:", ticksCrossed);
            console2.log("Analytic gas used:", analyticGasUsed);
            console2.log("Analytic sqrtPriceX96 after:", analyticSqrtPriceAfter);
            console2.log("Analytic tick after:", analyticTickAfter);

            assertLe(
                analyticTickAfter,
                LOWER_TICK + _poolTickSpacing() + 5,
                "equal-swap should land near the target lower tick"
            );
        }

        {
            uint256 expectedRemaining = startingAmount - swapAmountAnalytic;
            _assertWalletEqualAfterSwap(swapAmountAnalytic, expectedRemaining);
        }
    }

    function _logBinarySearchExecution(
        uint256,
        uint256,
        uint256,
        uint256,
        uint160,
        int24,
        uint256,
        uint256
    ) internal pure override {}
}
