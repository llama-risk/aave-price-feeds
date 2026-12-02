// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.19;

import {AggregatorInterface} from '../../src/interfaces/AggregatorInterface.sol';
import {IB20OracleRegistry} from '../../src/interfaces/IB20OracleRegistry.sol';

/**
 * @dev Test only. Stands in for a Chainlink share-only feed, which Base does not have yet:
 * the Coinbase feed (share price × issuer multiplier) divided by the registry's current multiplier.
 * Historical rounds are divided by today's multiplier too, which is wrong across a multiplier
 * change: that is why the SNDK fork test snapshots the held share price when the hold starts.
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

  function description() external view returns (string memory) {
    return FEED.description();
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
