// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {PoolManager} from "v4-core/src/PoolManager.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "v4-core/src/types/Currency.sol";
import {PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";

import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "v4-core/src/test/PoolModifyLiquidityTest.sol";

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {EqualSwapSolver} from "src/EqualSwapSolver.sol";
import {BinarySearchBenchmark, ISwapSimulator} from "../BinarySearchBenchmark.sol";

abstract contract EqualSwapHarness is Test, ISwapSimulator {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;
    using StateLibrary for IPoolManager;

    address internal liquidityProvider = makeAddr("liquidityProvider");

    IPoolManager internal manager;
    PoolSwapTest internal swapRouter;
    PoolModifyLiquidityTest internal modifyLiquidityRouter;

    MockERC20 internal tokenA;
    MockERC20 internal tokenB;

    Currency internal currency0;
    Currency internal currency1;

    PoolKey internal key;

    uint24 internal constant FEE = 3000;
    int24 internal constant TICK_SPACING = 60;
    uint160 internal constant DEFAULT_STARTING_PRICE = 79228162514264337593543950336;

    function setUp() public virtual {
        manager = IPoolManager(address(new PoolManager(address(this))));
        swapRouter = new PoolSwapTest(manager);
        modifyLiquidityRouter = new PoolModifyLiquidityTest(manager);

        tokenA = new MockERC20("Token A", "A", 18);
        tokenB = new MockERC20("Token B", "B", 18);

        if (address(tokenA) < address(tokenB)) {
            currency0 = Currency.wrap(address(tokenA));
            currency1 = Currency.wrap(address(tokenB));
        } else {
            currency0 = Currency.wrap(address(tokenB));
            currency1 = Currency.wrap(address(tokenA));
        }

        tokenA.mint(liquidityProvider, _lpFundingAmount());
        tokenB.mint(liquidityProvider, _lpFundingAmount());

        if (Currency.unwrap(currency0) == address(tokenA)) {
            tokenA.mint(address(this), _swapperInitialToken0Amount());
        } else {
            tokenB.mint(address(this), _swapperInitialToken0Amount());
        }

        tokenA.approve(address(swapRouter), type(uint256).max);
        tokenB.approve(address(swapRouter), type(uint256).max);

        key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: FEE,
            tickSpacing: _poolTickSpacing(),
            hooks: IHooks(address(0))
        });

        manager.initialize(key, _startingPriceX96());

        vm.startPrank(liquidityProvider);
        tokenA.approve(address(modifyLiquidityRouter), type(uint256).max);
        tokenB.approve(address(modifyLiquidityRouter), type(uint256).max);
        _seedLiquidity();
        vm.stopPrank();
    }

    function _seedLiquidity() internal virtual;

    function _swapperInitialToken0Amount() internal pure virtual returns (uint256) {
        return 1000 ether;
    }

    function _startingPriceX96() internal pure virtual returns (uint160) {
        return DEFAULT_STARTING_PRICE;
    }

    function _poolTickSpacing() internal pure virtual returns (int24) {
        return TICK_SPACING;
    }

    function _lpFundingAmount() internal pure virtual returns (uint256) {
        return 100000 ether;
    }

    function _addLiquidity(int24 tickLower, int24 tickUpper, uint256 liquidityAmount) internal {
        modifyLiquidityRouter.modifyLiquidity(
            key,
            IPoolManager.ModifyLiquidityParams({
                tickLower: tickLower,
                tickUpper: tickUpper,
                liquidityDelta: int256(liquidityAmount),
                salt: bytes32(0)
            }),
            bytes("")
        );
    }

    function findEqualSwapAmount(uint256 amountA) public returns (uint256 amountIn) {
        BinarySearchBenchmark.Result memory result =
            BinarySearchBenchmark.findSwapAmount(ISwapSimulator(address(this)), amountA);
        amountIn = result.amountIn;
    }

    function findEqualSwapAmountWithStats(uint256 amountA)
        public
        returns (uint256 amountIn, uint256 iterations, uint256 gasUsed)
    {
        BinarySearchBenchmark.Result memory result =
            BinarySearchBenchmark.findSwapAmount(ISwapSimulator(address(this)), amountA);
        return (result.amountIn, result.iterations, result.gasUsed);
    }

    function findEqualSwapAmountBenchmark(uint256 amountA)
        public
        returns (uint256 amountIn, uint256 iterations, uint256 gasUsed)
    {
        BinarySearchBenchmark.Result memory result =
            BinarySearchBenchmark.findSwapAmount(ISwapSimulator(address(this)), amountA);
        return (result.amountIn, result.iterations, result.gasUsed);
    }

    function findEqualSwapAmountAnalytic(uint256 amountA) public view returns (uint256 amountIn) {
        EqualSwapSolver.AnalyticResult memory result = EqualSwapSolver.findEqualSwapAmountAnalytic(manager, key, amountA);
        amountIn = result.amountIn;
    }

    function findEqualSwapAmountAnalyticWithStats(uint256 amountA)
        public
        view
        returns (uint256 amountIn, uint256 ticksCrossed, uint256 gasUsed)
    {
        EqualSwapSolver.AnalyticResult memory result = EqualSwapSolver.findEqualSwapAmountAnalytic(manager, key, amountA);
        return (result.amountIn, result.ticksCrossed, result.gasUsed);
    }

    function simulateSwapExactIn(uint256 amountIn, bool zeroForOne)
        external
        returns (uint256 amountOut, uint160 sqrtPriceAfter, int24 tickAfter)
    {
        return _simulateSwap(amountIn, zeroForOne);
    }

    function _simulateSwap(uint256 amountIn, bool zeroForOne)
        internal
        returns (uint256 amountOut, uint160 sqrtPriceAfter, int24 tickAfter)
    {
        uint256 snapshot = vm.snapshotState();

        BalanceDelta delta = swapRouter.swap(
            key,
            IPoolManager.SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            bytes("")
        );

        if (zeroForOne) {
            amountOut = uint256(int256(delta.amount1()));
        } else {
            amountOut = uint256(int256(delta.amount0()));
        }

        (sqrtPriceAfter, tickAfter,,) = manager.getSlot0(key.toId());
        vm.revertToState(snapshot);
    }

    function _executeSwap(uint256 amountIn, bool zeroForOne)
        internal
        returns (uint256 amountOut, uint160 sqrtPriceAfter, int24 tickAfter)
    {
        BalanceDelta delta = swapRouter.swap(
            key,
            IPoolManager.SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            bytes("")
        );

        if (zeroForOne) {
            amountOut = uint256(int256(delta.amount1()));
        } else {
            amountOut = uint256(int256(delta.amount0()));
        }

        (sqrtPriceAfter, tickAfter,,) = manager.getSlot0(key.toId());
    }

    function _walletBalances() internal view returns (uint256 token0Balance, uint256 token1Balance) {
        if (Currency.unwrap(currency0) == address(tokenA)) {
            token0Balance = tokenA.balanceOf(address(this));
            token1Balance = tokenB.balanceOf(address(this));
        } else {
            token0Balance = tokenB.balanceOf(address(this));
            token1Balance = tokenA.balanceOf(address(this));
        }
    }

    function _absDiff(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a - b : b - a;
    }

    function _assertBinarySearchExecution(
        uint256 startingAmount,
        uint256 swapAmount,
        uint256 remainingA,
        uint256 iterations,
        uint256 benchmarkGasUsed
    ) internal {
        (uint256 amountOut, uint160 sqrtPriceAfter, int24 tickAfter) = _executeSwap(swapAmount, true);
        (uint256 token0BalanceAfter, uint256 token1BalanceAfter) = _walletBalances();

        assertApproxEqRel(remainingA, amountOut, 0.0001e18);
        assertApproxEqRel(token0BalanceAfter, token1BalanceAfter, 0.0001e18);

        _logBinarySearchExecution(startingAmount, swapAmount, remainingA, amountOut, sqrtPriceAfter, tickAfter, iterations, benchmarkGasUsed);
    }

    function _assertWalletEqualAfterSwap(uint256 swapAmount, uint256 expectedRemaining) internal {
        (uint256 amountOut,,) = _executeSwap(swapAmount, true);
        (uint256 token0BalanceAfter, uint256 token1BalanceAfter) = _walletBalances();

        assertApproxEqRel(expectedRemaining, amountOut, 0.0001e18);
        assertApproxEqRel(token0BalanceAfter, token1BalanceAfter, 0.0001e18);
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
    ) internal virtual;
}
