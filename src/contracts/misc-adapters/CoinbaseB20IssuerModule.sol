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
  function issuerState(address token) external view returns (uint256 m, bool flagged) {
    return REGISTRY.getOracleParams(token);
  }

  /// @inheritdoc IIssuerModule
  function staged(address token) external view returns (uint256, uint64) {
    try IB20Asset(token).effectiveAt() returns (uint256 at) {
      if (at <= block.timestamp || at > type(uint64).max) return (0, 0);
      try IB20Asset(token).newUIMultiplier() returns (uint256 m) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return (m, uint64(at));
      } catch {}
    } catch {}
    return (0, 0);
  }
}
