// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {FluxShield} from "../src/FluxShield.sol";
import {IFluxShield} from "../src/interfaces/IFluxShield.sol";
import {MockPyth} from "@pythnetwork/pyth-sdk-solidity/MockPyth.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

contract FluxShieldTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    event FeeAdjusted(PoolKey indexed key, uint24 newFee, uint256 deviation, uint256 confidence);

    FluxShield hook;
    MockPyth pyth;
    bytes32 priceFeedId = bytes32(uint256(1));
    uint256 constant DEVIATION_SCALE = 1e6;

    function setUp() public {
        deployFreshManagerAndRouters();
        pyth = new MockPyth(60, 1);
        (currency0, currency1) = deployMintAndApprove2Currencies();

        uint160 flags = uint160(Hooks.BEFORE_SWAP_FLAG);
        (address hookAddress, bytes32 salt) = HookMiner.find(
            address(this),
            flags,
            type(FluxShield).creationCode,
            abi.encode(address(manager), address(pyth), 60)
        );

        hook = new FluxShield{salt: salt}(manager, pyth, 60);
        require(address(hook) == hookAddress, "Hook address mismatch");

        key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: hook
        });

        hook.registerPool(key, IFluxShield.PoolConfig({
            dec0: 18,
            dec1: 18,
            priceFeedId: priceFeedId,
            isInverse: false
        }));

        manager.initialize(key, SQRT_PRICE_1_1);
        
        // Add deep liquidity
        modifyLiquidityRouter.modifyLiquidity(key, ModifyLiquidityParams({
            tickLower: -600,
            tickUpper: 600,
            liquidityDelta: 100000000e18,
            salt: 0
        }), ZERO_BYTES);
    }

    function _updatePythPrice(int64 price, int32 expo, uint64 conf) internal {
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = pyth.createPriceFeedUpdateData(priceFeedId, price, conf, expo, price, conf, uint64(block.timestamp));
        pyth.updatePriceFeeds{value: pyth.getUpdateFee(updateData)}(updateData);
        vm.warp(block.timestamp + 1);
    }

    function test_beforeSwap_lowDeviation() public {
        _updatePythPrice(1 * 10**8, -8, 10);
        vm.prank(address(manager));
        (,, uint24 fee) = hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
        assertEq(fee & LPFeeLibrary.REMOVE_OVERRIDE_MASK, 3000);
    }

    function test_beforeSwap_highDeviation() public {
        _updatePythPrice(102 * 10**6, -8, 10);
        vm.prank(address(manager));
        (,, uint24 fee) = hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
        assertEq(fee & LPFeeLibrary.REMOVE_OVERRIDE_MASK, 30000);
    }

    function test_beforeSwap_staleOracle_fallsBack() public {
        _updatePythPrice(1 * 10**8, -8, 10);
        vm.warp(block.timestamp + 61);
        vm.prank(address(manager));
        (,, uint24 fee) = hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
        assertEq(fee & LPFeeLibrary.REMOVE_OVERRIDE_MASK, 3000);
    }

    function test_beforeSwap_highConfidenceInterval_dampensFee() public {
        _updatePythPrice(105 * 10**6, -8, 315 * 10**4); 
        vm.prank(address(manager));
        (,, uint24 fee) = hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
        assertEq(fee & LPFeeLibrary.REMOVE_OVERRIDE_MASK, 3000);
    }

    function test_beforeSwap_deviationBoundaries() public {
        _updatePythPrice(101 * 10**6, -8, 10);
        vm.prank(address(manager));
        (,, uint24 fee) = hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
        assertEq(fee & LPFeeLibrary.REMOVE_OVERRIDE_MASK, 10000);

        _updatePythPrice(1025 * 10**5, -8, 10);
        vm.prank(address(manager));
        (,, fee) = hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
        assertEq(fee & LPFeeLibrary.REMOVE_OVERRIDE_MASK, 30000);

        _updatePythPrice(105 * 10**6, -8, 10);
        vm.prank(address(manager));
        (,, fee) = hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
        assertEq(fee & LPFeeLibrary.REMOVE_OVERRIDE_MASK, 50000);
    }

    function test_beforeSwap_oracleLowerThanAMM() public {
        _updatePythPrice(95 * 10**6, -8, 10); 
        vm.prank(address(manager));
        (,, uint24 fee) = hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
        assertEq(fee & LPFeeLibrary.REMOVE_OVERRIDE_MASK, 50000);
    }

    function test_setFeeConfig_updatesStorage() public {
        uint24[4] memory newTiers;
        newTiers[0] = 1000; newTiers[1] = 2000; newTiers[2] = 3000; newTiers[3] = 4000;
        vm.prank(hook.owner());
        hook.setFeeConfig(newTiers, 50000, 10000);
        assertEq(hook.feeTiers(0), 1000);
        assertEq(hook.maxAllowedFee(), 50000);
    }

    function test_setFeeConfig_onlyOwner() public {
        uint24[4] memory newTiers;
        vm.prank(address(0x1234));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(0x1234)));
        hook.setFeeConfig(newTiers, 50000, 10000);
    }

    function test_onlyPoolManager_modifier() public {
        vm.prank(address(0xdead));
        vm.expectRevert(abi.encodeWithSelector(IFluxShield.OnlyPoolManager.selector));
        hook.beforeSwap(address(this), key, SWAP_PARAMS, ZERO_BYTES);
    }

    function test_afterSwap_noEffect() public {
        (bytes4 selector, int128 delta) = hook.afterSwap(address(this), key, SWAP_PARAMS, BalanceDeltaLibrary.ZERO_DELTA, ZERO_BYTES);
        assertEq(selector, hook.afterSwap.selector);
        assertEq(delta, 0);
    }

    function test_permissions_areCorrect() public {
        Hooks.Permissions memory permissions = hook.getHookPermissions();
        assertTrue(permissions.beforeSwap);
        assertFalse(permissions.afterSwap);
    }
}
