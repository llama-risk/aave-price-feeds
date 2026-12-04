// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.19;

import {AggregatorInterface} from '../../src/interfaces/AggregatorInterface.sol';
import {IB20OracleRegistry} from '../../src/interfaces/IB20OracleRegistry.sol';

/**
 * @dev Stands in for a Chainlink share-only feed, which Base lacks: the Coinbase feed ÷ the registry's m.
 * Past rounds are divided by today's m too, so they are wrong across a multiplier change.
 */
contract ShareOnlyFeedWrapper {
  AggregatorInterface public immutable FEED;
  IB20OracleRegistry public immutable REGISTRY;
  address public immutable TOKEN;

  constructor(address feed, address registry, address token) {
    FEED = AggregatorInterface(feed);
    REGISTRY = IB20OracleRegistry(registry);
    TOKEN = token;
  }

  function decimals() external view returns (uint8) {
    return FEED.decimals();
  }

  function latestAnswer() external view returns (int256) {
    return _share(FEED.latestAnswer());
  }

  function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
    (uint80 id, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredIn) = FEED
      .latestRoundData();
    return (id, _share(answer), startedAt, updatedAt, answeredIn);
  }

  function getRoundData(
    uint80 roundId
  ) external view returns (uint80, int256, uint256, uint256, uint80) {
    (uint80 id, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredIn) = FEED
      .getRoundData(roundId);
    return (id, _share(answer), startedAt, updatedAt, answeredIn);
  }

  function _share(int256 answer) internal view returns (int256) {
    (uint256 m, ) = REGISTRY.getOracleParams(TOKEN);
    // forge-lint: disable-next-line(unsafe-typecast)
    return (answer * 1e18) / int256(m);
  }
}
