# FluxShield

## Oracle-Aware Adaptive Fee Infrastructure for LVR Mitigation

---

# Abstract

FluxShield is an oracle-aware adaptive fee mechanism built on Uniswap v4 hooks that aims to reduce Loss-Versus-Rebalancing (LVR) by dynamically adjusting swap fees based on real-time market deviations between AMM spot prices and external oracle prices.

Traditional AMMs expose liquidity providers (LPs) to systematic extraction from arbitrageurs whenever pool prices diverge from global market prices. Arbitrage is necessary for price synchronization, but current fee structures underprice the toxic flow responsible for LP inventory loss.

FluxShield introduces dynamic oracle-guided fee adjustment that activates during periods of significant market divergence. Instead of attempting to eliminate arbitrage, FluxShield redistributes a larger share of rebalancing value back to LPs.

The protocol leverages:

* Uniswap v4 hooks
* Pyth Network price feeds
* adaptive fee curves
* deviation-based execution pricing

to create a more balanced relationship between arbitrageurs and liquidity providers.

---

# Problem Statement

## The Core AMM Problem

Automated Market Makers (AMMs) rely on arbitrageurs to synchronize pool prices with external markets.

When external market prices move faster than AMM prices:

1. Arbitrageurs exploit stale pool pricing
2. LP inventory composition changes unfavorably
3. LPs absorb the economic loss
4. Arbitrageurs capture most rebalancing profit

This phenomenon is commonly referred to as:

* Impermanent Loss (IL)
* Loss-Versus-Rebalancing (LVR)

While swap fees partially compensate LPs, static fee models fail to account for the varying toxicity of order flow.

---

# Core Insight

Not all swaps are equally harmful to LPs.

Swaps that occur during periods of large divergence between:

* AMM spot price
  and
* global market price

contain significantly higher arbitrage extraction potential.

FluxShield dynamically increases fees during these periods to:

* capture more rebalancing value
* compensate LPs proportionally to market stress
* preserve arbitrage incentives while reducing toxic extraction

---

# Protocol Philosophy

FluxShield does NOT attempt to:

* eliminate arbitrage
* stop price synchronization
* replace market makers

Instead, FluxShield seeks to:

* improve LP compensation
* reduce toxic order flow efficiency
* redistribute extracted value more fairly

Arbitrage remains essential for healthy market operation.

---

# System Architecture

## Core Components

### 1. Uniswap v4 Hook

The hook intercepts swap execution and computes adaptive fees based on market deviation.

Responsibilities:

* read current pool state
* compare AMM price to oracle price
* compute dynamic fee
* apply fee adjustment
* route fees to LPs

---

### 2. Pyth Oracle Integration

Pyth provides:

* low-latency market pricing
* confidence intervals
* freshness guarantees

The oracle acts as the external market reference used for deviation detection.

---

### 3. Deviation Engine

The deviation engine computes:

Deviation % =
|Oracle Price - AMM Price| / Oracle Price

This value becomes the primary signal driving fee adjustments.

---

### 4. Dynamic Fee Curve

Fee adjustments scale according to market divergence.

Example:

| Deviation   | Fee    |
| ----------- | ------ |
| < 0.5%      | 0.30%  |
| 0.5% - 1.5% | 1.00%  |
| 1.5% - 3.0% | 3.00%  |
| > 3.0%      | 5.00%+ |

The exact curve remains configurable and subject to simulation tuning.

---

# Execution Flow

## Swap Lifecycle

1. User initiates swap
2. Hook executes beforeSwap
3. Hook fetches:

   * AMM spot price
   * latest Pyth price
4. Deviation engine computes divergence
5. Dynamic fee engine determines adjusted fee
6. Swap executes with adaptive fee
7. Additional fees accrue to LPs

---

# Why Pyth

Pyth was selected because:

* low-latency updates are critical
* price freshness matters during volatile conditions
* confidence intervals improve robustness
* pull-based updates integrate well with hook architecture

---

# Economic Design

## Objective

The protocol aims to transform:

High Arbitrage Extraction
→
Higher LP Compensation

without destroying:

* arbitrage incentives
* market efficiency
* price synchronization

---

# Key Principle

FluxShield does NOT seek to eliminate arbitrage profitability.

Instead, it seeks to:

* reduce excessive extraction
* increase LP fee capture
* improve fee responsiveness during volatility

Arbitrage must remain profitable enough to:

* rebalance pools
* maintain pricing efficiency

---

# Dynamic Protection Thresholds

Adaptive fees activate only when market deviation exceeds predefined thresholds.

This preserves:

* normal trading UX
* competitive routing
* low fees during stable periods

while increasing LP protection during:

* volatility spikes
* stale pricing conditions
* large arbitrage windows

---

# Potential Future Extensions

## 1. Volatility-Aware Fees

Incorporate realized volatility into fee scaling.

---

## 2. Confidence-Weighted Oracle Logic

Use Pyth confidence intervals to avoid overreacting to uncertain market conditions.

---

## 3. TWAP Smoothing

Prevent short-term manipulation and fee spikes.

---

## 4. Adaptive Fee Learning

Machine-learned or governance-tuned fee curves.

---

# Technical Stack

## Smart Contracts

* Solidity
* Foundry
* Uniswap v4 Core
* Uniswap v4 Periphery

## Oracle Infrastructure

* Pyth Network
* Hermes API

## Testing

* Forge tests
* Mainnet simulations
* Historical replay analysis

---

# Initial MVP Scope

The MVP focuses on:

* Single pool implementation
* Oracle-aware dynamic fee logic
* Basic deviation thresholds
* LP fee redistribution
* Simulation-backed testing

The MVP does NOT initially include:

* hedging systems
* insurance layers
* cross-pool coordination
* governance optimization

---

# Success Metrics

FluxShield will evaluate:

* LP profitability improvement
* LVR reduction
* fee capture efficiency
* price synchronization quality
* arbitrage participation sustainability

relative to:

* static fee pools
* standard Uniswap v4 deployments

---

# Risks

## 1. Over-Aggressive Fees

May reduce arbitrage participation and impair price synchronization.

## 2. Oracle Latency

Stale oracle prices may produce inaccurate fee adjustments.

## 3. Fee Manipulation

Attackers may attempt to artificially trigger high-fee states.

## 4. Routing Avoidance

Aggregators may avoid pools with unpredictable fee spikes.

---

# Long-Term Vision

FluxShield explores a broader vision of:

* adaptive AMMs
* oracle-aware liquidity infrastructure
* market-responsive execution pricing

where liquidity providers are compensated proportionally to the real economic risk absorbed during market rebalancing.

---

# Conclusion

FluxShield proposes a new approach to AMM fee design:
using oracle-informed adaptive execution pricing to reduce toxic order flow extraction and improve LP compensation during periods of market divergence.

Rather than replacing arbitrage, FluxShield seeks to align arbitrage incentives more fairly with the liquidity providers that enable market liquidity.
