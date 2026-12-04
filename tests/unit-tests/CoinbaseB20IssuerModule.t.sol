// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Test} from 'forge-std/Test.sol';

import {CoinbaseB20IssuerModule} from '../../src/contracts/misc-adapters/CoinbaseB20IssuerModule.sol';
import {B20OracleRegistryMock} from './mocks/B20OracleRegistryMock.sol';
import {B20AssetMock} from './mocks/B20AssetMock.sol';

contract CoinbaseB20IssuerModuleTest is Test {
  B20OracleRegistryMock public registry;
  B20AssetMock public token;
  CoinbaseB20IssuerModule public module;

  function setUp() public {
    vm.warp(1_790_000_000);
    registry = new B20OracleRegistryMock();
    token = new B20AssetMock();
    registry.setOracleParams(address(token), 1e18, false);
    module = new CoinbaseB20IssuerModule(address(registry));
  }

  function test_constructor() public {
    assertEq(address(module.REGISTRY()), address(registry));

    vm.expectRevert(CoinbaseB20IssuerModule.ZeroAddress.selector);
    new CoinbaseB20IssuerModule(address(0));
  }

  function test_multiplierAndFlagged() public {
    assertEq(module.multiplier(address(token)), 1e18);
    assertFalse(module.flagged(address(token)));

    registry.setOracleParams(address(token), 8e18, true);
    assertEq(module.multiplier(address(token)), 8e18);
    assertTrue(module.flagged(address(token)));
  }

  function test_staged() public {
    _assertStaged(address(token), 0, 0);

    token.setStaged(8e18, block.timestamp + 7 hours);
    _assertStaged(address(token), 8e18, uint64(block.timestamp + 7 hours));

    vm.warp(block.timestamp + 7 hours);
    _assertStaged(address(token), 0, 0);

    token.setStaged(8e18, uint256(type(uint64).max) + 1);
    _assertStaged(address(token), 0, 0);

    _assertStaged(makeAddr('noCode'), 0, 0);
  }

  function _assertStaged(address token_, uint256 m, uint64 at) internal view {
    (uint256 stagedM, uint64 stagedAt) = module.staged(token_);
    assertEq(stagedM, m);
    assertEq(stagedAt, at);
  }
}
