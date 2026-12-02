// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/**
 * @dev Subset of a Coinbase B20 token: the current multiplier and the scheduled update (ERC-8056)
 */
interface IB20Asset {
  /**
   * @notice Multiplier in effect now, 18 decimals
   */
  function multiplier() external view returns (uint256);

  /**
   * @notice Scheduled multiplier, 18 decimals
   */
  function newUIMultiplier() external view returns (uint256);

  /**
   * @notice Timestamp the scheduled multiplier applies from, stays in the past after it applied
   */
  function effectiveAt() external view returns (uint256);
}
