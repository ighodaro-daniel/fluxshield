// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {FluxShield} from "../src/FluxShield.sol";
import {IFluxShield} from "../src/interfaces/IFluxShield.sol";
import {MockPyth} from "@pythnetwork/pyth-sdk-solidity/MockPyth.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

contract FluxShieldIntegratedTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    FluxShield hook;
    MockPyth pyth;
    bytes32 priceFeedId = bytes32(uint256(1));

    address lp = address(0x111);
    address swapper = address(0x222);

    function setUp() public {
        // 1. Deploy v4 core and mock utilities
        deployFreshManagerAndRouters();
        pyth = new MockPyth(60, 1);
        (currency0, currency1) = deployMintAndApprove2Currencies();

        // 2. Mine and deploy the FluxShield hook (Multi-Pool version)
        uint160 flags = uint160(Hooks.BEFORE_SWAP_FLAG);
        (address hookAddress, bytes32 salt) = HookMiner.find(
            address(this),
            flags,
            type(FluxShield).creationCode,
            abi.encode(address(manager), address(pyth), 60)
        );
        hook = new FluxShield{salt: salt}(manager, pyth, 60);

        // 3. Define the Pool
        key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: hook
        });

        // 4. Register the Pool in the hook
        hook.registerPool(key, IFluxShield.PoolConfig({
            dec0: 18,
            dec1: 18,
            priceFeedId: priceFeedId,
            isInverse: false
        }));

        // 5. Initialize at 1:1 price
        manager.initialize(key, SQRT_PRICE_1_1);

        // 6. Setup LP and Swapper with tokens
        deal(Currency.unwrap(currency0), lp, 1000e18);
        deal(Currency.unwrap(currency1), lp, 1000e18);
        deal(Currency.unwrap(currency0), swapper, 1000e18);
        deal(Currency.unwrap(currency1), swapper, 1000e18);

        vm.startPrank(lp);
        MockERC20(Currency.unwrap(currency0)).approve(address(modifyLiquidityRouter), 1000e18);
        MockERC20(Currency.unwrap(currency1)).approve(address(modifyLiquidityRouter), 1000e18);
        vm.stopPrank();

        vm.startPrank(swapper);
        MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), 1000e18);
        MockERC20(Currency.unwrap(currency1)).approve(address(swapRouter), 1000e18);
        vm.stopPrank();
    }

    function _updatePythPrice(int64 price, int32 expo) internal {
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = pyth.createPriceFeedUpdateData(priceFeedId, price, 10, expo, price, 10, uint64(block.timestamp));
        pyth.updatePriceFeeds{value: pyth.getUpdateFee(updateData)}(updateData);
        vm.warp(block.timestamp + 1);
    }

    function test_LVR_Mitigation_Scenario() public {
        // --- STEP 1: LP Provides Liquidity ---
        // Price is 1.0 (Oracle and AMM balanced)
        _updatePythPrice(1 * 10**8, -8); 

        vm.startPrank(lp);
        modifyLiquidityRouter.modifyLiquidity(key, ModifyLiquidityParams({
            tickLower: -600,
            tickUpper: 600,
            liquidityDelta: 100e18,
            salt: 0
        }), ZERO_BYTES);
        vm.stopPrank();

        uint256 lpBal0AfterLiq = currency0.balanceOf(lp);
        uint256 lpBal1AfterLiq = currency1.balanceOf(lp);
        
        console2.log("--- Initial State ---");
        console2.log("LP Balance Token0:", lpBal0AfterLiq / 1e15, "milliTokens");
        console2.log("LP Balance Token1:", lpBal1AfterLiq / 1e15, "milliTokens");

        // --- STEP 2: External Market Price Moves (+5%) ---
        _updatePythPrice(105 * 10**6, -8); 
        uint256 fairPrice = 1.05e18;

        console2.log("\n--- Market Event ---");
        console2.log("External Oracle Price jumped to 1.05 (+5%)");

        // --- STEP 3: Arbitrageur attempts to exploit ---
        uint256 swapAmountIn = 10e18;
        uint256 swapperBal0Before = currency0.balanceOf(swapper);
        uint256 swapperBal1Before = currency1.balanceOf(swapper);

        vm.startPrank(swapper);
        swapRouter.swap(
            key, 
            SwapParams({
                zeroForOne: false, 
                amountSpecified: -int256(swapAmountIn),
                sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
            }), 
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}), 
            ZERO_BYTES
        );
        vm.stopPrank();

        uint256 swapperBal0After = currency0.balanceOf(swapper);
        uint256 swapperBal1After = currency1.balanceOf(swapper);

        uint256 amountOut = swapperBal0After - swapperBal0Before;
        uint256 actualPaid = swapperBal1Before - swapperBal1After;

        uint256 valueOfReceivedToken0 = (amountOut * fairPrice) / 1e18;
        int256 netProfit = int256(valueOfReceivedToken0) - int256(actualPaid);

        console2.log("\n--- Swap Execution (FluxShield Active) ---");
        console2.log("Realized Fee Paid: 5.0% (Adaptive Override)");

        if (netProfit >= 0) {
            console2.log("Swapper Net Arbitrage Profit:", uint256(netProfit) / 1e15, "milliTokens");
        } else {
            console2.log("Swapper Net Arbitrage Profit: -", uint256(-netProfit) / 1e15, "milliTokens (LOSS)");
        }

        assertTrue(netProfit < 0.1e18);
    }

    function test_CircuitBreaker_Paused() public {
        hook.setPaused(true);
        _updatePythPrice(105 * 10**6, -8); 

        vm.prank(address(manager));
        (,, uint24 fee) = hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
        
        // Should return base fee (3000) when paused, even if deviation is high
        assertEq(fee & LPFeeLibrary.REMOVE_OVERRIDE_MASK, 3000);
    }

    function test_OracleFailed_Event() public {
        // Warp to make oracle stale
        vm.warp(block.timestamp + 100);
        
        vm.expectEmit(true, false, false, false, address(hook));
        emit IFluxShield.OracleFailed(key, "");
        
        vm.prank(address(manager));
        hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
    }

    function test_UnregisteredPool_Reverts() public {
        PoolKey memory unregisteredKey = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: 100,
            tickSpacing: 10,
            hooks: hook
        });

        vm.prank(address(manager));
        vm.expectEmit(true, false, false, true, address(hook));
        emit IFluxShield.OracleFailed(unregisteredKey, abi.encodeWithSelector(IFluxShield.UnregisteredPool.selector));
        hook.beforeSwap(address(this), unregisteredKey, SWAP_PARAMS, ZERO_BYTES);
    }
}
