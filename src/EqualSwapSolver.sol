// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {TickBitmap} from "v4-core/src/libraries/TickBitmap.sol";
import {BitMath} from "v4-core/src/libraries/BitMath.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {SqrtPriceMath} from "v4-core/src/libraries/SqrtPriceMath.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {FixedPoint96} from "v4-core/src/libraries/FixedPoint96.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

library EqualSwapSolver {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint256 internal constant MAX_FEE_PIPS = 1e6;

    struct AnalyticResult {
        uint256 amountIn;
        uint256 ticksCrossed;
        uint256 gasUsed;
    }

    struct AnalyticState {
        uint160 sqrtPriceX96;
        int24 tick;
        uint128 liquidity;
        uint24 feePips;
        uint256 remainingTarget;
        uint256 amountIn;
        uint256 ticksCrossed;
    }

    function findEqualSwapAmountAnalytic(IPoolManager manager, PoolKey memory key, uint256 amountA)
        internal
        view
        returns (AnalyticResult memory result)
    {
        return findEqualSwapAmountAnalytic(manager, key, amountA, true);
    }

    function findEqualSwapAmountAnalytic(IPoolManager manager, PoolKey memory key, uint256 amountA, bool zeroForOne)
        internal
        view
        returns (AnalyticResult memory result)
    {
        if (amountA == 0) return result;

        uint256 gasAtStart = gasleft();
        PoolId poolId = key.toId();
        AnalyticState memory state;
        (state.sqrtPriceX96, state.tick,, state.feePips) = manager.getSlot0(poolId);
        state.liquidity = manager.getLiquidity(poolId);
        state.remainingTarget = amountA;

        return zeroForOne
            ? _findEqualSwapAmountAnalyticZeroForOne(manager, poolId, key.tickSpacing, gasAtStart, state)
            : _findEqualSwapAmountAnalyticOneForZero(manager, poolId, key.tickSpacing, gasAtStart, state);
    }

    function _findEqualSwapAmountAnalyticZeroForOne(
        IPoolManager manager,
        PoolId poolId,
        int24 tickSpacing,
        uint256 gasAtStart,
        AnalyticState memory state
    ) private view returns (AnalyticResult memory result) {
        while (true) {
            (int24 tickNext, int128 liquidityNet) = _nextInitializedTickToLeft(manager, poolId, state.tick, tickSpacing);
            uint160 sqrtPriceNextX96 = TickMath.getSqrtPriceAtTick(tickNext);
            uint256 segmentGrossInput =
                _grossInputToReachPrice(state.sqrtPriceX96, sqrtPriceNextX96, state.liquidity, state.feePips);
            uint256 segmentOutput =
                SqrtPriceMath.getAmount1Delta(sqrtPriceNextX96, state.sqrtPriceX96, state.liquidity, false);
            uint256 segmentTotal = segmentGrossInput + segmentOutput;

            if (state.remainingTarget <= segmentTotal) {
                state.amountIn += _solveFinalSegment(
                    state.remainingTarget, state.sqrtPriceX96, state.liquidity, state.feePips, segmentGrossInput
                );
                break;
            }

            state.amountIn += segmentGrossInput;
            state.remainingTarget -= segmentTotal;
            state.ticksCrossed++;
            int256 nextLiquidity = int256(uint256(state.liquidity)) - liquidityNet;
            state.liquidity = uint128(uint256(nextLiquidity));
            state.sqrtPriceX96 = sqrtPriceNextX96;
            state.tick = tickNext - 1;
        }

        result.amountIn = state.amountIn;
        result.ticksCrossed = state.ticksCrossed;
        result.gasUsed = gasAtStart - gasleft();
    }

    function _findEqualSwapAmountAnalyticOneForZero(
        IPoolManager manager,
        PoolId poolId,
        int24 tickSpacing,
        uint256 gasAtStart,
        AnalyticState memory state
    ) private view returns (AnalyticResult memory result) {
        while (true) {
            (int24 tickNext, int128 liquidityNet) =
                _nextInitializedTickToRight(manager, poolId, state.tick, tickSpacing);
            uint160 sqrtPriceNextX96 = TickMath.getSqrtPriceAtTick(tickNext);
            uint256 segmentGrossInput =
                _grossInputToReachPriceOneForZero(state.sqrtPriceX96, sqrtPriceNextX96, state.liquidity, state.feePips);
            uint256 segmentOutput =
                SqrtPriceMath.getAmount0Delta(state.sqrtPriceX96, sqrtPriceNextX96, state.liquidity, false);
            uint256 segmentTotal = segmentGrossInput + segmentOutput;

            if (state.remainingTarget <= segmentTotal) {
                state.amountIn += _solveFinalSegmentOneForZero(
                    state.remainingTarget, state.sqrtPriceX96, state.liquidity, state.feePips, segmentGrossInput
                );
                break;
            }

            state.amountIn += segmentGrossInput;
            state.remainingTarget -= segmentTotal;
            state.ticksCrossed++;
            int256 nextLiquidity = int256(uint256(state.liquidity)) + liquidityNet;
            state.liquidity = uint128(uint256(nextLiquidity));
            state.sqrtPriceX96 = sqrtPriceNextX96;
            state.tick = tickNext;
        }

        result.amountIn = state.amountIn;
        result.ticksCrossed = state.ticksCrossed;
        result.gasUsed = gasAtStart - gasleft();
    }

    function _nextInitializedTickToLeft(IPoolManager manager, PoolId poolId, int24 tick, int24 tickSpacing)
        private
        view
        returns (int24 nextTick, int128 liquidityNet)
    {
        int24 compressed = TickBitmap.compress(tick, tickSpacing);
        (int16 wordPos, uint8 bitPos) = TickBitmap.position(compressed);

        uint256 word = manager.getTickBitmap(poolId, wordPos);
        uint256 mask = type(uint256).max >> (255 - bitPos);
        uint256 masked = word & mask;

        while (masked == 0) {
            masked = word = manager.getTickBitmap(poolId, --wordPos);
        }

        uint8 msb = BitMath.mostSignificantBit(masked);
        nextTick = ((int24(wordPos) << 8) + int24(uint24(msb))) * tickSpacing;
        (, liquidityNet) = manager.getTickLiquidity(poolId, nextTick);
    }

    function _nextInitializedTickToRight(IPoolManager manager, PoolId poolId, int24 tick, int24 tickSpacing)
        private
        view
        returns (int24 nextTick, int128 liquidityNet)
    {
        int24 compressed = TickBitmap.compress(tick, tickSpacing) + 1;
        (int16 wordPos, uint8 bitPos) = TickBitmap.position(compressed);

        uint256 word = manager.getTickBitmap(poolId, wordPos);
        uint256 mask = ~((uint256(1) << bitPos) - 1);
        uint256 masked = word & mask;

        while (masked == 0) {
            masked = word = manager.getTickBitmap(poolId, ++wordPos);
        }

        uint8 lsb = BitMath.leastSignificantBit(masked);
        nextTick = ((int24(wordPos) << 8) + int24(uint24(lsb))) * tickSpacing;
        (, liquidityNet) = manager.getTickLiquidity(poolId, nextTick);
    }

    function _grossInputToReachPrice(
        uint160 sqrtPriceStartX96,
        uint160 sqrtPriceTargetX96,
        uint128 liquidity,
        uint24 feePips
    ) private pure returns (uint256 grossInput) {
        uint256 netInput = SqrtPriceMath.getAmount0Delta(sqrtPriceTargetX96, sqrtPriceStartX96, liquidity, true);
        if (feePips == 0) return netInput;
        return FullMath.mulDivRoundingUp(netInput, MAX_FEE_PIPS, MAX_FEE_PIPS - feePips);
    }

    function _grossInputToReachPriceOneForZero(
        uint160 sqrtPriceStartX96,
        uint160 sqrtPriceTargetX96,
        uint128 liquidity,
        uint24 feePips
    ) private pure returns (uint256 grossInput) {
        uint256 netInput = SqrtPriceMath.getAmount1Delta(sqrtPriceStartX96, sqrtPriceTargetX96, liquidity, true);
        if (feePips == 0) return netInput;
        return FullMath.mulDivRoundingUp(netInput, MAX_FEE_PIPS, MAX_FEE_PIPS - feePips);
    }

    function _solveFinalSegment(
        uint256 remainingTarget,
        uint160 sqrtPriceX96,
        uint128 liquidity,
        uint24 feePips,
        uint256 maxGrossInput
    ) private pure returns (uint256 grossInput) {
        grossInput = _estimateFinalSegmentInput(remainingTarget, sqrtPriceX96, liquidity, feePips);
        if (grossInput > maxGrossInput) grossInput = maxGrossInput;
        grossInput =
            _refineFinalSegmentInput(remainingTarget, sqrtPriceX96, liquidity, feePips, grossInput, maxGrossInput);
    }

    function _solveFinalSegmentOneForZero(
        uint256 remainingTarget,
        uint160 sqrtPriceX96,
        uint128 liquidity,
        uint24 feePips,
        uint256 maxGrossInput
    ) private pure returns (uint256 grossInput) {
        grossInput = _estimateFinalSegmentInputOneForZero(remainingTarget, sqrtPriceX96, liquidity, feePips);
        if (grossInput > maxGrossInput) grossInput = maxGrossInput;
        grossInput = _refineFinalSegmentInputOneForZero(
            remainingTarget, sqrtPriceX96, liquidity, feePips, grossInput, maxGrossInput
        );
    }

    function _estimateFinalSegmentInput(
        uint256 remainingTarget,
        uint160 sqrtPriceX96,
        uint128 liquidity,
        uint24 feePips
    ) private pure returns (uint256 grossInput) {
        uint256 feeComplement = MAX_FEE_PIPS - feePips;
        uint256 reserve0 = FullMath.mulDiv(uint256(liquidity), FixedPoint96.Q96, sqrtPriceX96);
        uint256 reserve1 = FullMath.mulDiv(uint256(liquidity), sqrtPriceX96, FixedPoint96.Q96);
        int256 bSigned = int256(MAX_FEE_PIPS * reserve0) + int256(feeComplement * reserve1)
            - int256(feeComplement * remainingTarget);
        uint256 bAbs = bSigned < 0 ? uint256(-bSigned) : uint256(bSigned);
        uint256 discriminant = bAbs * bAbs + (4 * feeComplement * MAX_FEE_PIPS * remainingTarget * reserve0);
        uint256 sqrtDiscriminant = Math.sqrt(discriminant);
        uint256 numerator = bSigned < 0 ? sqrtDiscriminant + bAbs : sqrtDiscriminant - bAbs;

        grossInput = numerator / (2 * feeComplement);
    }

    function _estimateFinalSegmentInputOneForZero(
        uint256 remainingTarget,
        uint160 sqrtPriceX96,
        uint128 liquidity,
        uint24 feePips
    ) private pure returns (uint256 grossInput) {
        uint256 feeComplement = MAX_FEE_PIPS - feePips;
        uint256 reserve0 = FullMath.mulDiv(uint256(liquidity), FixedPoint96.Q96, sqrtPriceX96);
        uint256 reserve1 = FullMath.mulDiv(uint256(liquidity), sqrtPriceX96, FixedPoint96.Q96);
        int256 bSigned = int256(MAX_FEE_PIPS * reserve1) + int256(feeComplement * reserve0)
            - int256(feeComplement * remainingTarget);
        uint256 bAbs = bSigned < 0 ? uint256(-bSigned) : uint256(bSigned);
        uint256 discriminant = bAbs * bAbs + (4 * feeComplement * MAX_FEE_PIPS * remainingTarget * reserve1);
        uint256 sqrtDiscriminant = Math.sqrt(discriminant);
        uint256 numerator = bSigned < 0 ? sqrtDiscriminant + bAbs : sqrtDiscriminant - bAbs;

        grossInput = numerator / (2 * feeComplement);
    }

    function _refineFinalSegmentInput(
        uint256 remainingTarget,
        uint160 sqrtPriceX96,
        uint128 liquidity,
        uint24 feePips,
        uint256 grossInput,
        uint256 maxGrossInput
    ) private pure returns (uint256) {
        uint256 segmentTotal = _segmentTotalAtGrossInput(sqrtPriceX96, liquidity, feePips, grossInput);
        while (segmentTotal > remainingTarget && grossInput > 0) {
            unchecked {
                grossInput--;
            }
            segmentTotal = _segmentTotalAtGrossInput(sqrtPriceX96, liquidity, feePips, grossInput);
        }

        while (grossInput < maxGrossInput) {
            uint256 nextGrossInput = grossInput + 1;
            uint256 nextTotal = _segmentTotalAtGrossInput(sqrtPriceX96, liquidity, feePips, nextGrossInput);
            if (nextTotal > remainingTarget) break;
            grossInput = nextGrossInput;
        }

        return grossInput;
    }

    function _refineFinalSegmentInputOneForZero(
        uint256 remainingTarget,
        uint160 sqrtPriceX96,
        uint128 liquidity,
        uint24 feePips,
        uint256 grossInput,
        uint256 maxGrossInput
    ) private pure returns (uint256) {
        uint256 segmentTotal = _segmentTotalAtGrossInputOneForZero(sqrtPriceX96, liquidity, feePips, grossInput);
        while (segmentTotal > remainingTarget && grossInput > 0) {
            unchecked {
                grossInput--;
            }
            segmentTotal = _segmentTotalAtGrossInputOneForZero(sqrtPriceX96, liquidity, feePips, grossInput);
        }

        while (grossInput < maxGrossInput) {
            uint256 nextGrossInput = grossInput + 1;
            uint256 nextTotal = _segmentTotalAtGrossInputOneForZero(sqrtPriceX96, liquidity, feePips, nextGrossInput);
            if (nextTotal > remainingTarget) break;
            grossInput = nextGrossInput;
        }

        return grossInput;
    }

    function _segmentTotalAtGrossInput(uint160 sqrtPriceX96, uint128 liquidity, uint24 feePips, uint256 grossInput)
        private
        pure
        returns (uint256 segmentTotal)
    {
        if (grossInput == 0) return 0;

        uint256 netInput = FullMath.mulDiv(grossInput, MAX_FEE_PIPS - feePips, MAX_FEE_PIPS);
        if (netInput == 0) return grossInput;

        uint160 sqrtPriceAfter = SqrtPriceMath.getNextSqrtPriceFromInput(sqrtPriceX96, liquidity, netInput, true);
        uint256 amountOut = SqrtPriceMath.getAmount1Delta(sqrtPriceAfter, sqrtPriceX96, liquidity, false);
        segmentTotal = grossInput + amountOut;
    }

    function _segmentTotalAtGrossInputOneForZero(
        uint160 sqrtPriceX96,
        uint128 liquidity,
        uint24 feePips,
        uint256 grossInput
    ) private pure returns (uint256 segmentTotal) {
        if (grossInput == 0) return 0;

        uint256 netInput = FullMath.mulDiv(grossInput, MAX_FEE_PIPS - feePips, MAX_FEE_PIPS);
        if (netInput == 0) return grossInput;

        uint160 sqrtPriceAfter = SqrtPriceMath.getNextSqrtPriceFromInput(sqrtPriceX96, liquidity, netInput, false);
        uint256 amountOut = SqrtPriceMath.getAmount0Delta(sqrtPriceX96, sqrtPriceAfter, liquidity, false);
        segmentTotal = grossInput + amountOut;
    }
}
