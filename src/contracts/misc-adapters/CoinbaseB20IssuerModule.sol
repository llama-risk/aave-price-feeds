// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IIssuerModule} from '../../interfaces/IIssuerModule.sol';
import {IB20OracleRegistry} from '../../interfaces/IB20OracleRegistry.sol';
import {IB20Asset} from '../../interfaces/IB20Asset.sol';

/**
 * @title CoinbaseB20IssuerModule
 * @author LlamaRisk
 * @notice Issuer module for Coinbase B20 tokens: m and the pause flag from the oracle registry,
 * the staged m from the token's scheduled update
 */
contract CoinbaseB20IssuerModule is IIssuerModule {
  IB20OracleRegistry public immutable REGISTRY;

  error ZeroAddress();

  constructor(address registry) {
    if (registry == address(0)) revert ZeroAddress();
    REGISTRY = IB20OracleRegistry(registry);
  }

  /// @inheritdoc IIssuerModule
  function multiplier(address token) external view returns (uint256 m) {
    (m, ) = REGISTRY.getOracleParams(token);
  }

  /// @inheritdoc IIssuerModule
  function flagged(address token) external view returns (bool paused) {
    (, paused) = REGISTRY.getOracleParams(token);
  }

  /// @inheritdoc IIssuerModule
  function staged(address token) external view returns (uint256, uint64) {
    (bool ok, uint256 at) = _read(token, IB20Asset.effectiveAt.selector);
    if (!ok || at <= block.timestamp || at > type(uint64).max) return (0, 0);
    uint256 m;
    (ok, m) = _read(token, IB20Asset.newUIMultiplier.selector);
    // forge-lint: disable-next-line(unsafe-typecast)
    return ok ? (m, uint64(at)) : (0, 0);
  }

  /// @dev Low-level read, so a token without the getter returns (false, 0) instead of reverting
  function _read(address token, bytes4 selector) internal view returns (bool ok, uint256 value) {
    bytes memory data;
    (ok, data) = token.staticcall(abi.encodeWithSelector(selector));
    if (!ok || data.length < 32) return (false, 0);
    value = abi.decode(data, (uint256));
  }
}
