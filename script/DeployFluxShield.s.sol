// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {FluxShield} from "../src/FluxShield.sol";
import {IPyth} from "@pythnetwork/pyth-sdk-solidity/IPyth.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

contract DeployFluxShield is Script {
    function run() external {
        // These would be the actual addresses on the target network
        address manager = vm.envAddress("POOL_MANAGER");
        address pyth = vm.envAddress("PYTH_ORACLE");
        bytes32 priceFeedId = vm.envBytes32("PRICE_FEED_ID");
        address token0 = vm.envAddress("TOKEN0");
        address token1 = vm.envAddress("TOKEN1");

        vm.startBroadcast();

        uint160 flags = uint160(Hooks.BEFORE_SWAP_FLAG);
        (address hookAddress, bytes32 salt) = HookMiner.find(
            0x4e59b44847b379578588920cA78FbF26c0B4956C, // CREATE2 Deployer Proxy
            flags,
            type(FluxShield).creationCode,
            abi.encode(manager, pyth, priceFeedId, 60, token0, token1, 18, 18)
        );

        FluxShield hook = new FluxShield{salt: salt}(
            IPoolManager(manager),
            IPyth(pyth),
            priceFeedId,
            60,
            Currency.wrap(token0),
            Currency.wrap(token1),
            18,
            18
        );

        require(address(hook) == hookAddress, "Hook address mismatch");

        vm.stopBroadcast();
    }
}
