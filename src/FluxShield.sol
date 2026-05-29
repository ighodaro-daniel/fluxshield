// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPyth} from "@pythnetwork/pyth-sdk-solidity/IPyth.sol";
import {PythStructs} from "@pythnetwork/pyth-sdk-solidity/PythStructs.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IFluxShield} from "./interfaces/IFluxShield.sol";

interface IERC20Minimal {
    function decimals() external view returns (uint8);
}

/**
 * @title FluxShield
 * @notice An oracle-aware adaptive fee hook for Uniswap v4 that mitigates LVR by 
 * scaling swap fees based on real-time price deviation between AMM and Pyth Network.
 * Supports multiple pools with individual configurations.
 */
contract FluxShield is IFluxShield, Ownable {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using LPFeeLibrary for uint24;
    using CurrencyLibrary for Currency;

    // --- Constants ---
    uint256 public constant PRECISION = 1e18;
    uint256 public constant DEVIATION_SCALE = 1e6; // 100% = 1,000,000

    // Deviation Thresholds for Fee Tiers
    uint256 public constant DEVIATION_BASE_THRESHOLD = 5000;  // 0.5%
    uint256 public constant DEVIATION_TIER1_THRESHOLD = 15000; // 1.5%
    uint256 public constant DEVIATION_TIER2_THRESHOLD = 30000; // 3.0%

    // --- Configurable Storage ---
    uint24[4] public feeTiers; // [Base, Tier1, Tier2, Tier3]
    uint24 public maxAllowedFee;
    uint256 public confThreshold; // Confidence threshold scaled by DEVIATION_SCALE
    
    // Pause state for the circuit breaker
    bool public paused;

    // Pool-specific configurations
    mapping(PoolId => PoolConfig) public poolConfigs;

    // --- Immutables ---
    IPoolManager public immutable MANAGER;
    IPyth public immutable PYTH;
    uint256 public immutable MAX_ORACLE_AGE;

    /**
     * @notice Constructor for FluxShield hook.
     * @param _manager The Uniswap v4 PoolManager contract.
     * @param _pyth The Pyth Network price oracle contract.
     * @param _maxAge The maximum allowed age for a Pyth price update before it's considered stale.
     */
    constructor(
        IPoolManager _manager,
        IPyth _pyth,
        uint256 _maxAge
    ) Ownable(msg.sender) {
        MANAGER = _manager;
        PYTH = _pyth;
        MAX_ORACLE_AGE = _maxAge;

        // Default Global Configuration
        feeTiers = [3000, 10000, 30000, 50000]; // 0.3%, 1%, 3%, 5%
        maxAllowedFee = 100000; // 10% maximum sanity bound
        confThreshold = 20000; // 2% confidence/uncertainty threshold

        // Validate hook address permissions to ensure it matches the flags used in deployment
        Hooks.validateHookPermissions(IHooks(this), getHookPermissions());
    }

    /**
     * @notice Returns the permissions required by this hook.
     * @inheritdoc IFluxShield
     * @return Permissions struct indicating which hooks are active.
     */
    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: false,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true, // Only beforeSwap is enabled for adaptive fees
            afterSwap: false,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    /**
     * @notice Updates the global fee configuration.
     * @inheritdoc IFluxShield
     * @param _tiers Array of 4 fee tiers [Base, Tier1, Tier2, Tier3] in pips.
     * @param _maxAllowedFee Maximum fee that can be applied (sanity bound).
     * @param _confThreshold Confidence threshold (scaled by DEVIATION_SCALE).
     */
    function setFeeConfig(uint24[4] memory _tiers, uint24 _maxAllowedFee, uint256 _confThreshold) external onlyOwner {
        feeTiers = _tiers;
        maxAllowedFee = _maxAllowedFee;
        confThreshold = _confThreshold;
        emit ConfigUpdated(_tiers, _maxAllowedFee, _confThreshold);
    }

    /**
     * @notice Registers a pool with its Pyth price feed ID and decimal configuration.
     * @inheritdoc IFluxShield
     * @param key The PoolKey identifying the Uniswap v4 pool.
     * @param config The configuration for this pool (price feed ID, decimals, and inversion flag).
     */
    function registerPool(PoolKey calldata key, PoolConfig calldata config) external onlyOwner {
        // Validate decimals against currencies in the key to prevent misconfiguration
        if (!key.currency0.isAddressZero()) {
            if (IERC20Minimal(Currency.unwrap(key.currency0)).decimals() != config.dec0) revert DecimalMismatch();
        } else if (config.dec0 != 18) revert DecimalMismatch(); // Native ETH usually 18 decimals

        if (!key.currency1.isAddressZero()) {
            if (IERC20Minimal(Currency.unwrap(key.currency1)).decimals() != config.dec1) revert DecimalMismatch();
        } else if (config.dec1 != 18) revert DecimalMismatch();

        poolConfigs[key.toId()] = config;
        emit PoolRegistered(key, config.priceFeedId, config.isInverse);
    }

    /**
     * @notice Pauses or unpauses the adaptive fee logic.
     * @inheritdoc IFluxShield
     * @param _paused True to pause (falls back to base fee), false to unpause.
     */
    function setPaused(bool _paused) external onlyOwner {
        paused = _paused;
        emit PausedStateChanged(_paused);
    }

    /**
     * @dev Ensures the caller is the Uniswap v4 PoolManager.
     */
    modifier onlyPoolManager() {
        if (msg.sender != address(MANAGER)) revert OnlyPoolManager();
        _;
    }

    // --- IHooks Implementation ---

    /**
     * @notice Standard Uniswap v4 beforeInitialize hook. Unused by FluxShield.
     */
    function beforeInitialize(address, PoolKey calldata, uint160) external pure override returns (bytes4) {
        return IHooks.beforeInitialize.selector;
    }

    /**
     * @notice Standard Uniswap v4 afterInitialize hook. Unused by FluxShield.
     */
    function afterInitialize(address, PoolKey calldata, uint160, int24) external pure override returns (bytes4) {
        return IHooks.afterInitialize.selector;
    }

    /**
     * @notice Standard Uniswap v4 beforeAddLiquidity hook. Unused by FluxShield.
     */
    function beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        external pure override returns (bytes4) { return IHooks.beforeAddLiquidity.selector; }

    /**
     * @notice Standard Uniswap v4 afterAddLiquidity hook. Unused by FluxShield.
     */
    function afterAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, BalanceDelta, BalanceDelta, bytes calldata)
        external pure override returns (bytes4, BalanceDelta) { return (IHooks.afterAddLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA); }

    /**
     * @notice Standard Uniswap v4 beforeRemoveLiquidity hook. Unused by FluxShield.
     */
    function beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        external pure override returns (bytes4) { return IHooks.beforeRemoveLiquidity.selector; }

    /**
     * @notice Standard Uniswap v4 afterRemoveLiquidity hook. Unused by FluxShield.
     */
    function afterRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, BalanceDelta, BalanceDelta, bytes calldata)
        external pure override returns (bytes4, BalanceDelta) { return (IHooks.afterRemoveLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA); }

    /**
     * @notice Intercepts swap to apply adaptive fee based on market deviation between AMM and Oracle.
     * @dev If the hook is paused or the oracle call fails, it falls back to the base fee (feeTiers[0]).
     * @param key The pool key identifying the swap pool.
     * @return selector The function selector.
     * @return delta The swap delta (always zero here).
     * @return fee The calculated fee with the OVERRIDE_FEE_FLAG set.
     */
    function beforeSwap(address, PoolKey calldata key, SwapParams calldata, bytes calldata)
        external
        override
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        uint24 fee = feeTiers[0];
        
        // Circuit breaker: skip adaptive logic if paused
        if (!paused) {
            uint256 deviation;
            uint256 confRatio;

            // Note: We use 'this.getMarketState' to perform an external staticcall.
            // This is required to catch reverts (e.g., from Pyth or unregistered pools)
            // without reverting the entire swap transaction, ensuring liveness.
            try this.getMarketState(key) returns (uint256 _deviation, uint256 _confRatio) {
                deviation = _deviation;
                confRatio = _confRatio;
                fee = _computeAdaptiveFee(deviation, confRatio);
                emit FeeAdjusted(key, fee, deviation, confRatio);
            } catch (bytes memory reason) {
                // If oracle fails or pool is unregistered, fallback to base fee
                emit OracleFailed(key, reason);
            }
        }

        // Ensure we don't exceed sanity bounds
        if (fee > maxAllowedFee) fee = maxAllowedFee;

        // Return the fee with the OVERRIDE_FEE_FLAG to tell the PoolManager to use this fee instead of the LP fee.
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, fee | LPFeeLibrary.OVERRIDE_FEE_FLAG);
    }

    /**
     * @notice Standard Uniswap v4 afterSwap hook. Unused by FluxShield.
     */
    function afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        external pure override returns (bytes4, int128) { return (IHooks.afterSwap.selector, 0); }

    /**
     * @notice Standard Uniswap v4 beforeDonate hook. Unused by FluxShield.
     */
    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external pure override returns (bytes4) { return IHooks.beforeDonate.selector; }

    /**
     * @notice Standard Uniswap v4 afterDonate hook. Unused by FluxShield.
     */
    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external pure override returns (bytes4) { return IHooks.afterDonate.selector; }

    // --- External/Internal Logic ---

    /**
     * @notice Returns the current market state (price deviation and oracle confidence) for a pool.
     * @inheritdoc IFluxShield
     * @param key The pool key to check.
     * @return deviation The absolute percentage deviation between Oracle and AMM (scaled by DEVIATION_SCALE).
     * @return confRatio The oracle's confidence interval relative to the price (scaled by DEVIATION_SCALE).
     */
    function getMarketState(PoolKey calldata key) external view override returns (uint256 deviation, uint256 confRatio) {
        PoolConfig memory config = poolConfigs[key.toId()];
        if (config.priceFeedId == bytes32(0)) revert UnregisteredPool();

        // 1. Get Pyth Price with freshness check
        PythStructs.Price memory price = PYTH.getPriceNoOlderThan(config.priceFeedId, MAX_ORACLE_AGE);
        if (price.price <= 0) revert StaleOraclePrice();

        // Normalize Pyth price to 18 decimals and handle potential inversion (e.g., ETH/USD vs USD/ETH)
        uint256 oraclePrice = _normalizePythPrice(price, config.isInverse);
        
        // confRatio is scaled by DEVIATION_SCALE (1,000,000 = 100%)
        confRatio = FullMath.mulDiv(uint256(price.conf), DEVIATION_SCALE, SafeCast.toUint256(price.price));

        // 2. Get AMM Price from current pool state
        (uint160 sqrtPriceX96,,,) = MANAGER.getSlot0(key.toId());
        uint256 ammPrice = _getAmmPrice(sqrtPriceX96, config.dec0, config.dec1);

        // 3. Calculate absolute deviation percentage
        uint256 diff = oraclePrice > ammPrice ? oraclePrice - ammPrice : ammPrice - oraclePrice;
        deviation = FullMath.mulDiv(diff, DEVIATION_SCALE, oraclePrice);
    }

    /**
     * @dev Normalizes Pyth price to a standard 18-decimal base.
     * @param price The price struct from Pyth.
     * @param isInverse If true, inverts the price (PRECISION^2 / price) to match pool ordering.
     * @return normalized The price scaled to 18 decimals (PRECISION).
     */
    function _normalizePythPrice(PythStructs.Price memory price, bool isInverse) internal pure returns (uint256) {
        uint256 absPrice = SafeCast.toUint256(price.price);
        int32 expo = price.expo;
        uint256 normalized;

        // Adjust for Pyth's dynamic exponent
        if (expo >= 0) {
            normalized = absPrice * (10 ** uint256(int256(expo))) * PRECISION;
        } else {
            normalized = (absPrice * PRECISION) / (10 ** uint256(int256(-expo)));
        }

        // Invert price if the pool uses currency0/currency1 but oracle is currency1/currency0
        if (isInverse) {
            return (PRECISION * PRECISION) / normalized;
        }
        return normalized;
    }

    /**
     * @dev Converts sqrtPriceX96 to a human-readable price adjusted for token decimals.
     * Price = (sqrtPriceX96 / 2^96)^2 * 10^(DEC0 - DEC1)
     * Standardized to 18 decimals for comparison with oracle.
     * @param sqrtPriceX96 Current sqrtPrice of the pool.
     * @param dec0 Decimals of currency0.
     * @param dec1 Decimals of currency1.
     * @return price Standardized AMM price with 18 decimals.
     */
    function _getAmmPrice(uint160 sqrtPriceX96, uint8 dec0, uint8 dec1) internal pure returns (uint256) {
        // Human Price = (amount1/10^DEC1) / (amount0/10^DEC0) = (amount1/amount0) * 10^(DEC0 - DEC1)
        // Ratio = amount1/amount0 = (sqrtPriceX96^2 / 2^192)
        // Result18 = Ratio * 10^(DEC0 - DEC1) * 10^18 = Ratio * 10^(18 + DEC0 - DEC1)
        
        uint256 exponent = 18 + uint256(dec0);
        
        // We use two mulDiv calls to avoid intermediate overflow of (sqrtPriceX96^2 * 10^...)
        uint256 step1 = FullMath.mulDiv(sqrtPriceX96, 10 ** (exponent - uint256(dec1)), 1 << 96);
        return FullMath.mulDiv(sqrtPriceX96, step1, 1 << 96);
    }

    /**
     * @dev Core logic to determine which fee tier to apply based on price deviation.
     * @param deviation The absolute price deviation scaled by DEVIATION_SCALE.
     * @param _confRatio The oracle confidence ratio scaled by DEVIATION_SCALE.
     * @return fee The chosen fee from feeTiers in pips.
     */
    function _computeAdaptiveFee(uint256 deviation, uint256 _confRatio) internal view returns (uint24) {
        // If oracle uncertainty (confidence ratio) is too high, revert to base fee for safety
        if (_confRatio > confThreshold) return feeTiers[0];

        // Step-wise fee scaling based on deviation thresholds
        if (deviation < DEVIATION_BASE_THRESHOLD) {
            return feeTiers[0]; // < 0.5%
        } else if (deviation < DEVIATION_TIER1_THRESHOLD) {
            return feeTiers[1]; // 0.5% - 1.5%
        } else if (deviation < DEVIATION_TIER2_THRESHOLD) {
            return feeTiers[2]; // 1.5% - 3.0%
        } else {
            return feeTiers[3]; // > 3.0%
        }
    }
}
