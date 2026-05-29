// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IPyth} from "@pythnetwork/pyth-sdk-solidity/IPyth.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

interface IFluxShield is IHooks {
    error OnlyPoolManager();
    error StaleOraclePrice();
    error MathOverflow();
    error DecimalMismatch();
    error UnregisteredPool();

    /**
     * @notice Configuration for a specific Uniswap v4 pool.
     * @param dec0 Decimal precision of token0.
     * @param dec1 Decimal precision of token1.
     * @param priceFeedId Pyth Price Feed ID used for this pool.
     * @param isInverse Whether the oracle price should be inverted to match pool orientation (token1/token0).
     */
    struct PoolConfig {
        uint8 dec0;
        uint8 dec1;
        bytes32 priceFeedId;
        bool isInverse;
    }

    /**
     * @notice Returns the Uniswap v4 hook permissions for this contract.
     */
    function getHookPermissions() external pure returns (Hooks.Permissions memory);

    /**
     * @notice Emitted when a swap fee is dynamically adjusted.
     */
    event FeeAdjusted(PoolKey indexed key, uint24 newFee, uint256 deviation, uint256 confidence);

    /**
     * @notice Emitted when the hook configuration is updated.
     */
    event ConfigUpdated(uint24[4] tiers, uint24 maxAllowedFee, uint256 confThreshold);

    /**
     * @notice Emitted when the hook pause state is changed.
     */
    event PausedStateChanged(bool isPaused);

    /**
     * @notice Emitted when an oracle call fails.
     */
    event OracleFailed(PoolKey indexed key, bytes errorData);

    /**
     * @notice Emitted when a new pool is registered.
     */
    event PoolRegistered(PoolKey indexed key, bytes32 priceFeedId, bool isInverse);

    /**
     * @notice Calculates the current market deviation and oracle confidence.
     * @param key The Uniswap v4 PoolKey
     * @return deviation The percentage deviation between AMM and Oracle (scaled by 1e6)
     * @return confRatio The oracle confidence interval as a percentage of price (scaled by 1e6)
     */
    function getMarketState(PoolKey calldata key) external view returns (uint256 deviation, uint256 confRatio);

    /**
     * @notice Updates the adaptive fee tiers and safety thresholds.
     * @param _tiers Array of 4 fee tiers [Base, Tier1, Tier2, Tier3]
     * @param _maxAllowedFee Hard cap for swap fees (e.g. 100000 for 10%)
     * @param _confThreshold Max oracle uncertainty allowed before reverting to base fee
     */
    function setFeeConfig(uint24[4] memory _tiers, uint24 _maxAllowedFee, uint256 _confThreshold) external;

    /**
     * @notice Registers a pool to be managed by this hook.
     * @param key The Uniswap v4 PoolKey
     * @param config The pool-specific configuration
     */
    function registerPool(PoolKey calldata key, PoolConfig calldata config) external;

    /**
     * @notice Sets the pause state of the hook.
     * @param _paused True to pause adaptive fees, false to resume.
     */
    function setPaused(bool _paused) external;

    /**
     * @notice Returns the fee tier at the given index.
     */
    function feeTiers(uint256 index) external view returns (uint24);

    /**
     * @notice Returns the maximum allowed swap fee.
     */
    function maxAllowedFee() external view returns (uint24);

    /**
     * @notice Returns the oracle confidence threshold.
     */
    function confThreshold() external view returns (uint256);

    /**
     * @notice Returns the Uniswap v4 Pool Manager address.
     */
    function MANAGER() external view returns (IPoolManager);

    /**
     * @notice Returns the Pyth Oracle contract address.
     */
    function PYTH() external view returns (IPyth);

    /**
     * @notice Returns the maximum allowed age of oracle data in seconds.
     */
    function MAX_ORACLE_AGE() external view returns (uint256);

    /**
     * @notice Returns the configuration for a given pool ID.
     */
    function poolConfigs(PoolId id) external view returns (uint8 dec0, uint8 dec1, bytes32 priceFeedId, bool isInverse);

    /**
     * @notice Returns whether the hook is currently paused.
     */
    function paused() external view returns (bool);
}
