## Equal Swap

This repo implements an analytic "equal swap" solver on top of Uniswap v4 math and pool state. The target problem is: start with only `token0`, swap some amount of it, and finish with approximately equal wallet balances of `token0` and `token1`.

## Test Scenarios

The `test/` folder contains scenario-style benchmarks with different liquidity footprints:

- `test/EqualSwap.t.sol`: centered liquidity near the current price
- `test/ManyTicksLowLiq.t.sol`: many initialized ticks with relatively shallow liquidity
- `test/SingleWideRangeManyTicks.t.sol`: one wide position spanning a large price range
- `test/CrossManyPositions.t.sol`: 100 positions with the same upper bound and staggered lower bounds
- `test/Cross420Positions.t.sol`: high-water-mark binary-vs-analytic comparison for dense lower-tick crossings
- `test/Cross1000PositionsAnalyticOnly.t.sol`: analytic-only dense lower-bound stress test
- `test/Cross2000PositionsAnalyticOnly.t.sol`: analytic-only `30`-tick-spacing stress test

## About The Binary Search Path

`test/BinarySearchBenchmark.sol` is a brute-force correctness oracle, not the production algorithmic target.

Each midpoint in the search simulates a full swap through the pool, so in many-tick scenarios it repeatedly replays the whole route. It is useful for validating the analytic answer and illustrating how bad repeated full-path simulation becomes, but it is not meant to be a realistic onchain strategy for the large tail moves we care about.

## Prediction-Market Range Notes

These stress tests are motivated by YES/NO pools where prices sum to `1`, so the tail move of interest is something like:

- `0.99 -> 0.01` for one side and `0.01 -> 0.99` for the other
- possibly even `0.999 -> 0.001` for a more extreme tail

Because Uniswap ticks are logarithmic, the gas question is really "how many initialized lower ticks can the analytic solver cross inside the block gas budget?"

## 30-Tick Stress Result

The one-off `test/Cross2000PositionsAnalyticOnly.t.sol` scenario uses:

- pool tick spacing `30`
- `2000` distinct lower bounds
- a theoretical target of `YES = 99.000000%` / `NO = 1.000000%` down to `YES = 1.000000%` / `NO = 99.000000%`
- raw target ticks of about `+45953.496` down to `-45953.496`
- nearest `30`-spaced ticks of `+45960` and `-45960`, which imply `YES = 99.000644%` / `NO = 0.999356%` and `YES = 0.999356%` / `NO = 99.000644%`
- the current stress test intentionally pushes slightly past that lower bound by using `START_TICK = 45960` and `LOWER_TICK = -46080`
- those actual stress-test bounds imply AMM price ratios `99.064407` and `0.009974`, or `YES = 99.000644%` / `NO = 0.999356%` down to `YES = 0.987554%` / `NO = 99.012446%`
- at `30` spacing, the nearest aligned `99% -> 1%` range contains `3065` initializable ticks inclusive, or `3064` lower-bound crossings from start to lower bound

Observed result:

- `1999` lower-bound crossings
- `26,776,143` analytic gas
- final tick `-46080`
- residual `4 wei`

This means roughly `2000` lower-bound crossings are feasible inside a `30m` gas-limit block, but only with limited headroom.

## Spacing Guidance

The probability-style interpretation below assumes a complementary YES/NO pool, where `YES + NO = 1` and the AMM price ratio is read as `YES / NO`.

For a YES/NO market, if the YES token is priced at probability `p`, the AMM price ratio is `p / (1 - p)`. That means:

- `99c -> 1c` corresponds to AMM price ratios from about `99` down to about `0.010101`, with a raw tick range of about `-45953.50` to `+45953.50`
- `99.9c -> 0.1c` corresponds to AMM price ratios from about `999` down to about `0.001001`, with a raw tick range of about `-69071.00` to `+69071.00`

### Initializable Ticks By Spacing

Counts below are the number of initializable ticks that lie inside the theoretical range for that market band.

| Tick Spacing | `99c -> 1c` Range | `99.9c -> 0.1c` Range |
| --- | ---: | ---: |
| `30` | `3063` | `4605` |
| `45` | `2043` | `3069` |
| `60` | `1531` | `2303` |
| `75` | `1225` | `1841` |
| `90` | `1021` | `1535` |

Using the observed `Cross2000` result as a rough budget, a `30m` block can support about `2240` dense lower-bound crossings at similar liquidity shape.

### If You Want About 2000 Ticks

- For full `99c -> 1c` coverage, the implied spacing is about `46`, so `45` is the natural near-2000 choice and `60` is the safer lower-gas choice.
- For full `99.9c -> 0.1c` coverage, the implied spacing is about `69`, so `75` is the practical near-2000 choice.

### Market Granularity By Spacing

Each initialized tick changes the AMM price ratio by a factor of `1.0001^tickSpacing`. Smaller spacing gives more price precision but creates more ticks to traverse in the worst case.

More generally, this is one of the ways an AMM differs from a traditional order book: prices live on a discrete tick grid, so the market will not always quote an exact "cent" price like `50.000%` or `99.000%` unless that value happens to land on an initialized tick.

The table below shows the approximate one-tick change in YES price at different parts of the market:

| Tick Spacing | Ratio Step Per Tick | YES Move Near `50c` | YES Move Near `99c` | YES Move Near `99.9c` |
| --- | ---: | ---: | ---: | ---: |
| `30` | `1.003004x` | `0.0750` percentage points | `0.0030` percentage points | `0.0003` percentage points |
| `45` | `1.004510x` | `0.1125` percentage points | `0.0044` percentage points | `0.0004` percentage points |
| `60` | `1.006018x` | `0.1500` percentage points | `0.0059` percentage points | `0.0006` percentage points |
| `75` | `1.007528x` | `0.1875` percentage points | `0.0074` percentage points | `0.0007` percentage points |
| `90` | `1.009040x` | `0.2250` percentage points | `0.0089` percentage points | `0.0009` percentage points |

Rough YES-price number lines for one tick down / center / one tick up:

- `30` spacing: `49.925%, 50.000%, 50.075%` .......... `98.997%, 99.000%, 99.003%` .......... `99.8997%, 99.9000%, 99.9003%`
- `45` spacing: `49.888%, 50.000%, 50.112%` .......... `98.996%, 99.000%, 99.004%` .......... `99.8995%, 99.9000%, 99.9004%`
- `60` spacing: `49.850%, 50.000%, 50.150%` .......... `98.994%, 99.000%, 99.006%` .......... `99.8994%, 99.9000%, 99.9006%`
- `75` spacing: `49.813%, 50.000%, 50.187%` .......... `98.993%, 99.000%, 99.007%` .......... `99.8992%, 99.9000%, 99.9007%`
- `90` spacing: `49.775%, 50.000%, 50.225%` .......... `98.991%, 99.000%, 99.009%` .......... `99.8991%, 99.9000%, 99.9009%`

Interpretation:

- tighter spacing like `30` lets the market quote finer YES/NO probabilities, but it creates too many ticks to fully cover the whole `99c -> 1c` tail inside the same gas budget
- spacing around `45` is a strong compromise if the product requirement is to cover the full `99c -> 1c` band with roughly `2000` initialized ticks
- spacing around `75` is a better fit if the requirement is to cover the more extreme `99.9c -> 0.1c` band with similar max-gas assumptions

## Usage

### Build

```shell
forge build
```

### Test

```shell
forge test
```

### Run One Scenario

```shell
forge test --match-contract Cross420PositionsTest
```
