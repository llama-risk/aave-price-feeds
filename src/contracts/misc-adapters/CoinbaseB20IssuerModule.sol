// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IIssuerModule} from '../../interfaces/IIssuerModule.sol';
import {IB20OracleRegistry} from '../../interfaces/IB20OracleRegistry.sol';
import {IB20Asset} from '../../interfaces/IB20Asset.sol';

/**
 * @title CoinbaseB20IssuerModule
 * @author LlamaRisk
 * @notice Issuer module for Coinbase B20 tokenized equities on Base.
 * m and the flag come from the B20 oracle registry, the staged m from the token's scheduled update.
 */
contract CoinbaseB20IssuerModule is IIssuerModule {
  /**
   * @notice Coinbase B20 oracle registry
   */
  IB20OracleRegistry public immutable REGISTRY;

  error RegistryIsZeroAddress();

  /**
   * @param registry Coinbase B20 oracle registry
   */
  constructor(address registry) {
    if (registry == address(0)) revert RegistryIsZeroAddress();
    REGISTRY = IB20OracleRegistry(registry);
  }

  /// @inheritdoc IIssuerModule
  function multiplier(address token) external view returns (uint256 m) {
    (m, ) = REGISTRY.getOracleParams(token);
  }

  /// @inheritdoc IIssuerModule
  function flagged(address token) external view returns (bool f) {
    (, f) = REGISTRY.getOracleParams(token);
  }

  /// @inheritdoc IIssuerModule
  /// @dev Returns the token's scheduled update only while it is still ahead, else (0, 0)
  function staged(address token) external view returns (uint256, uint64) {
    (bool ok, uint256 at) = _read(token, IB20Asset.effectiveAt.selector);
    // forge-lint: disable-next-line(block-timestamp)
    if (!ok || at <= block.timestamp || at > type(uint64).max) return (0, 0);
    uint256 m;
    (ok, m) = _read(token, IB20Asset.newUIMultiplier.selector);
    if (!ok) return (0, 0);
    // casting to 'uint64' is safe because at ≤ type(uint64).max is checked above
    // forge-lint: disable-next-line(unsafe-typecast)
    return (m, uint64(at));
  }

  /**
   * @notice Reads a uint256 getter from the token, without reverting
   * @param token the B20 token
   * @param selector the getter
   * @return ok false if the call reverted or returned less than a word
   * @return value the value read
   */
  function _read(address token, bytes4 selector) internal view returns (bool ok, uint256 value) {
    bytes memory data;
    (ok, data) = token.staticcall(abi.encodeWithSelector(selector));
    if (!ok || data.length < 32) return (false, 0);
    value = abi.decode(data, (uint256));
  }
}
