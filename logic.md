The hook is designed to be direction-agnostic. It calculates the absolute deviation, meaning it raises fees regardless of whether the AMM price is
  higher or lower than the Oracle price. 

  Here is exactly how the code handles both scenarios in src/FluxShield.sol:

  1. The Code Logic
  Inside the getMarketState function, we calculate the difference like this:

   1 // 3. Calculate absolute deviation percentage
   2 uint256 diff = oraclePrice > ammPrice ? oraclePrice - ammPrice : ammPrice - oraclePrice;
   3 deviation = FullMath.mulDiv(diff, DEVIATION_SCALE, oraclePrice);

   * If Oracle > AMM: The token is "undervalued" on Uniswap. Arbitrageurs will want to buy from the pool.
   * If AMM > Oracle: The token is "overvalued" on Uniswap. Arbitrageurs will want to sell to the pool.

  In both cases, the diff is positive, and the deviation is calculated as a percentage of the Oracle price.

  2. Why it handles both equally (LVR Mitigation)
  From the perspective of a Liquidity Provider (LP), both directions are "Toxic Flow":
   - Scenario A (Oracle > AMM): The LP is selling their tokens too cheaply compared to the global market.
   - Scenario B (AMM > Oracle): The LP is buying tokens at a price that is too high compared to the global market.

  By raising the fee in both directions, the hook ensures that:
   1. The arbitrageur's profit margin is squeezed.
   2. The "value" that the arbitrageur would have taken is instead captured by the pool as a high swap fee.
   3. This fee is then distributed (or stays in the pool) for the LPs, effectively compensating them for the "price lag."

  3. Handling Inversion (isInverse)
  The hook also handles cases where the Oracle provides a price in one direction (e.g., USD per ETH) but the pool is structured in another (e.g.,
  ETH per USD). 

  The isInverse flag in the PoolConfig allows the hook to flip the Oracle price so it correctly matches the AMM's token1/token0 price ratio. This
  ensures that the deviation calculation is always comparing "apples to apples," no matter which token is the base or quote currency.

