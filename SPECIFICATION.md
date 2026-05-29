# FluxShield Protocol Specification: Safety Invariants

This document outlines the formal safety invariants that must hold true for the FluxShield Uniswap v4 hook under all valid states and operations. These invariants serve as the basis for protocol security, mathematical correctness, and audit verification.

## 1. Hook Logic & Uniswap v4 Compliance

### 1.1 Hook Address Validity
**Invariant:** The hook's address bits, when masked with `Hooks.ALL_HOOK_MASK`, must equal exactly `Hooks.BEFORE_SWAP_FLAG`.
- **Rationale:** Uniswap v4's architecture uses the contract address to identify active hooks. Deploying to an address without the correct bit set would result in the `PoolManager` skipping critical fee-adjustment logic.
- **Enforcement:** Strictly verified in the `FluxShield` constructor via `Hooks.validateHookPermissions` and ensured by the `FluxShieldFactory` using `CREATE2` address validation.

### 1.2 Access Control
**Invariant:** Only the `PoolManager` can call `beforeSwap`.
- **Rationale:** The hook's core logic should only be triggered by the legitimate Uniswap v4 flow to prevent external actors from spoofing swap parameters or manipulating events.
- **Enforcement:** Protected by the `onlyPoolManager` modifier.

**Invariant:** Only the contract `Owner` can modify configuration.
- **Rationale:** Protocol parameters such as fee tiers and safety thresholds are sensitive economic variables.
- **Enforcement:** Protected by the OpenZeppelin `Ownable` pattern.

## 2. Adaptive Fee Mechanism

### 2.1 Fee Override Enforcement
**Invariant:** The fee returned in `beforeSwap` must always have the `OVERRIDE_FEE_FLAG` set.
- **Rationale:** To ensure the Uniswap v4 `PoolManager` applies our adaptive fee instead of the pool's static fee.
- **Enforcement:** Result is bitwise OR-ed with `LPFeeLibrary.OVERRIDE_FEE_FLAG` before return.

### 2.2 Global Fee Cap
**Invariant:** After any calculation or fallback, the returned fee must satisfy `fee <= maxAllowedFee`.
- **Rationale:** Prevents LPs and swappers from being exposed to excessive fees during black-swan events or oracle manipulation.
- **Enforcement:** Hard-capped at the end of the `beforeSwap` logic.

### 2.3 Oracle Uncertainty Handling
**Invariant:** If `confRatio > confThreshold`, the fee must default to the `BASE_FEE` (`feeTiers[0]`), regardless of price deviation.
- **Rationale:** High confidence intervals indicate market jitter or low-quality oracle data. The protocol must avoid aggressive fee increases during periods of high uncertainty to prevent false positives.
- **Enforcement:** Checked immediately after fetching market state.

## 3. Mathematical Integrity & Precision

### 3.1 Normalization Consistency
**Invariant:** Both `oraclePrice` and `ammPrice` must be normalized to an 18-decimal base for comparison.
- **Rationale:** Ensures that price deviations are economically accurate regardless of token decimals (e.g., WBTC vs USDC).
- **Enforcement:** Standardized via `_normalizePythPrice` and `_getAmmPrice`.

### 3.2 Symmetrical Deviation
**Invariant:** `deviation = (|oraclePrice - ammPrice| * DEVIATION_SCALE) / oraclePrice`.
- **Rationale:** The protocol reacts symmetrically to price moves in either direction (AMM lagging behind OR ahead of market).
- **Enforcement:** Calculated using absolute difference logic.

### 3.3 Overflow Safety
**Invariant:** All arithmetic operations must use `FullMath` or be safe within 256-bit bounds.
- **Rationale:** Prevents runtime reverts or silent errors in high-precision price calculations.
- **Enforcement:** Uses `FullMath.mulDiv` for critical price conversions and scaling.

## 4. Operational Resilience

### 4.1 Guaranteed Continuity
**Invariant:** `beforeSwap` must never revert due to oracle failures.
- **Rationale:** Swaps are the lifeblood of the pool. An oracle downtime or network error must not block the entire trading pair.
- **Enforcement:** Entire oracle logic is wrapped in a `try/catch` block that falls back to a safe `BASE_FEE`.

### 4.2 State Transparency
**Invariant:** `FeeAdjusted` is emitted on every successful (non-fallback) fee computation.
- **Rationale:** Provides off-chain visibility into the protocol's real-time LVR mitigation performance and oracle health.
- **Enforcement:** Emitted within the successful `try` path of `beforeSwap`.
