// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPyth} from "@pythnetwork/pyth-sdk-solidity/IPyth.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {FluxShield} from "./FluxShield.sol";
import {IFluxShield} from "./interfaces/IFluxShield.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title FluxShieldFactory
 * @notice Factory for deploying deterministic FluxShield hooks with correct Uniswap v4 permissions.
 * @dev This factory ensures that the deployed hook address satisfies the Uniswap v4 hook flag requirements.
 */
contract FluxShieldFactory is Ownable {
    /**
     * @notice Emitted when a new FluxShield hook is successfully deployed.
     * @param hook The address of the deployed hook.
     * @param owner The address that will own the deployed hook.
     */
    event HookDeployed(
        address indexed hook,
        address owner
    );

    /**
     * @notice Error thrown if the computed hook address does not have the required Uniswap v4 flags.
     */
    error InvalidHookAddress();

    /// @notice The Uniswap v4 PoolManager contract address.
    IPoolManager public immutable MANAGER;
    
    /// @notice The Pyth Network price oracle contract address.
    IPyth public immutable PYTH;

    /**
     * @notice Constructor for FluxShieldFactory.
     * @param _manager The Uniswap v4 PoolManager contract.
     * @param _pyth The Pyth Network price oracle contract.
     */
    constructor(IPoolManager _manager, IPyth _pyth) Ownable(msg.sender) {
        MANAGER = _manager;
        PYTH = _pyth;
    }

    /**
     * @notice Deploys a new FluxShield hook using CREATE2 for deterministic addressing.
     * @dev The salt must be mined such that the resulting address has exactly the BEFORE_SWAP_FLAG set
     * in the hook flag portion of the address (the top bits specified by Uniswap v4).
     * @param _maxAge Maximum age allowed for oracle data in the new hook.
     * @param _salt A salt value used for CREATE2 deployment.
     * @return hook The address of the newly deployed FluxShield hook.
     */
    function deploy(
        uint256 _maxAge,
        bytes32 _salt
    ) external returns (address hook) {
        // Deploy the hook using CREATE2
        hook = address(
            new FluxShield{salt: _salt}(
                MANAGER,
                PYTH,
                _maxAge
            )
        );

        // Verify hook permissions: only BEFORE_SWAP_FLAG must be set in the 14‑bit hook mask.
        // This is a requirement for the PoolManager to correctly call the hook.
        uint160 flags = uint160(hook) & Hooks.ALL_HOOK_MASK;
        if (flags != Hooks.BEFORE_SWAP_FLAG) revert InvalidHookAddress();

        // Transfer ownership of the hook to the caller (deployer) so they can configure pools.
        FluxShield(hook).transferOwnership(msg.sender);

        emit HookDeployed(
            hook,
            msg.sender
        );
    }

    /**
     * @notice Computes the expected address of a hook before it is actually deployed.
     * @dev Useful for mining salts that result in a valid hook address with required flags.
     * @param _maxAge The max oracle data age to be used in the constructor.
     * @param _salt The salt value to be used with CREATE2.
     * @return The address where the hook will be deployed.
     */
    function computeAddress(
        uint256 _maxAge,
        bytes32 _salt
    ) external view returns (address) {
        bytes memory constructorArgs = abi.encode(
            MANAGER,
            PYTH,
            _maxAge
        );
        bytes memory creationCode = abi.encodePacked(
            type(FluxShield).creationCode,
            constructorArgs
        );

        // Standard CREATE2 address computation
        bytes32 hash = keccak256(
            abi.encodePacked(
                bytes1(0xff),
                address(this),
                _salt,
                keccak256(creationCode)
            )
        );

        return address(uint160(uint256(hash)));
    }
}
