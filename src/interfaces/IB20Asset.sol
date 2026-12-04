// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/// @dev Subset of a Coinbase B20 token, with its scheduled multiplier update (ERC-8056)
interface IB20Asset {
  function multiplier() external view returns (uint256);

  function newUIMultiplier() external view returns (uint256);

  function effectiveAt() external view returns (uint256);
}
