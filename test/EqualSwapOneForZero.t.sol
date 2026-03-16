// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";

import {PoolManager} from "v4-core/src/PoolManager.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "v4-core/src/types/Currency.sol";
import {PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";

import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "v4-core/src/test/PoolModifyLiquidityTest.sol";

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {EqualSwapSolver} from "src/EqualSwapSolver.sol";

contract EqualSwapOneForZeroTest is Test {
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
    uint160 internal constant STARTING_PRICE = 79228162514264337593543950336;

    function setUp() public {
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

        tokenA.mint(liquidityProvider, 100000 ether);
        tokenB.mint(liquidityProvider, 100000 ether);

        if (Currency.unwrap(currency1) == address(tokenA)) {
            tokenA.mint(address(this), 1000 ether);
        } else {
            tokenB.mint(address(this), 1000 ether);
        }

        tokenA.approve(address(swapRouter), type(uint256).max);
        tokenB.approve(address(swapRouter), type(uint256).max);

        key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(0))
        });

        manager.initialize(key, STARTING_PRICE);

        vm.startPrank(liquidityProvider);
        tokenA.approve(address(modifyLiquidityRouter), type(uint256).max);
        tokenB.approve(address(modifyLiquidityRouter), type(uint256).max);
        _addLiquidity(-120, 120, 10_000 ether);
        _addLiquidity(-600, 600, 5_000 ether);
        _addLiquidity(-6000, 6000, 2_000 ether);
        vm.stopPrank();
    }

    function test_analyticSolver_equalAmounts_oneForZero() public {
        (uint256 token0BalanceBefore, uint256 token1BalanceBefore) = _walletBalances();
        uint256 startingAmount = token1BalanceBefore;

        assertEq(token0BalanceBefore, 0, "swapper wallet should begin with only token1");

        EqualSwapSolver.AnalyticResult memory result =
            EqualSwapSolver.findEqualSwapAmountAnalytic(manager, key, startingAmount, false);

        (uint256 analyticOut, uint160 analyticSqrtPriceAfter, int24 analyticTickAfter) = _simulateSwap(result.amountIn, false);
        uint256 remaining1 = startingAmount - result.amountIn;
        uint256 residual = _absDiff(remaining1, analyticOut);

        console2.log("--- Analytic Solver OneForZero Result ---");
        console2.log("Analytic swap amount:", result.amountIn);
        console2.log("Analytic residual:", residual);
        console2.log("Analytic ticks crossed:", result.ticksCrossed);
        console2.log("Analytic gas used:", result.gasUsed);
        console2.log("Analytic sqrtPriceX96 after:", analyticSqrtPriceAfter);
        console2.log("Analytic tick after:", analyticTickAfter);

        _assertWalletEqualAfterSwap(result.amountIn, remaining1);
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

        amountOut = zeroForOne ? uint256(int256(delta.amount1())) : uint256(int256(delta.amount0()));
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

        amountOut = zeroForOne ? uint256(int256(delta.amount1())) : uint256(int256(delta.amount0()));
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

    function _assertWalletEqualAfterSwap(uint256 swapAmount, uint256 expectedRemaining) internal {
        (uint256 amountOut,,) = _executeSwap(swapAmount, false);
        (uint256 token0BalanceAfter, uint256 token1BalanceAfter) = _walletBalances();

        assertApproxEqRel(expectedRemaining, amountOut, 0.0001e18);
        assertApproxEqRel(token0BalanceAfter, token1BalanceAfter, 0.0001e18);
    }

    function _absDiff(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a - b : b - a;
    }
}
