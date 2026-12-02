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
    registry.setMultiplier(address(token), 1e18);
    module = new CoinbaseB20IssuerModule(address(registry));
  }

  function test_constructor() public view {
    assertEq(address(module.REGISTRY()), address(registry));
  }

  function test_constructor_zeroRegistry() public {
    vm.expectRevert(CoinbaseB20IssuerModule.RegistryIsZeroAddress.selector);
    new CoinbaseB20IssuerModule(address(0));
  }

  function test_multiplierAndFlagged() public {
    assertEq(module.multiplier(address(token)), 1e18);
    assertFalse(module.flagged(address(token)));

    registry.setMultiplier(address(token), 8e18);
    registry.setPaused(address(token), true);
    assertEq(module.multiplier(address(token)), 8e18);
    assertTrue(module.flagged(address(token)));
  }

  function test_registryRevertBubbles() public {
    registry.setReverts(true);
    vm.expectRevert();
    module.multiplier(address(token));
    vm.expectRevert();
    module.flagged(address(token));
  }

  function test_staged_none() public view {
    _assertStaged(0, 0);
  }

  function test_staged_past() public {
    token.setStaged(8e18, block.timestamp - 1);
    _assertStaged(0, 0);
  }

  function test_staged_now() public {
    token.setStaged(8e18, block.timestamp);
    _assertStaged(0, 0);
  }

  function test_staged_future() public {
    token.setStaged(8e18, block.timestamp + 7 hours);
    _assertStaged(8e18, uint64(block.timestamp + 7 hours));

    vm.warp(block.timestamp + 7 hours);
    _assertStaged(0, 0);
  }

  function test_staged_aboveUint64() public {
    token.setStaged(8e18, uint256(type(uint64).max) + 1);
    _assertStaged(0, 0);
  }

  function test_staged_effectiveAtReverts() public {
    token.setStaged(8e18, block.timestamp + 1 hours);
    token.setReverts(false, true);
    _assertStaged(0, 0);
  }

  function test_staged_newUIMultiplierReverts() public {
    token.setStaged(8e18, block.timestamp + 1 hours);
    token.setReverts(true, false);
    _assertStaged(0, 0);
  }

  function test_staged_noCode() public {
    _assertStaged(makeAddr('eoa'), 0, 0);
  }

  function _assertStaged(uint256 m, uint64 at) internal view {
    _assertStaged(address(token), m, at);
  }

  function _assertStaged(address token_, uint256 m, uint64 at) internal view {
    (uint256 stagedM, uint64 stagedAt) = module.staged(token_);
    assertEq(stagedM, m);
    assertEq(stagedAt, at);
  }
}
